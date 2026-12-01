//! The supervisor for the Swift helper that owns the notes document and the
//! pane.
//!
//! This replaces v1's transport wholesale. v1 had no request ids (so errors were
//! matched by message text), a *synchronous* `native_command` doing blocking
//! pipe IO under a mutex on the main thread, a circular wait between the helper
//! reader and the shortcut registry, and a `kill` that SIGKILLed before the
//! helper could save. Here:
//!
//!  * stdout is read on its own thread and framed by [`crate::framing`];
//!  * every request goes through [`PendingRequests`] and comes back on a
//!    `oneshot`, so responses correlate by id and can arrive out of order;
//!  * stdin is owned by a writer thread, so no mutex is ever held across a
//!    write, an await, or a `wait()` on the child;
//!  * shutdown is the documented handshake — `quit`, wait up to 2 s for the
//!    reply, close stdin, then terminate, then kill. Nothing kills the helper
//!    before it has had its chance to save.
//!
//! The bridge knows nothing about Tauri: it talks to an [`EventSink`]. That is
//! what lets the acceptance tests drive a real child process without an app.

use std::collections::HashMap;
use std::fmt;
use std::io::{BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command as Process, Stdio};
use std::sync::atomic::{AtomicU64, AtomicU8, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use serde::Serialize;
use serde_json::Value;
use tokio::sync::oneshot;
use tokio::time::timeout as with_timeout;

use crate::framing::{Frame, LineFramer};
use crate::logging::{log_debug, log_error, log_info, log_warn};
use crate::protocol::{Command, ErrorCode, Event, EventKind, Request, Response, Snapshot};

/// Every request gets this long unless the command is known to be slow.
pub const DEFAULT_REQUEST_TIMEOUT: Duration = Duration::from_secs(5);

/// PROTOCOL.md, "Shutdown handshake": the shell waits up to 2 s for the reply.
pub const QUIT_TIMEOUT: Duration = Duration::from_secs(2);

/// After stdin closes, how long the helper has to exit by itself. A save of a
/// very large deck on a slow disk is the worst case, not the common one.
pub const EXIT_GRACE: Duration = Duration::from_secs(2);

/// After SIGTERM, how long before SIGKILL.
pub const TERMINATE_GRACE: Duration = Duration::from_millis(500);

/// How often the termination loop looks at the child.
const POLL_INTERVAL: Duration = Duration::from_millis(25);

/// When the helper's stdout closes, the process may still be exiting. This is
/// how long we look for its status before saying "it closed its output".
const EXIT_LOOKUP_GRACE: Duration = Duration::from_millis(200);

/// How long a SIGKILLed child gets to be reaped before we stop looking.
const KILL_REAP_GRACE: Duration = Duration::from_millis(100);

// MARK: - Where the helper lives

/// The three places the helper can be, in the order they are tried.
///
/// `app/native/bin` is where `build-native.sh` leaves the development binary;
/// the bundled copy lands either under `resources/` (because tauri.conf lists
/// `resources/speakeasy-native` as a resource) or at the root of the resource
/// directory, depending on how the bundle was assembled. v1 tried all three but
/// silently returned a path that might not exist; here a missing helper is a
/// named error, because "could not start" with no path in it is unfixable.
#[derive(Debug, Clone)]
pub struct ExecutableSearch {
    /// Only used in a debug build, and only if it exists.
    pub development: PathBuf,
    pub bundled_in_resources: PathBuf,
    pub bundled_flat: PathBuf,
}

impl ExecutableSearch {
    /// Resolve against Tauri's resource directory, mirroring the search order in
    /// v1's `executable_path` so the packaged app keeps working.
    pub fn for_app(resource_dir: Option<&Path>) -> Self {
        let development = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../native/bin/speakeasy-native");
        let resource_dir = resource_dir.unwrap_or_else(|| Path::new(""));
        Self {
            development,
            bundled_in_resources: resource_dir.join("resources/speakeasy-native"),
            bundled_flat: resource_dir.join("speakeasy-native"),
        }
    }

    /// Pick the first candidate that exists. `debug_build` gates the development
    /// path: a release build must never run an untracked binary from the repo.
    pub fn pick(&self, debug_build: bool) -> Result<PathBuf, String> {
        if debug_build && self.development.is_file() {
            return Ok(self.development.clone());
        }
        for candidate in [&self.bundled_in_resources, &self.bundled_flat] {
            if candidate.is_file() {
                return Ok(candidate.clone());
            }
        }
        Err(format!(
            "the notes helper is missing. Looked for {} (debug build only), then {} and {}",
            self.development.display(),
            self.bundled_in_resources.display(),
            self.bundled_flat.display()
        ))
    }
}

/// Resolve the helper for the running app.
pub fn resolve_executable(resource_dir: Option<&Path>) -> Result<PathBuf, String> {
    ExecutableSearch::for_app(resource_dir).pick(cfg!(debug_assertions))
}

// MARK: - What the shell has to react to

/// An event for the webview. Implemented once, by the Tauri shell (`lib.rs`);
/// tests implement it to observe the bridge without an app.
pub trait EventSink: Send + Sync + 'static {
    /// A protocol event. `openEditor` also means "raise the window".
    fn emit_event(&self, event: &Event);

    /// The helper is gone. `expected` is true when this is the tail of a quit
    /// the shell started, so the shell can tell "saved and left" from "died".
    fn emit_helper_exit(&self, exit: &HelperExit);
}

