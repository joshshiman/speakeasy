// The desktop shell.
//
// The editor is a web view; the pane, the notes files and everything else
// AppKit-shaped live in `speakeasy-native`, a Swift helper this process starts
// and talks to over stdin/stdout, one JSON object per line.
//
// This file does four things:
//   * runs the helper and relays its messages to the web view
//   * registers the global shortcuts the helper reports (they are stored with
//     the rest of the preferences, over there)
//   * keeps the app alive when the editor window is closed, since the pane is
//     the point and it should not vanish with the editor
//   * quits when the helper does, so the menu bar item's Quit quits everything
//
// Threading note for the shortcuts: on macOS the plugin runs register and
// unregister on the main thread and blocks the caller until they finish.
// Calling them *from* the main thread therefore deadlocks. They are only ever
// called from the helper's reader thread or from async commands, never from
// a sync command or the shortcut handler.

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;

use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, Manager, RunEvent, State, WindowEvent};
use tauri_plugin_global_shortcut::{
    Builder as ShortcutBuilder, GlobalShortcutExt, Shortcut, ShortcutState,
};

static EXITING: AtomicBool = AtomicBool::new(false);

// MARK: - Helper process

struct NativeBridge {
    child: Mutex<Child>,
    latest: Arc<Mutex<Option<Value>>>,
}

impl NativeBridge {
    fn start(app: &AppHandle) -> Result<Self, String> {
        let executable = Self::executable_path(app)?;
        let mut child = Command::new(&executable)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
            .map_err(|error| format!("Could not start native pane: {error}"))?;
        let stdout = child.stdout.take().ok_or("Native pane stdout unavailable")?;
        let latest = Arc::new(Mutex::new(None));
        let reader_state = Arc::clone(&latest);
        let app_handle = app.clone();
        thread::spawn(move || {
            for line in BufReader::new(stdout).lines().map_while(Result::ok) {
                let Ok(value) = serde_json::from_str::<Value>(&line) else { continue };
                match value.get("type").and_then(Value::as_str).unwrap_or("state") {
                    "error" => {
                        let _ = app_handle.emit("native-error", value);
                    }
                    "notice" => {
                        let _ = app_handle.emit("native-notice", value);
                    }
                    "openMain" => show_main(&app_handle),
                    _ => {
                        if let Ok(mut state) = reader_state.lock() {
                            *state = Some(value.clone());
                        }
                        sync_shortcuts(&app_handle, &value);
                        let _ = app_handle.emit("native-state", value);
                    }
                }
            }
            // The helper exited: Quit from the menu bar item, or a crash.
            // Either way there is no pane left to drive, so leave with it.
            if !EXITING.swap(true, Ordering::SeqCst) {
                app_handle.exit(0);
            }
        });
        Ok(Self { child: Mutex::new(child), latest })
    }

    fn executable_path(app: &AppHandle) -> Result<PathBuf, String> {
        let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
        let development = manifest.join("../native/bin/speakeasy-native");
        if cfg!(debug_assertions) && development.exists() {
            return Ok(development);
        }
        let resources = app.path().resource_dir().map_err(|error| error.to_string())?;
        let bundled = resources.join("resources/speakeasy-native");
        if bundled.exists() {
            Ok(bundled)
        } else {
            Ok(resources.join("speakeasy-native"))
        }
    }

    fn send(&self, value: &Value) -> Result<(), String> {
        let mut child = self.child.lock().map_err(|_| "Native bridge is unavailable")?;
        let stdin = child.stdin.as_mut().ok_or("Native bridge stdin unavailable")?;
        let line = serde_json::to_string(value).map_err(|error| error.to_string())?;
        writeln!(stdin, "{line}").map_err(|error| error.to_string())?;
        stdin.flush().map_err(|error| error.to_string())
    }

    fn state(&self) -> Option<Value> {
        self.latest.lock().ok().and_then(|state| state.clone())
    }

    fn kill(&self) {
        if let Ok(mut child) = self.child.lock() {
            // Closing stdin lets the helper save and exit on its own; the kill
            // is the backstop.
            drop(child.stdin.take());
            let _ = child.kill();
        }
    }
}

// MARK: - Global shortcuts

#[derive(Default)]
struct ShortcutTable {
    /// (action, accelerator) pairs as the helper last reported them.
    wanted: Vec<(String, String)>,
    /// What is registered right now, by shortcut id.
    registered: HashMap<u32, (Shortcut, String)>,
    /// Actions whose accelerator could not be parsed or registered.
    failed: Vec<String>,
    /// True while the settings screen is recording a new key combination.
    suspended: bool,
}

struct Shortcuts(Mutex<ShortcutTable>);

/// Called with every state from the helper; re-registers only on change.
fn sync_shortcuts(app: &AppHandle, state: &Value) {
    let Some(list) = state.get("shortcuts").and_then(Value::as_array) else { return };
    let wanted: Vec<(String, String)> = list
        .iter()
        .filter_map(|item| {
            Some((
                item.get("action")?.as_str()?.to_string(),
                item.get("accelerator")?.as_str()?.to_string(),
            ))
        })
        .collect();
    let Some(shortcuts) = app.try_state::<Shortcuts>() else { return };
    {
        let Ok(mut table) = shortcuts.0.lock() else { return };
        if table.wanted == wanted {
            return;
        }
        table.wanted = wanted;
        if table.suspended {
            return;
        }
    }
    apply_shortcuts(app);
}

