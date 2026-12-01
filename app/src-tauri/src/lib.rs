// The desktop shell.
//
// The editor is a web view. The pane, the notes document and everything else
// AppKit-shaped live in `speakeasy-native`, a Swift helper this process starts
// and supervises. PROTOCOL.md is the contract between them; `bridge.rs` is the
// transport and `protocol.rs` is the typed mirror of it.
//
// What lives here, and only here:
//
//   * starting the helper and handing its events to the web view,
//   * the three commands the frontend calls,
//   * close-to-hide: closing the editor hides it, because the pane is the point
//     and it should not vanish with the editor window,
//   * quitting: the documented handshake (`quit`, wait, close stdin, terminate,
//     kill) and the one case where the app leaves on its own — the helper died.
//
// Not here, unlike v1: global shortcuts. They were registered in Rust from the
// helper's state, which is what produced the circular wait between the helper
// reader and the shortcut registry, and the protocol has no `shortcut` command
// in the rewrite. The helper owns its own hotkeys.
//
// Threading: nothing in this file blocks. `bridge_request` is async and awaits a
// oneshot, never a pipe; the blocking half of shutdown runs on a blocking
// thread inside `bridge.rs`.

// Modules are public so the acceptance tests in `tests/` can drive the real
// transport against a real child process. Nothing outside this crate is expected
// to use them.
pub mod bridge;
pub mod framing;
mod logging;
pub mod protocol;

use std::sync::Arc;
use std::thread;
use std::time::Duration;

use serde::Serialize;
use serde_json::Value;
use tauri::{AppHandle, Emitter, Manager, RunEvent, State, WindowEvent};

use crate::bridge::{
    Bridge, EventSink, HelperExit, Lifecycle, ShutdownStart, Termination,
};
use crate::logging::{log_debug, log_error, log_info, log_warn};
use crate::protocol::{
    normalize_args, Command, Event, EventKind, Response, Snapshot, UnknownCommand, EVENT_CHANNEL,
    EXIT_CHANNEL,
};

/// How long the web view gets to paint "the helper stopped, here is why" before
/// the process leaves. The app has no document of its own to keep alive, and a
/// window whose owner is gone is worse than no window.
const EXIT_NOTICE_GRACE: Duration = Duration::from_millis(400);

// MARK: - The webview side of the bridge

/// The bridge talks to this; it is the only place the two worlds meet.
struct ShellSink {
    app: AppHandle,
}

impl EventSink for ShellSink {
    fn emit_event(&self, event: &Event) {
        // The menu bar item's "Open SpeakEasy" arrives as an event, not a
        // command, so the shell has to act on it rather than just forward it.
        if event.event == EventKind::OpenEditor {
            show_main(&self.app);
        }
        if let Err(error) = self.app.emit(EVENT_CHANNEL, event) {
            log_error!("could not deliver a {} event to the editor: {error}", match event.event {
                EventKind::Snapshot => "snapshot",
                EventKind::Notice => "notice",
                EventKind::OpenEditor => "openEditor",
            });
        }
    }

    fn emit_helper_exit(&self, exit: &HelperExit) {
        if exit.expected {
            log_debug!("{}", exit.describe());
        } else {
            log_error!("{}", exit.describe());
        }
        if let Err(error) = self.app.emit(EXIT_CHANNEL, exit) {
            log_error!("could not tell the editor why the notes helper stopped: {error}");
        }
        if exit.expected {
            // The quit path is already running and will exit the app.
            return;
        }

        // The pane and the document owner are gone, so there is nothing left to
        // drive. Give the web view one frame to show the reason, then leave.
        let app = self.app.clone();
        let reason = exit.describe();
        if let Err(error) = thread::Builder::new()
            .name("bridge-exit".into())
            .spawn(move || {
                thread::sleep(EXIT_NOTICE_GRACE);
                log_error!("leaving because {reason}");
                app.exit(1);
            })
        {
            log_error!("could not schedule the exit after the helper stopped ({error}); exiting now");
            self.app.exit(1);
        }
    }
}

// MARK: - Commands the frontend calls

/// Send one protocol command and wait for its reply.
///
/// `Err` here means the *transport* failed — timeout, helper dead, request not
/// written. A command the helper refused comes back as `Ok(Response)` with
/// `ok: false` and an `error.code`, so the frontend can tell "the pane isn't
/// listening" from "that card no longer exists".
#[tauri::command]
async fn bridge_request(
    state: State<'_, Bridge>,
    command: String,
    args: Option<Value>,
) -> Result<Response, String> {
    let bridge = state.inner().clone();
    let command = command
        .parse::<Command>()
        .map_err(|error: UnknownCommand| error.to_string())?;
    bridge
        .request(command, normalize_args(args.unwrap_or(Value::Null)))
        .await
        .map_err(|failure| failure.to_string())
}