/// Why the helper stopped, in words a person can read in a dialog.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct HelperExit {
    pub reason: String,
    /// Exit status if it was reaped in time; `None` for a signal or a live-on
    /// -arrival race.
    pub code: Option<i32>,
    /// True when the shell asked it to quit, so this is not a failure.
    pub expected: bool,
}

impl HelperExit {
    /// A sentence for a log or a dialog.
    pub fn describe(&self) -> String {
        match (self.expected, self.code) {
            (true, Some(code)) => format!("the notes helper saved and exited ({code})"),
            (false, Some(code)) => format!("the notes helper exited with status {code}"),
            (false, None) => self.reason.clone(),
            (true, None) => format!("the notes helper stopped while quitting: {}", self.reason),
        }
    }
}

// MARK: - Failures the caller (and the frontend) sees

/// A transport failure, as opposed to a command the helper refused. The frontend
/// gets the `Display` form, so these read as sentences.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Failure {
    /// The shell is shutting down; nothing may be sent to the helper.
    Stopped,
    /// The helper's stdin is closed or the write failed.
    NotDelivered(String),
    /// The request was written but the helper never answered.
    Timeout { command: Command, after: Duration },
    /// The helper died with requests in flight.
    HelperGone(String),
}
impl Failure {
    pub fn is_timeout(&self) -> bool {
        matches!(self, Failure::Timeout { .. })
    }
}

impl fmt::Display for Failure {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Failure::Stopped => {
                formatter.write_str("the notes helper has stopped; SpeakEasy is quitting")
            }
            Failure::NotDelivered(reason) => {
                write!(formatter, "could not reach the notes helper: {reason}")
            }
            Failure::Timeout { command, after } => write!(
                formatter,
                "{command} got no answer from the notes helper within {:.1}s",
                after.as_secs_f64()
            ),
            Failure::HelperGone(reason) => {
                write!(formatter, "the notes helper stopped: {reason}")
            }
        }
    }
}

impl std::error::Error for Failure {}

/// Timeout policy per command. Five seconds covers every command that only
/// touches memory; the ones that hit the disk or the PowerPoint reader get more,
/// because a timeout there would report a failure for work that then succeeds.
pub fn request_timeout(command: Command) -> Duration {
    match command {
        Command::ImportPowerPoint => Duration::from_secs(120),
        Command::RenderPreview => Duration::from_secs(30),
        Command::OpenDeck | Command::NewDeck | Command::RenameDeck => Duration::from_secs(15),
        Command::Snapshot => Duration::from_secs(10),
        Command::Quit => QUIT_TIMEOUT,
        _ => DEFAULT_REQUEST_TIMEOUT,
    }
}

// MARK: - Lifecycle

const RUNNING: u8 = 0;
const CLOSING: u8 = 1;
const GONE: u8 = 2;

/// Where the shell is in the helper's life. This is the replacement for v1's
/// single `EXITING: AtomicBool`, which was set from `ExitRequested`, from
/// `RunEvent::Exit` *and* from the helper-reader thread, and never cleared — so
/// one spurious exit request permanently turned "close the window" into "kill
/// the app" and the helper's save was skipped.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Lifecycle {
    /// Accepting commands.
    Running,
    /// The quit handshake is in progress. No new work.
    Closing,
    /// The helper has stopped.
    Gone,
}

impl Lifecycle {
    fn from_byte(byte: u8) -> Self {
        match byte {
            RUNNING => Lifecycle::Running,
            CLOSING => Lifecycle::Closing,
            _ => Lifecycle::Gone,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Lifecycle::Running => "running",
            Lifecycle::Closing => "closing",
            Lifecycle::Gone => "gone",
        }
    }
}

/// The answer to "may I start the quit handshake?".
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ShutdownStart {
    /// You own the shutdown; call [`Bridge::shutdown`].
    Started,
    /// Another quit is already in flight; do not start a second one.
    InProgress,
    /// The helper is already gone; nothing to wait for.
    AlreadyGone,
}

// MARK: - Correlation

struct Pending {
    command: Command,
    sent: Instant,
    reply: oneshot::Sender<Response>,
}

/// Requests that have been written and are waiting for their reply.
///
/// One mutex, held only for a map insert or remove — never across a write, an
/// await, or a lock on anything else.
#[derive(Default)]
struct PendingRequests {
    entries: Mutex<HashMap<u64, Pending>>,
}

impl PendingRequests {
    fn register(&self, id: u64, command: Command, reply: oneshot::Sender<Response>) {
        let entry = Pending { command, sent: Instant::now(), reply };
        let previous = lock(&self.entries).insert(id, entry);
        debug_assert!(previous.is_none(), "request id {id} was already in flight");
    }

    /// Take the entry a response belongs to. `None` means the id is unknown: a
    /// reply that arrived after its caller timed out, or a helper bug.
    fn take(&self, id: u64) -> Option<Pending> {
        lock(&self.entries).remove(&id)
    }

    fn drain(&self) -> Vec<(u64, Pending)> {
        lock(&self.entries).drain().collect()
    }