fn unregister_shortcuts(app: &AppHandle) {
    let Some(shortcuts) = app.try_state::<Shortcuts>() else { return };
    // Take the list, then release our lock before calling into the plugin:
    // the shortcut handler takes the same lock on the main thread.
    let old: Vec<Shortcut> = match shortcuts.0.lock() {
        Ok(mut table) => table.registered.drain().map(|(_, (s, _))| s).collect(),
        Err(_) => return,
    };
    let manager = app.global_shortcut();
    for shortcut in old {
        let _ = manager.unregister(shortcut);
    }
}

fn apply_shortcuts(app: &AppHandle) {
    unregister_shortcuts(app);
    let Some(shortcuts) = app.try_state::<Shortcuts>() else { return };
    let wanted = match shortcuts.0.lock() {
        Ok(table) => table.wanted.clone(),
        Err(_) => return,
    };

    let manager = app.global_shortcut();
    let mut registered = HashMap::new();
    let mut failed = Vec::new();
    for (action, accelerator) in wanted {
        if accelerator.is_empty() {
            continue;
        }
        match accelerator.parse::<Shortcut>() {
            Ok(shortcut) => {
                let id = shortcut.id();
                if registered.contains_key(&id) || manager.register(shortcut).is_err() {
                    failed.push(action);
                } else {
                    registered.insert(id, (shortcut, action));
                }
            }
            Err(_) => failed.push(action),
        }
    }

    if let Ok(mut table) = shortcuts.0.lock() {
        table.registered = registered;
        table.failed = failed.clone();
    }
    let _ = app.emit("shortcut-status", json!({ "failed": failed }));
}

// MARK: - Window

fn show_main(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
    }
}

// MARK: - Commands

#[tauri::command]
fn native_state(bridge: State<'_, NativeBridge>) -> Option<Value> {
    bridge.state()
}

#[tauri::command]
fn native_command(bridge: State<'_, NativeBridge>, command: Value) -> Result<(), String> {
    bridge.send(&command)
}

/// Pause the global shortcuts while a new combination is being recorded,
/// otherwise pressing the current one would fire it instead of reaching the
/// recorder. Async so it never runs on the main thread (see the note at top).
#[tauri::command]
async fn suspend_shortcuts(app: AppHandle, suspended: bool) -> Result<(), String> {
    if let Some(shortcuts) = app.try_state::<Shortcuts>() {
        if let Ok(mut table) = shortcuts.0.lock() {
            table.suspended = suspended;
        }
    }
    if suspended {
        unregister_shortcuts(&app);
    } else {
        apply_shortcuts(&app);
    }
    Ok(())
}

#[tauri::command]
fn shortcut_status(shortcuts: State<'_, Shortcuts>) -> Value {
    let failed = shortcuts
        .0
        .lock()
        .map(|table| table.failed.clone())
        .unwrap_or_default();
    json!({ "failed": failed })
}

// MARK: - Entry point

pub fn run() {
    let shortcut_plugin = ShortcutBuilder::new()
        .with_handler(|app, shortcut, event| {
            if event.state() != ShortcutState::Pressed {
                return;
            }
            let action = app.try_state::<Shortcuts>().and_then(|shortcuts| {
                shortcuts
                    .0
                    .lock()
                    .ok()
                    .and_then(|table| table.registered.get(&shortcut.id()).map(|(_, a)| a.clone()))
            });
            if let (Some(action), Some(bridge)) = (action, app.try_state::<NativeBridge>()) {
                let _ = bridge.send(&json!({ "command": "shortcut", "action": action }));
            }
        })
        .build();

    let app = tauri::Builder::default()
        .plugin(shortcut_plugin)
        .plugin(tauri_plugin_dialog::init())
        .setup(|app| {
            // Managed before the helper starts: its first state message
            // registers the shortcuts.
            app.manage(Shortcuts(Mutex::new(ShortcutTable::default())));
            let bridge = NativeBridge::start(app.handle())?;
            app.manage(bridge);
            Ok(())
        })
        .on_window_event(|window, event| {
            // Closing the editor hides it. The pane and the menu bar item keep
            // running; the Dock icon or "Open speakeasy" brings it back, and
            // Cmd-Q quits for real.
            if let WindowEvent::CloseRequested { api, .. } = event {
                if window.label() == "main" && !EXITING.load(Ordering::SeqCst) {
                    api.prevent_close();
                    let _ = window.hide();
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            native_state,
            native_command,
            suspend_shortcuts,
            shortcut_status
        ])
        .build(tauri::generate_context!())
        .expect("error while building SpeakEasy");

    app.run(|handle, event| match event {
        RunEvent::ExitRequested { .. } => {
            EXITING.store(true, Ordering::SeqCst);
        }
        RunEvent::Exit => {
            EXITING.store(true, Ordering::SeqCst);
            if let Some(bridge) = handle.try_state::<NativeBridge>() {
                bridge.kill();
            }
        }
        #[cfg(target_os = "macos")]
        RunEvent::Reopen { .. } => show_main(handle),
        _ => {}
    });
}
