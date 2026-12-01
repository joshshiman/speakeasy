//! Drives the real transport against a real child process.
//!
//! The helper does not exist yet, so the child is a tiny Python script that
//! speaks the protocol. That is the point: these tests exercise spawn, framing,
//! correlation and the shutdown handshake over an actual pipe, which is the only
//! place the defects this rewrite is fixing lived.
//!
//! The one assertion that matters most is in `quit_handshake_never_kills_before_
//! the_reply`: the fake helper delays its `quit` reply, writes a marker file
//! *after* replying, and exits 0. If the shell killed it early — v1's bug — the
//! marker would be missing and the process would report a signal instead of 0.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde_json::json;
use speakeasy_tauri_lib::bridge::{
    Bridge, EventSink, HelperExit, QuitHandshake, Termination,
};
use speakeasy_tauri_lib::protocol::{Command, Event, EventKind, ErrorCode};

// MARK: - Harness

#[derive(Default)]
struct RecordingSink {
    events: Mutex<Vec<Event>>,
    exits: Mutex<Vec<HelperExit>>,
}

impl RecordingSink {
    fn events(&self) -> Vec<Event> {
        self.events.lock().unwrap().clone()
    }

    /// Wait for a condition the reader thread sets, so the test never depends on
    /// a sleep long enough to "probably" be fine.
    fn wait_for(&self, what: &str, mut check: impl FnMut(&RecordingSink) -> bool) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < deadline {
            if check(self) {
                return;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        panic!("timed out waiting for {what}");
    }
}

impl EventSink for RecordingSink {
    fn emit_event(&self, event: &Event) {
        self.events.lock().unwrap().push(event.clone());
    }

