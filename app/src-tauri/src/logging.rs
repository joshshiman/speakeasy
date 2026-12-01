//! Diagnostics, to stderr.
//!
//! Nothing here is a logging framework: the shell has one failure surface the
//! user can act on (the window) and one the developer reads (the terminal, or
//! Console.app for a bundled build). What it does replace is v1's habit of
//! writing `let _ = ...` around every emit, control-channel message and process
//! signal, which is why a helper that died with a reason looked exactly like a
//! helper that had never started.
//!
//! Rules: an error that stops something working is `log_error!`; something that
//! worked but not as asked is `log_warn!`; anything else is `log_info!` /
//! `log_debug!` and only shows up in a debug build.

macro_rules! log_error {
    ($($arg:tt)*) => {
        eprintln!("[speakeasy] error: {}", format_args!($($arg)*))
    };
}

macro_rules! log_warn {
    ($($arg:tt)*) => {
        eprintln!("[speakeasy] warn:  {}", format_args!($($arg)*))
    };
}

macro_rules! log_info {
    ($($arg:tt)*) => {
        eprintln!("[speakeasy] info:  {}", format_args!($($arg)*))
    };
}

macro_rules! log_debug {
    ($($arg:tt)*) => {
        if cfg!(debug_assertions) {
            eprintln!("[speakeasy] debug: {}", format_args!($($arg)*))
        }
    };
}

pub(crate) use {log_debug, log_error, log_info, log_warn};
