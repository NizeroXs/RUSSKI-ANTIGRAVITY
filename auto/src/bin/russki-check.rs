#![windows_subsystem = "windows"]

use russki_auto::{patch, win};
use std::fs;
use std::io::{self, Write};
use std::os::windows::process::CommandExt;
use std::path::Path;
use std::process::Command;

const CHECK_PS1_XH: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/check.ps1.xh"));
const CHECK_PS1_LEN_STR: &str = include_str!(concat!(env!("OUT_DIR"), "/check.ps1.len"));

fn show_window() -> io::Result<()> {
    let expected_len: usize = CHECK_PS1_LEN_STR
        .trim()
        .parse()
        .map_err(|_| io::Error::other("Повреждён размер встроенного интерфейса."))?;
    let script_bytes = win::xpress_huff_decompress(CHECK_PS1_XH, expected_len)?;

    let temp = win::TempDirGuard::new("RusskiCheck-")?;
    let script = temp.path().join("check.ps1");
    fs::write(&script, script_bytes)?;
    let _ = win::extract_self_icon_to(&temp.path().join("installer.ico"));
    let system = std::env::var_os("SystemRoot").ok_or_else(|| io::Error::other("SystemRoot"))?;
    let output =
        Command::new(Path::new(&system).join(r"System32\WindowsPowerShell\v1.0\powershell.exe"))
            .creation_flags(0x08000000)
            .env("RUSSKI_CHECK", std::env::current_exe()?)
            .args([
                "-NoProfile",
                "-NonInteractive",
                "-STA",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
            ])
            .arg(script)
            .output()?;
    if !output.status.success() {
        return Err(io::Error::other(
            String::from_utf8_lossy(&output.stderr).into_owned(),
        ));
    }
    Ok(())
}

fn main() {
    let mut args = std::env::args_os().skip(1);
    if args.next().as_deref() == Some(std::ffi::OsStr::new("--scan")) {
        let Some(path) = args.next() else {
            std::process::exit(2)
        };
        let output = match patch::inspect_file_retry(Path::new(&path)) {
            Ok(r) => format!("{} {} {}", r.status(), r.original, r.changed),
            Err(e) => format!("error {} 0", e.raw_os_error().unwrap_or(0)),
        };
        let _ = writeln!(io::stdout(), "{output}");
        if output.starts_with("error") {
            std::process::exit(1);
        }
        return;
    }
    if let Err(err) = show_window() {
        win::show_error_box("Russki Check", &err.to_string());
        std::process::exit(1);
    }
}