    fn emit_helper_exit(&self, exit: &HelperExit) {
        self.exits.lock().unwrap().push(exit.clone());
    }
}

/// A scratch directory that removes itself, so repeated runs stay clean.
struct Scratch {
    root: PathBuf,
}

impl Scratch {
    fn new(name: &str) -> Self {
        let root = std::env::temp_dir().join(format!(
            "speakeasy-bridge-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        if root.exists() {
            fs::remove_dir_all(&root).expect("clear scratch dir");
        }
        fs::create_dir_all(&root).expect("create scratch dir");
        Self { root }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.root.join(name)
    }

    /// Write an executable script and return its path.
    fn helper(&self, name: &str, source: &str) -> PathBuf {
        let path = self.path(name);
        fs::write(&path, source).expect("write the helper script");
        set_executable(&path);
        path
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

#[cfg(unix)]
fn set_executable(path: &Path) {
    use std::os::unix::fs::PermissionsExt;
    let mut permissions = fs::metadata(path).expect("stat the helper").permissions();
    permissions.set_mode(0o755);
    fs::set_permissions(path, permissions).expect("chmod the helper");
}

#[cfg(not(unix))]
fn set_executable(_path: &Path) {}

fn spawn(script: &Path, sink: Arc<RecordingSink>) -> Bridge {
    Bridge::spawn(script, sink).expect("the fake helper should start")
}

// MARK: - The scripts

/// Answers `snapshot` with a snapshot event and a revisioned reply, answers
/// `quit` after a delay (long enough that a kill-first shell would lose the
/// save), and replies to out-of-order requests in reverse.
const COOPERATIVE: &str = r#"#!/usr/bin/env python3
import json, sys, time

MARKER = "@MARKER@"
held = []

def send(message):
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()

snapshot = {
    "revision": 7,
    "deck": {"name": "Fake deck", "cards": [{"id": "A", "title": "First", "body": "- one"}]},
    "deckPath": "/tmp/fake-notes.md",
    "activeCardID": "A",
    "pane": {"visible": True, "position": 1, "canScroll": False,
             "autoScrolling": False, "adjusting": False, "hasNotch": True},
    "preferences": {"fontSize": 17},
}

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    request = json.loads(line)
    command = request["command"]
    if command == "snapshot":
        send({"event": "snapshot", "snapshot": snapshot})
        send({"id": request["id"], "ok": True, "revision": 7})
    elif command == "advance":
        held.append(request)
        if len(held) == 2:
            # Reply to the second request first, then the first.
            for item in reversed(held):
                send({"id": item["id"], "ok": True, "revision": 7,
                      "result": {"for": item["args"]["n"]}})
            held = []
    elif command == "updateCard":
        send({"id": request["id"], "ok": False,
              "error": {"code": "staleRevision", "message": "someone else edited this card"}})
    elif command == "renderPreview":
        send({"id": request["id"], "ok": True, "revision": 7,
              "result": {"path": "/tmp/card-A.png"}})
    elif command == "quit":
        # Deliberately slow: a shell that kills before waiting fails here.
        time.sleep(0.6)
        send({"id": request["id"], "ok": True, "revision": 7})
        with open(MARKER, "w") as marker:
            marker.write("saved")
        sys.exit(0)
    else:
        send({"id": request["id"], "ok": False,
              "error": {"code": "unknownCommand", "message": command}})
"#;

/// Exits without answering, the way a crash looks from the outside.
const CRASHER: &str = r#"#!/usr/bin/env python3
import sys
sys.stdout.write('{"not":"a protocol message"}\n')
sys.stdout.flush()
sys.exit(3)
"#;

/// Never replies, ignores EOF and ignores SIGTERM: the wedged-save case the
/// terminate-then-kill ladder exists for.
const WEDGED: &str = r#"#!/usr/bin/env python3
import signal, sys, time
signal.signal(signal.SIGTERM, signal.SIG_IGN)
for line in sys.stdin:
    pass
time.sleep(30)
"#;

// MARK: - Tests

#[tokio::test(flavor = "multi_thread")]
async fn a_request_gets_its_reply_and_its_snapshot_is_cached() {
    let scratch = Scratch::new("roundtrip");
    let marker = scratch.path("saved");
    let script = scratch.helper(
        "cooperative",
        &COOPERATIVE.replace("@MARKER@", marker.to_str().unwrap()),
    );
    let sink = Arc::new(RecordingSink::default());
    let bridge = spawn(&script, Arc::clone(&sink));

    let response = bridge
        .request(Command::Snapshot, json!({}))
        .await
        .expect("snapshot should be answered");
    assert!(response.ok);
    assert_eq!(response.revision, Some(7));
    assert_eq!(response.id, 1, "ids start at 1 and only move forward");

    // The event arrives on the reader thread just before the reply; by now the
    // cache must already hold what the canvas will paint.
    let cached = bridge.snapshot().expect("the snapshot event is cached");
    assert_eq!(cached.revision, 7);
    assert_eq!(cached.deck.cards.len(), 1);
    assert_eq!(cached.active_card_id.as_deref(), Some("A"));
    assert!(cached.pane.has_notch);
    assert_eq!(cached.deck_path.as_deref(), Some("/tmp/fake-notes.md"));

    sink.wait_for("the snapshot event to reach the sink", |sink| {
        sink.events()
            .iter()
            .any(|event| event.event == EventKind::Snapshot)
    });

    let report = bridge.shutdown().await;
    assert_eq!(report.quit, QuitHandshake::Acknowledged);
    assert_eq!(report.termination, Termination::Exited { status: Some(0) });
}

#[tokio::test(flavor = "multi_thread")]
async fn responses_are_correlated_when_they_arrive_out_of_order() {
    let scratch = Scratch::new("order");
    let script = scratch.helper(
        "cooperative",
        &COOPERATIVE.replace("@MARKER@", scratch.path("saved").to_str().unwrap()),
    );
    let bridge = spawn(&script, Arc::new(RecordingSink::default()));

    let first = bridge.request(Command::Advance, json!({ "delta": 1, "n": "first" }));
    let second = bridge.request(Command::Advance, json!({ "delta": 1, "n": "second" }));
    let (first, second) = tokio::join!(first, second);

    let first = first.expect("first reply");
    let second = second.expect("second reply");
    assert_eq!(first.result.as_ref().unwrap()["for"], json!("first"));
    assert_eq!(second.result.as_ref().unwrap()["for"], json!("second"));
    assert!(first.id < second.id, "ids are monotonic in the order sent");

    bridge.shutdown().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_command_comes_back_as_a_response_not_a_transport_error() {
    let scratch = Scratch::new("refused");
    let script = scratch.helper(
        "cooperative",
        &COOPERATIVE.replace("@MARKER@", scratch.path("saved").to_str().unwrap()),
    );
    let bridge = spawn(&script, Arc::new(RecordingSink::default()));

    let response = bridge
        .request(Command::UpdateCard, json!({ "id": "A", "title": "", "body": "" }))
        .await
        .expect("a refusal is still a reply");
    assert!(!response.ok);
    assert_eq!(response.revision, None, "a rejected edit must not move the revision");
    assert_eq!(response.error.unwrap().code, ErrorCode::StaleRevision);

    bridge.shutdown().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn render_preview_replies_carry_their_result() {
    let scratch = Scratch::new("preview");
    let script = scratch.helper(
        "cooperative",
        &COOPERATIVE.replace("@MARKER@", scratch.path("saved").to_str().unwrap()),
    );
    let bridge = spawn(&script, Arc::new(RecordingSink::default()));

    let response = bridge
        .request(Command::RenderPreview, json!({ "cardId": "A", "width": 420, "scale": 2 }))
        .await
        .expect("renderPreview should be answered");
    assert_eq!(response.result.unwrap()["path"], json!("/tmp/card-A.png"));

    bridge.shutdown().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_quit_handshake_never_kills_before_the_reply() {
    let scratch = Scratch::new("quit");
    let marker = scratch.path("saved");
    let script = scratch.helper(
        "cooperative",
        &COOPERATIVE.replace("@MARKER@", marker.to_str().unwrap()),
    );
    let bridge = spawn(&script, Arc::new(RecordingSink::default()));
    bridge.request(Command::Snapshot, json!({})).await.expect("warm up");

    let started = Instant::now();
    let report = bridge.shutdown().await;
    let elapsed = started.elapsed();

    assert_eq!(
        report.quit,
        QuitHandshake::Acknowledged,
        "the helper's quit reply must be waited for"
    );
    assert_eq!(
        report.termination,
        Termination::Exited { status: Some(0) },
        "the helper must be allowed to exit on its own, not killed or terminated"
    );
    assert!(
        marker.is_file(),
        "the helper writes its save marker after replying to quit"
    );
    assert!(
        elapsed >= Duration::from_millis(600),
        "returning in {elapsed:?} means the shell did not wait for the save"
    );
    assert_eq!(fs::read_to_string(&marker).unwrap(), "saved");
    assert_eq!(bridge.lifecycle().as_str(), "gone");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_request_after_shutdown_is_refused_and_not_written() {
    let scratch = Scratch::new("after");
    let script = scratch.helper(
        "cooperative",
        &COOPERATIVE.replace("@MARKER@", scratch.path("saved").to_str().unwrap()),
    );
    let bridge = spawn(&script, Arc::new(RecordingSink::default()));
    bridge.shutdown().await;

    let failure = bridge
        .request(Command::Snapshot, json!({}))
        .await
        .expect_err("nothing is listening");
    assert!(failure.to_string().contains("quitting"), "{failure}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_helper_that_ignores_quit_and_eof_is_terminated_then_killed() {
    let scratch = Scratch::new("wedged");
    let script = scratch.helper("wedged", WEDGED);
    let bridge = spawn(&script, Arc::new(RecordingSink::default()));

    let report = bridge.shutdown().await;

    assert_eq!(
        report.quit,
        QuitHandshake::TimedOut,
        "the helper never answers, so quit must time out rather than hang"
    );
    assert_eq!(
        report.termination,
        Termination::Killed { status: None },
        "a helper that ignores SIGTERM has to be killed"
    );
    assert_eq!(bridge.lifecycle().as_str(), "gone");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_helper_that_dies_is_reported_once_with_a_reason() {
    let scratch = Scratch::new("crash");
    let script = scratch.helper("crasher", CRASHER);
    let sink = Arc::new(RecordingSink::default());
    let bridge = spawn(&script, Arc::clone(&sink));

    sink.wait_for("the helper's death to be reported", |sink| {
        !sink.exits.lock().unwrap().is_empty()
    });
    let exit = sink.exits.lock().unwrap()[0].clone();
    assert!(!exit.expected, "a crash is not a quit we asked for");
    assert_eq!(exit.code, Some(3));
    assert!(exit.reason.contains('3'), "reason was {:?}", exit.reason);
    assert_eq!(bridge.lifecycle().as_str(), "gone");

    // An in-flight request at the moment of death is failed, not left to time out.
    let failure = bridge
        .request(Command::Snapshot, json!({}))
        .await
        .expect_err("the helper is gone");
    assert!(failure.to_string().contains("stopped"), "{failure}");
}
