// Release builds on Windows have no console; this is a no-op elsewhere.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    speakeasy_tauri_lib::run()
}