    fn len(&self) -> usize {
        lock(&self.entries).len()
    }
}

// MARK: - The bridge

/// Messages for the writer thread. `Close` exists so shutdown can end the
/// helper's input immediately even if a `request` is mid-flight holding a clone
/// of the sender.
enum Outgoing {
    Line(String),
    Close,
}

struct Inner {
    child: Mutex<Option<Child>>,
    writer: Mutex<Option<Sender<Outgoing>>>,
    pending: PendingRequests,
    next_id: AtomicU64,
    snapshot: Mutex<Option<Snapshot>>,
    last_exit: Mutex<Option<HelperExit>>,
    lifecycle: AtomicU8,
    sink: Arc<dyn EventSink>,
}

/// A handle to the helper process. Cheap to clone; all clones share one child.
#[derive(Clone)]
pub struct Bridge {
    inner: Arc<Inner>,
}

impl Bridge {
    /// Start the helper. Two threads are attached to it before this returns:
    /// one draining stdout, one feeding stdin.
    pub fn spawn(executable: &Path, sink: Arc<dyn EventSink>) -> Result<Bridge, String> {
        let mut child = Process::new(executable)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            // stderr is logs and is never parsed; let it reach the same terminal
            // the shell logs to.
            .stderr(Stdio::inherit())
            .spawn()
            .map_err(|error| {
                format!("could not start the notes helper at {}: {error}", executable.display())
            })?;

        let (stdin, stdout) = match (child.stdin.take(), child.stdout.take()) {
            (Some(stdin), Some(stdout)) => (stdin, stdout),
            _ => {
                if let Err(error) = child.kill() {
                    log_error!("could not stop the helper after a failed start: {error}");
                }
                return Err("the notes helper started without a stdin/stdout pipe".to_string());
            }
        };

        let (sender, receiver) = mpsc::channel();
        if let Err(error) = thread::Builder::new()
            .name("bridge-writer".into())
            .spawn(move || writer_loop(stdin, receiver))
        {
            if let Err(stop_error) = child.kill() {
                log_error!("could not stop the helper after a failed start: {stop_error}");
            }
            return Err(format!("could not start the bridge's writer thread: {error}"));
        }

        let bridge = Bridge {
            inner: Arc::new(Inner {
                child: Mutex::new(Some(child)),
                writer: Mutex::new(Some(sender)),
                pending: PendingRequests::default(),
                next_id: AtomicU64::new(1),
                snapshot: Mutex::new(None),
                last_exit: Mutex::new(None),
                lifecycle: AtomicU8::new(RUNNING),
                sink,
            }),
        };

        let reader_inner = Arc::clone(&bridge.inner);
        if let Err(error) = thread::Builder::new()
            .name("bridge-reader".into())
            .spawn(move || reader_loop(reader_inner, stdout))
        {
            log_error!("could not start the bridge's reader thread: {error}");
            bridge.force_kill();
            return Err(format!("could not start the bridge's reader thread: {error}"));
        }

        log_info!("notes helper started from {}", executable.display());
        Ok(bridge)
    }

    pub fn lifecycle(&self) -> Lifecycle {
        Lifecycle::from_byte(self.inner.lifecycle.load(Ordering::SeqCst))
    }

    pub fn is_running(&self) -> bool {
        self.lifecycle() == Lifecycle::Running
    }

    /// The last snapshot the helper broadcast, if any. This is what the canvas
    /// paints from on first load, before any event has been emitted to a webview
    /// that did not exist yet.
    pub fn snapshot(&self) -> Option<Snapshot> {
        lock(&self.inner.snapshot).clone()
    }

    /// Why the helper stopped, once it has.
    pub fn last_exit(&self) -> Option<HelperExit> {
        lock(&self.inner.last_exit).clone()
    }

    /// Claim the quit. Only the first caller gets `Started`.
    pub fn begin_shutdown(&self) -> ShutdownStart {
        match self
            .inner
            .lifecycle
            .compare_exchange(RUNNING, CLOSING, Ordering::SeqCst, Ordering::SeqCst)
        {
            Ok(_) => ShutdownStart::Started,
            Err(GONE) => ShutdownStart::AlreadyGone,
            Err(_) => ShutdownStart::InProgress,
        }
    }

    // MARK: Requests

    /// Whether a command may be written right now. `quit` is the one exception:
    /// the shell claims the shutdown *first*, then sends the handshake, so
    /// refusing everything once closing would mean never sending `quit` at all.
    fn refusal(&self, command: Command) -> Option<Failure> {
        match self.lifecycle() {
            Lifecycle::Running => None,
            Lifecycle::Closing if command == Command::Quit => None,
            _ => Some(Failure::Stopped),
        }
    }

    /// Send `command` and wait for the reply with that id.
    pub async fn request(&self, command: Command, args: Value) -> Result<Response, Failure> {
        self.request_with_timeout(command, args, request_timeout(command)).await
    }

