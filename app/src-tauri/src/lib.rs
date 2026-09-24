use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::thread;

use serde_json::{json, Value};
use tauri::{Emitter, Manager, RunEvent, State};
use tauri_plugin_global_shortcut::{Builder as ShortcutBuilder, Code, Modifiers, Shortcut, ShortcutState};

struct NativeBridge {
    child: Mutex<Child>,
    latest: Arc<Mutex<Option<Value>>>,
}

impl NativeBridge {
    fn start(app: &tauri::AppHandle) -> Result<Self, String> {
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
                if let Ok(value) = serde_json::from_str::<Value>(&line) {
                    if let Ok(mut state) = reader_state.lock() {
                        *state = Some(value.clone());
                    }
                    let _ = app_handle.emit("native-state", value);
                }
            }
        });
        Ok(Self { child: Mutex::new(child), latest })
    }

    fn executable_path(app: &tauri::AppHandle) -> Result<PathBuf, String> {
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
            let _ = child.kill();
        }
    }
}

#[tauri::command]
fn native_state(bridge: State<'_, NativeBridge>) -> Option<Value> {
    bridge.state()
}

#[tauri::command]
fn native_command(bridge: State<'_, NativeBridge>, command: Value) -> Result<(), String> {
    bridge.send(&command)
}

pub fn run() {
    let mut shortcut_commands: HashMap<u32, Value> = HashMap::new();
    let mut shortcut_builder = ShortcutBuilder::new();
    let bindings = [
        (Shortcut::new(Some(Modifiers::CONTROL | Modifiers::ALT), Code::ArrowRight), json!({"command": "next"})),
        (Shortcut::new(Some(Modifiers::CONTROL | Modifiers::ALT), Code::ArrowLeft), json!({"command": "previous"})),
        (Shortcut::new(Some(Modifiers::CONTROL | Modifiers::ALT), Code::KeyH), json!({"command": "togglePane"})),
        (Shortcut::new(Some(Modifiers::CONTROL | Modifiers::ALT), Code::ArrowDown), json!({"command": "scroll", "direction": 1})),
        (Shortcut::new(Some(Modifiers::CONTROL | Modifiers::ALT), Code::ArrowUp), json!({"command": "scroll", "direction": -1})),
        (Shortcut::new(Some(Modifiers::CONTROL | Modifiers::ALT), Code::Space), json!({"command": "toggleAutoScroll"})),
    ];
    for (shortcut, command) in bindings {
        shortcut_commands.insert(shortcut.id(), command);
        shortcut_builder = shortcut_builder
            .with_shortcut(shortcut)
            .expect("valid SpeakEasy shortcut");
    }
    let shortcut_plugin = shortcut_builder
        .with_handler(move |app, _shortcut, event| {
            if event.state() != ShortcutState::Pressed {
                return;
            }
            if let Some(command) = shortcut_commands.get(&event.id()) {
                if let Some(bridge) = app.try_state::<NativeBridge>() {
                    let _ = bridge.send(command);
                }
            }
        })
        .build();

    let app = tauri::Builder::default()
        .plugin(shortcut_plugin)
        .plugin(tauri_plugin_dialog::init())
        .setup(|app| {
            let bridge = NativeBridge::start(app.handle())?;
            app.manage(bridge);
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![native_state, native_command])
        .build(tauri::generate_context!())
        .expect("error while building SpeakEasy");
    app.run(|handle, event| {
        if matches!(event, RunEvent::Exit) {
            handle.state::<NativeBridge>().kill();
        }
    });
}