/// The last snapshot the helper broadcast, for a canvas that loads after the
/// event was emitted. `None` until the helper has said anything.
#[tauri::command]
fn bridge_snapshot(state: State<'_, Bridge>) -> Option<Snapshot> {
    state.inner().snapshot()
}

/// Health, for a frontend that needs to explain a dead helper on reload.
#[tauri::command]
fn bridge_status(state: State<'_, Bridge>) -> BridgeStatus {
    let bridge = state.inner();
    BridgeStatus {
        lifecycle: bridge.lifecycle().as_str().to_string(),
        exit: bridge.last_exit(),
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct BridgeStatus {
    /// `running`, `closing` or `gone`.
    lifecycle: String,
    /// Why it stopped, once it has.
    exit: Option<HelperExit>,
}

// MARK: - Window

fn show_main(app: &AppHandle) {
    let Some(window) = app.get_webview_window("main") else {
        log_error!("there is no \"main\" window to show");
        return;
    };
    if let Err(error) = window.unminimize() {
        log_warn!("could not unminimize the editor: {error}");
    }
    if let Err(error) = window.show() {
        log_error!("could not show the editor: {error}");
    }
    if let Err(error) = window.set_focus() {
        log_warn!("could not focus the editor: {error}");
    }
}

// MARK: - Entry point

pub fn run() {
    let app = tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .setup(|app| {
            let handle = app.handle().clone();
            let resource_dir = match handle.path().resource_dir() {
                Ok(dir) => Some(dir),
                Err(error) => {
                    log_warn!("could not resolve the resource directory: {error}");
                    None
                }
            };
            let executable = bridge::resolve_executable(resource_dir.as_deref())?;
            let sink = Arc::new(ShellSink { app: handle });
            let bridge = Bridge::spawn(&executable, sink)?;
            app.manage(bridge);
            Ok(())
        })
        .on_window_event(|window, event| {
            // Closing the editor hides it: the pane and the notes keep running,
            // the Dock icon brings the window back, and Cmd-Q quits for real.
            let WindowEvent::CloseRequested { api, .. } = event else {
                return;
            };
            if window.label() != "main" {
                return;
            }
            // Only hide while the helper is alive and no quit is in flight —
            // otherwise a real quit would be turned into a hidden window. v1
            // used a static `EXITING` bool set from three places and never
            // cleared, which inverted exactly this test.
            let running = window
                .app_handle()
                .try_state::<Bridge>()
                .map(|bridge| bridge.lifecycle() == Lifecycle::Running)
                .unwrap_or(true);
            if !running {
                return;
            }
            api.prevent_close();
            if let Err(error) = window.hide() {
                log_warn!("could not hide the editor window: {error}");
            }
        })
        .invoke_handler(tauri::generate_handler![
            bridge_request,
            bridge_snapshot,
            bridge_status
        ])
        .build(tauri::generate_context!())
        .expect("error while building SpeakEasy");

    app.run(|handle, event| match event {
        RunEvent::ExitRequested { code, api, .. } => {
            // `code` is only set when the shell asked for the exit itself (or
            // for a restart), which means the handshake has already run.
            if code.is_some() {
                return;
            }
            let Some(bridge) = handle.try_state::<Bridge>() else {
                return;
            };
            let bridge = bridge.inner().clone();
            match bridge.begin_shutdown() {
                ShutdownStart::Started => {
                    // Hold the exit until the helper has saved. This is the step
                    // v1 got wrong: it killed first and asked afterwards.
                    api.prevent_exit();
                    let app = handle.clone();
                    tauri::async_runtime::spawn(async move {
                        let report = bridge.shutdown().await;
                        log_info!("{report}");
                        let code = match report.termination {
                            // A kill or a SIGTERM means the save may not have
                            // happened; exit non-zero so that is not invisible.
                            Termination::Killed { .. } | Termination::Terminated { .. } => 1,
                            _ => 0,
                        };
                        app.exit(code);
                    });
                }
                ShutdownStart::InProgress => {
                    api.prevent_exit();
                    log_debug!("a quit is already in progress");
                }
                ShutdownStart::AlreadyGone => {
                    // Nothing left to save; let the exit proceed.
                    log_info!("quitting with no notes helper to stop");
                }
            }
        }
        RunEvent::Exit => {
            // Backstop only: by now the handshake has either taken the child or
            // failed, and either way nothing may hang the process.
            if let Some(bridge) = handle.try_state::<Bridge>() {
                bridge.force_kill();
            }
        }
        #[cfg(target_os = "macos")]
        RunEvent::Reopen { has_visible_windows, .. } => {
            log_debug!("dock icon clicked (visible windows: {has_visible_windows})");
            show_main(handle);
        }
        _ => {}
    });
}