    /// Same, with an explicit deadline. Used by the quit handshake, which has its
    /// own 2 s budget from the protocol.
    pub async fn request_with_timeout(
        &self,
        command: Command,
        args: Value,
        limit: Duration,
    ) -> Result<Response, Failure> {
        if let Some(failure) = self.refusal(command) {
            return Err(failure);
        }

        let id = self.inner.next_id.fetch_add(1, Ordering::Relaxed);
        let line = Request::new(id, command, args)
            .to_line()
            .map_err(|error| Failure::NotDelivered(format!("the request could not be encoded: {error}")))?;

        // Register before writing: the reply can arrive on the reader thread
        // before `send` has even returned.
        let (reply, waiting) = oneshot::channel();
        self.inner.pending.register(id, command, reply);

        if let Err(failure) = self.queue(Outgoing::Line(line)) {
            // Nothing will answer a request that never left, so cancel it here
            // rather than leaving the caller to time out.
            self.inner.pending.take(id);
            return Err(failure);
        }

        match with_timeout(limit, waiting).await {
            Ok(Ok(response)) => {
                if response.ok {
                    log_debug!("{command} ({id}) {}", response.summary());
                } else {
                    log_warn!("{command} ({id}) {}", response.summary());
                }
                Ok(response)
            }
            Ok(Err(_closed)) => {
                // `helper_gone` drops the senders after failing every request,
                // so this is the death path, not a normal reply.
                Err(Failure::HelperGone(
                    self.last_exit().map(|exit| exit.reason).unwrap_or_else(|| "it stopped".into()),
                ))
            }
            Err(_elapsed) => {
                self.inner.pending.take(id);
                log_error!("{command} ({id}) timed out after {limit:?}");
                Err(Failure::Timeout { command, after: limit })
            }
        }
    }

    // MARK: Shutdown

    /// The documented handshake: `quit`, wait up to 2 s for the reply, close
    /// stdin, wait for exit, terminate, then kill. Returns what actually
    /// happened so the caller can log it honestly.
    pub async fn shutdown(&self) -> ShutdownReport {
        let mut report = ShutdownReport { quit: QuitHandshake::NotAttempted, termination: Termination::AlreadyGone };

        // Whatever the caller did before, from here on nothing new is accepted.
        // `quit` is the exception, below. Losing this race is expected: the
        // shell claims the shutdown before calling in.
        if self
            .inner
            .lifecycle
            .compare_exchange(RUNNING, CLOSING, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            log_debug!("shutdown began while the shell had already claimed it");
        }

        if self.lifecycle() != Lifecycle::Gone {
            // 1. Ask it to save. Everything after this point is a backstop; this
            //    is the step that must not be pre-empted.
            let no_args = Value::Object(serde_json::Map::new());
            report.quit = match self.request_with_timeout(Command::Quit, no_args, QUIT_TIMEOUT).await {
                Ok(response) if response.ok => QuitHandshake::Acknowledged,
                Ok(response) => QuitHandshake::Rejected(
                    response.error.map(|error| error.to_string()).unwrap_or_else(|| "no reason given".into()),
                ),
                Err(failure) if failure.is_timeout() => QuitHandshake::TimedOut,
                Err(failure) => QuitHandshake::NotDelivered(failure.to_string()),
            };
        }

        // 2. EOF is the protocol's own "the editor is gone": a helper that never
        //    saw the quit line still saves and exits 0 when stdin closes.
        self.close_input();

        // 3. Waiting on a child is blocking, so it happens off the async runtime.
        let bridge = self.clone();
        match tokio::task::spawn_blocking(move || bridge.terminate(EXIT_GRACE)).await {
            Ok(termination) => report.termination = termination,
            Err(error) => {
                log_error!("the helper termination task failed: {error}");
                report.termination = self.force_kill();
            }
        }

        log_info!("{}", report);
        report
    }

    /// Close the helper's stdin without waiting. Idempotent.
    fn close_input(&self) {
        let sender = lock(&self.inner.writer).take();
        match sender {
            Some(sender) => {
                if sender.send(Outgoing::Close).is_err() {
                    log_warn!("the helper's input was already closed");
                }
            }
            None => log_debug!("the helper's input was already closed"),
        }
    }

    /// Blocking. Waits `grace` for the helper to exit after its input closed,
    /// then SIGTERM, then SIGKILL. Never called before the quit reply or the
    /// timeout that follows it.
    pub fn terminate(&self, grace: Duration) -> Termination {
        let child = {
            let mut slot = lock(&self.inner.child);
            slot.take()
        };
        let Some(mut child) = child else {
            return Termination::AlreadyGone;
        };

        if let Some(termination) = wait_for_exit(&mut child, grace) {
            return termination;
        }

        log_warn!("the notes helper did not exit within {grace:?}; terminating it");
        signal_terminate(child.id());
        if let Some(termination) = wait_for_exit(&mut child, TERMINATE_GRACE) {
            return termination;
        }

        log_error!("the notes helper ignored SIGTERM; killing it");
        if let Err(error) = child.kill() {
            log_error!("could not kill the notes helper: {error}");
        }
        // Bounded for the same reason as `force_kill`: a quit must finish even
        // if the process cannot be reaped.
        Termination::Killed { status: poll_exit_code(&mut child, KILL_REAP_GRACE) }
    }

    /// Last resort, for the process-exit path: no waiting at all. Only reached
    /// when the handshake could not run, or after it has already finished.
    pub fn force_kill(&self) -> Termination {
        let child = {
            let mut slot = lock(&self.inner.child);
            slot.take()
        };
        let Some(mut child) = child else {
            return Termination::AlreadyGone;
        };
        log_warn!("killing the notes helper without waiting for it to save");
        if let Err(error) = child.kill() {
            log_error!("could not kill the notes helper: {error}");
        }
        // Bounded: this runs on the main thread at process exit, so it must not
        // sit in `wait()` on a pid that will not die.
        Termination::Killed { status: poll_exit_code(&mut child, KILL_REAP_GRACE) }
    }

    // MARK: Reader-side handling (called from the reader thread)

    /// Hand a line to the writer thread. Never blocks on the helper.
    fn queue(&self, outgoing: Outgoing) -> Result<(), Failure> {
        let sender = lock(&self.inner.writer).as_ref().cloned();
        let Some(sender) = sender else {
            return Err(Failure::NotDelivered("the helper's input is closed".into()));
        };
        sender
            .send(outgoing)
            .map_err(|_| Failure::NotDelivered("the writer thread has stopped".into()))
    }

    fn handle_frame(&self, frame: Frame) {
        match frame {
            Frame::Line(line) => self.handle_line(&line),
            Frame::Oversize { bytes, preview } => log_error!(
                "dropped a {bytes}-byte line from the notes helper (starts {preview:?}); \
                 the protocol is one JSON object per line"
            ),
        }
    }

    fn handle_line(&self, line: &str) {
        let value: Value = match serde_json::from_str(line) {
            Ok(value) => value,
            Err(error) => {
                log_error!(
                    "the notes helper wrote a line that is not JSON ({error}): {}",
                    truncate(line)
                );
                return;
            }
        };

        if value.get("event").is_some() {
            match serde_json::from_value::<Event>(value) {
                Ok(event) => self.deliver_event(event),
                Err(error) => log_error!("malformed event from the notes helper: {error}"),
            }
        } else if value.get("id").is_some() {
            match serde_json::from_value::<Response>(value) {
                Ok(response) => self.deliver_response(response),
                Err(error) => log_error!("malformed response from the notes helper: {error}"),
            }
        } else {
            log_error!(
                "the notes helper wrote a line with neither \"event\" nor \"id\": {}",
                truncate(line)
            );
        }
    }

    fn deliver_response(&self, response: Response) {
        match self.inner.pending.take(response.id) {
            Some(pending) => {
                log_debug!(
                    "{} ({}) replied in {:?}",
                    pending.command,
                    response.id,
                    pending.sent.elapsed()
                );
                let id = response.id;
                if pending.reply.send(response).is_err() {
                    log_warn!(
                        "a reply to {} ({id}) arrived after its caller gave up",
                        pending.command
                    );
                }
            }
            None => log_warn!(
                "response {} matches no request in flight ({} pending); it was dropped",
                response.id,
                self.inner.pending.len()
            ),
        }
    }

    fn deliver_event(&self, event: Event) {
        if event.event == EventKind::Snapshot {
            match &event.snapshot {
                Some(snapshot) => {
                    log_debug!("snapshot at revision {} received", snapshot.revision);
                    *lock(&self.inner.snapshot) = Some(snapshot.clone());
                }
                None => log_error!("a snapshot event arrived with no snapshot in it"),
            }
        }
        self.inner.sink.emit_event(&event);
    }

    /// stdout ended, or reading it failed. Fails everything in flight, records
    /// why, and tells the shell.
    fn helper_gone(&self, failure: Option<String>) {
        let previous = self.inner.lifecycle.swap(GONE, Ordering::SeqCst);
        if previous == GONE {
            log_warn!("the notes helper was already reported gone; ignoring a second exit");
            return;
        }
        let expected = previous == CLOSING;

        // The writer thread's stdin is useless now; dropping it lets the thread
        // finish instead of sitting on a channel nobody will send to.
        if let Some(sender) = lock(&self.inner.writer).take() {
            drop(sender);
        }

        let code = {
            // Reaping needs `&mut Child`. Take it, look without holding the lock
            // (a poll can take a moment), then hand it back so `terminate` and
            // `force_kill` can still reach a helper that ignores EOF.
            let child = lock(&self.inner.child).take();
            match child {
                Some(mut child) => {
                    let code = poll_exit_code(&mut child, EXIT_LOOKUP_GRACE);
                    // `terminate` never puts a child back, so an empty slot here
                    // means nothing else is managing it.
                    let mut slot = lock(&self.inner.child);
                    if slot.is_none() {
                        *slot = Some(child);
                    }
                    code
                }
                None => None,
            }
        };

        let pending = self.inner.pending.drain();
        if !pending.is_empty() {
            log_warn!("{} request(s) were in flight when the notes helper stopped", pending.len());
        }
        for (id, entry) in pending {
            let response = Response::failure(
                id,
                ErrorCode::InternalError,
                "the notes helper stopped before answering",
            );
            if entry.reply.send(response).is_err() {
                log_debug!("{} ({id}) had already given up", entry.command);
            }
        }

        let reason = match (failure, code) {
            (Some(failure), _) => failure,
            (None, Some(0)) => "it exited on its own".to_string(),
            (None, Some(code)) => format!("it exited with status {code}"),
            (None, None) => "its output closed".to_string(),
        };
        let exit = HelperExit { reason, code, expected };
        log_info!("{}", exit.describe());

        *lock(&self.inner.last_exit) = Some(exit.clone());
        self.inner.sink.emit_helper_exit(&exit);
    }
}

// MARK: - Threads

/// Owns the helper's stdin for the process's whole life, so a write never needs
/// a lock on `Child`.
fn writer_loop(mut stdin: ChildStdin, receiver: Receiver<Outgoing>) {
    while let Ok(outgoing) = receiver.recv() {
        let line = match outgoing {
            Outgoing::Line(line) => line,
            Outgoing::Close => break,
        };
        if let Err(error) = write_line(&mut stdin, &line) {
            log_error!("could not write to the notes helper (it is no longer reading): {error}");
            break;
        }
    }
    // Closing stdin *is* the message "the editor is gone" — the helper saves and
    // exits 0 on EOF, which is why nothing here kills it.
    if let Err(error) = stdin.flush() {
        log_warn!("could not flush the notes helper's input: {error}");
    }
    drop(stdin);
    log_debug!("the notes helper's input is closed");
}

fn write_line(stdin: &mut ChildStdin, line: &str) -> std::io::Result<()> {
    stdin.write_all(line.as_bytes())?;
    stdin.write_all(b"\n")?;
    stdin.flush()
}

/// Reads stdout until it ends, framing and dispatching every message.
fn reader_loop(inner: Arc<Inner>, stdout: std::process::ChildStdout) {
    let bridge = Bridge { inner };
    let mut framer = LineFramer::default();
    let mut reader = BufReader::new(stdout);
    let mut chunk = [0u8; 8192];
    let mut failure: Option<String> = None;

    loop {
        match reader.read(&mut chunk) {
            Ok(0) => break,
            Ok(read) => {
                for frame in framer.push(&chunk[..read]) {
                    bridge.handle_frame(frame);
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => {
                failure = Some(format!("reading its output failed: {error}"));
                break;
            }
        }
    }

    for frame in framer.flush() {
        bridge.handle_frame(frame);
    }
    bridge.helper_gone(failure);
}

// MARK: - Shutdown vocabulary

/// What became of the `quit` request.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum QuitHandshake {
    NotAttempted,
    Acknowledged,
    /// The helper answered, but refused. It should not happen; if it does, the
    /// message is worth showing.
    Rejected(String),
    TimedOut,
    NotDelivered(String),
}

/// What became of the process.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Termination {
    AlreadyGone,
    Exited { status: Option<i32> },
    Terminated { status: Option<i32> },
    Killed { status: Option<i32> },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ShutdownReport {
    pub quit: QuitHandshake,
    pub termination: Termination,
}

impl fmt::Display for ShutdownReport {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let quit = match &self.quit {
            QuitHandshake::NotAttempted => "no quit request was sent",
            QuitHandshake::Acknowledged => "the notes helper saved and acknowledged quit",
            QuitHandshake::Rejected(reason) => return write!(formatter, "the notes helper refused to quit: {reason}"),
            QuitHandshake::TimedOut => "the notes helper did not answer quit within 2s",
            QuitHandshake::NotDelivered(reason) => return write!(formatter, "quit was not delivered: {reason}"),
        };
        let termination = match self.termination {
            Termination::AlreadyGone => "it had already exited",
            Termination::Exited { .. } => "it exited on its own",
            Termination::Terminated { .. } => "it had to be terminated",
            Termination::Killed { .. } => "it had to be killed",
        };
        write!(formatter, "{quit}; {termination}")
    }
}

// MARK: - Small helpers

/// Poll `try_wait` for up to `grace`. Blocking, by design; call it from a
/// blocking context.
fn wait_for_exit(child: &mut Child, grace: Duration) -> Option<Termination> {
    let deadline = Instant::now() + grace;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return Some(Termination::Exited { status: status.code() }),
            Ok(None) => {}
            Err(error) => {
                log_warn!("could not check whether the notes helper exited: {error}");
                return None;
            }
        }
        if Instant::now() >= deadline {
            return None;
        }
        thread::sleep(POLL_INTERVAL);
    }
}

/// The exit status of a child that has just closed its output, if it has
/// finished exiting by now.
fn poll_exit_code(child: &mut Child, grace: Duration) -> Option<i32> {
    let deadline = Instant::now() + grace;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return status.code(),
            Ok(None) => {}
            Err(error) => {
                log_warn!("could not read the notes helper's exit status: {error}");
                return None;
            }
        }
        if Instant::now() >= deadline {
            return None;
        }
        thread::sleep(POLL_INTERVAL);
    }
}

#[cfg(unix)]
fn signal_terminate(pid: u32) {
    // SAFETY: `kill` is safe to call with any pid. A stale pid is possible in
    // principle, and the window is as small as it can be: the child was not yet
    // reaped, so on unix the pid cannot have been recycled.
    let result = unsafe { libc::kill(pid as libc::pid_t, libc::SIGTERM) };
    if result != 0 {
        log_warn!("could not send SIGTERM to the notes helper: {}", std::io::Error::last_os_error());
    }
}

#[cfg(not(unix))]
fn signal_terminate(_pid: u32) {
    // Windows has no SIGTERM; the kill in `terminate` is the only step there.
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    match mutex.lock() {
        Ok(guard) => guard,
        Err(poisoned) => {
            // A panic in one handler must not take the whole transport down with
            // it: the state behind these locks is a map and a process handle,
            // both of which stay usable.
            log_error!("a bridge lock was poisoned; using its last known state");
            poisoned.into_inner()
        }
    }
}

fn truncate(line: &str) -> String {
    const LIMIT: usize = 200;
    if line.len() <= LIMIT {
        return line.to_string();
    }
    let mut end = LIMIT;
    while !line.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}…", &line[..end])
}

// MARK: - Tests

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::Mutex as StdMutex;

    #[derive(Default)]
    struct RecordingSink {
        events: StdMutex<Vec<Event>>,
        exits: StdMutex<Vec<HelperExit>>,
    }

    impl EventSink for RecordingSink {
        fn emit_event(&self, event: &Event) {
            self.events.lock().unwrap().push(event.clone());
        }

        fn emit_helper_exit(&self, exit: &HelperExit) {
            self.exits.lock().unwrap().push(exit.clone());
        }
    }

    fn test_bridge(sink: Arc<RecordingSink>) -> Bridge {
        Bridge {
            inner: Arc::new(Inner {
                child: Mutex::new(None),
                writer: Mutex::new(None),
                pending: PendingRequests::default(),
                next_id: AtomicU64::new(1),
                snapshot: Mutex::new(None),
                last_exit: Mutex::new(None),
                lifecycle: AtomicU8::new(RUNNING),
                sink,
            }),
        }
    }

    #[test]
    fn responses_correlate_by_id_regardless_of_arrival_order() {
        let bridge = test_bridge(Arc::new(RecordingSink::default()));
        let (first_tx, first_rx) = oneshot::channel();
        let (second_tx, second_rx) = oneshot::channel();
        let (third_tx, third_rx) = oneshot::channel();
        bridge.inner.pending.register(1, Command::UpdateCard, first_tx);
        bridge.inner.pending.register(2, Command::Advance, second_tx);
        bridge.inner.pending.register(3, Command::Scroll, third_tx);

        // Arrive in the worst order, and interleaved with a duplicate.
        bridge.deliver_response(Response::success(2, Some(7), None));
        bridge.deliver_response(Response::failure(3, ErrorCode::MissingArgument, "needs lines"));
        bridge.deliver_response(Response::success(1, Some(9), Some(serde_json::json!({"path": "/tmp/a.png"}))));

        let first = first_rx.blocking_recv().expect("first reply");
        let second = second_rx.blocking_recv().expect("second reply");
        let third = third_rx.blocking_recv().expect("third reply");
        assert_eq!((first.id, first.revision), (1, Some(9)));
        assert_eq!(first.result.unwrap()["path"], "/tmp/a.png");
        assert_eq!((second.id, second.revision), (2, Some(7)));
        assert_eq!(third.id, 3);
        assert!(!third.ok);
        assert_eq!(chain_len(&bridge), 0, "every entry is consumed");
    }

    #[test]
    fn an_unknown_response_id_is_dropped_without_disturbing_the_others() {
        let bridge = test_bridge(Arc::new(RecordingSink::default()));
        let (tx, rx) = oneshot::channel();
        bridge.inner.pending.register(4, Command::Snapshot, tx);

        bridge.deliver_response(Response::success(99, Some(1), None));
        assert_eq!(chain_len(&bridge), 1, "the unknown id consumed nothing");

        bridge.deliver_response(Response::success(4, Some(2), None));
        assert_eq!(rx.blocking_recv().unwrap().revision, Some(2));
    }

    #[test]
    fn a_reply_after_the_caller_gave_up_is_absorbed() {
        let bridge = test_bridge(Arc::new(RecordingSink::default()));
        let (tx, rx) = oneshot::channel();
        bridge.inner.pending.register(5, Command::RenderPreview, tx);
        drop(rx);
        // No panic, no leaked entry.
        bridge.deliver_response(Response::success(5, Some(3), None));
        assert_eq!(chain_len(&bridge), 0);
    }

    #[test]
    fn a_snapshot_event_is_cached_and_forwarded() {
        let sink = Arc::new(RecordingSink::default());
        let bridge = test_bridge(Arc::clone(&sink));
        assert!(bridge.snapshot().is_none());

        let snapshot = Snapshot { revision: 5, ..Snapshot::default() };
        bridge.deliver_event(Event::snapshot(snapshot.clone()));
        assert_eq!(bridge.snapshot(), Some(snapshot));
        assert_eq!(sink.events.lock().unwrap().len(), 1);

        // A notice carries no state and must not clear what is cached.
        bridge.deliver_event(Event {
            event: EventKind::Notice,
            snapshot: None,
            message: Some("12 slides, 9 with notes".into()),
        });
        assert_eq!(bridge.snapshot().unwrap().revision, 5);
        assert_eq!(sink.events.lock().unwrap().len(), 2);
    }

    #[test]
    fn a_snapshot_event_without_a_snapshot_leaves_the_cache_alone() {
        let sink = Arc::new(RecordingSink::default());
        let bridge = test_bridge(Arc::clone(&sink));
        bridge.deliver_event(Event::snapshot(Snapshot { revision: 2, ..Snapshot::default() }));
        bridge.deliver_event(Event { event: EventKind::Snapshot, snapshot: None, message: None });
        assert_eq!(bridge.snapshot().unwrap().revision, 2);
    }

    #[test]
    fn malformed_lines_do_not_stop_the_stream() {
        let sink = Arc::new(RecordingSink::default());
        let bridge = test_bridge(Arc::clone(&sink));
        bridge.handle_line("not json at all");
        bridge.handle_line(r#"{"id":1,"ok":"yes"}"#);
        bridge.handle_line(r#"{"nothing":"recognisable"}"#);
        bridge.handle_line(r#"{"event":"notice","message":"still here"}"#);
        assert_eq!(sink.events.lock().unwrap().len(), 1);
    }

    #[test]
    fn helper_gone_fails_everything_in_flight_and_reports_once() {
        let sink = Arc::new(RecordingSink::default());
        let bridge = test_bridge(Arc::clone(&sink));
        let (tx, rx) = oneshot::channel();
        bridge.inner.pending.register(7, Command::UpdateCard, tx);
        assert_eq!(bridge.lifecycle(), Lifecycle::Running);

        bridge.helper_gone(Some("it crashed".into()));

        let response = rx.blocking_recv().expect("the request is answered");
        assert!(!response.ok);
        assert_eq!(response.error.unwrap().code, ErrorCode::InternalError);
        assert_eq!(bridge.lifecycle(), Lifecycle::Gone);
        assert_eq!(bridge.last_exit().unwrap().reason, "it crashed");
        assert!(!bridge.last_exit().unwrap().expected);
        assert_eq!(sink.exits.lock().unwrap().len(), 1);

        // A second call must not re-announce the death.
        bridge.helper_gone(None);
        assert_eq!(sink.exits.lock().unwrap().len(), 1);
        assert_eq!(chain_len(&bridge), 0);
    }

    #[test]
    fn a_quit_the_shell_asked_for_is_reported_as_expected() {
        let sink = Arc::new(RecordingSink::default());
        let bridge = test_bridge(Arc::clone(&sink));
        assert_eq!(bridge.begin_shutdown(), ShutdownStart::Started);
        bridge.helper_gone(None);
        let exit = bridge.last_exit().unwrap();
        assert!(exit.expected, "a quit we started is not a crash");
        assert_eq!(bridge.begin_shutdown(), ShutdownStart::AlreadyGone);
    }

    #[test]
    fn begin_shutdown_is_claimed_by_exactly_one_caller() {
        let bridge = test_bridge(Arc::new(RecordingSink::default()));
        assert_eq!(bridge.begin_shutdown(), ShutdownStart::Started);
        assert_eq!(bridge.begin_shutdown(), ShutdownStart::InProgress);
        assert_eq!(bridge.lifecycle(), Lifecycle::Closing);
    }

    #[test]
    fn a_request_while_closing_is_refused_without_touching_the_pipe() {
        let bridge = test_bridge(Arc::new(RecordingSink::default()));
        bridge.begin_shutdown();
        let runtime = tokio::runtime::Builder::new_current_thread().build().unwrap();
        let failure = runtime
            .block_on(bridge.request(Command::Advance, serde_json::json!({"delta": 1})))
            .expect_err("must refuse");
        assert_eq!(failure, Failure::Stopped);
        assert_eq!(chain_len(&bridge), 0, "a refused request leaves nothing pending");
    }

    #[test]
    fn timeouts_are_generous_where_the_disk_is_involved() {
        assert_eq!(request_timeout(Command::UpdateCard), Duration::from_secs(5));
        assert!(request_timeout(Command::ImportPowerPoint) > request_timeout(Command::Snapshot));
        assert_eq!(request_timeout(Command::Quit), QUIT_TIMEOUT);
    }

    #[test]
    fn the_executable_search_prefers_the_development_binary_then_the_bundle() {
        let root = std::env::temp_dir().join(format!("speakeasy-pick-{}", std::process::id()));
        let dev = root.join("dev/speakeasy-native");
        fs::create_dir_all(dev.parent().unwrap()).unwrap();
        let search = ExecutableSearch {
            development: dev.clone(),
            bundled_in_resources: root.join("resources/speakeasy-native"),
            bundled_flat: root.join("speakeasy-native"),
        };

        // Nothing on disk: an error that names every place tried.
        let error = search.pick(false).expect_err("nothing exists").to_string();
        assert!(error.contains("resources/speakeasy-native"), "{error}");
        assert!(error.contains("speakeasy-native"), "{error}");

        // A release build ignores the dev binary even when it is there.
        fs::write(&dev, b"#!/bin/sh\n").unwrap();
        assert_eq!(search.pick(true).unwrap(), dev);
        assert!(search.pick(false).is_err(), "release must not run a repo binary");

        // The bundled copy wins over the flat one.
        fs::create_dir_all(search.bundled_in_resources.parent().unwrap()).unwrap();
        fs::write(&search.bundled_in_resources, b"bin").unwrap();
        fs::write(&search.bundled_flat, b"bin").unwrap();
        assert_eq!(search.pick(false).unwrap(), search.bundled_in_resources);

        let _ = fs::remove_dir_all(&root);
    }

    fn chain_len(bridge: &Bridge) -> usize {
        bridge.inner.pending.len()
    }
}
