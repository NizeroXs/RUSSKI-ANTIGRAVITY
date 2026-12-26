#![windows_subsystem = "windows"]
use memchr::memmem;
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::os::windows::{fs::OpenOptionsExt, process::CommandExt};
use std::path::Path;
use std::process::Command;
use windows_sys::Win32::UI::WindowsAndMessaging::{MB_ICONERROR, MessageBoxW};

#[derive(Default, Debug, PartialEq)]
struct Report {
    original: usize,
    changed: usize,
    reason: bool,
    tiers: bool,
    info: bool,
    app: bool,
    server: bool,
}

impl Report {
    fn status(&self) -> &'static str {
        if !(self.app && self.server && self.reason && self.tiers && self.info) {
            return "unknown";
        }
        match (self.original, self.changed) {
            (0, 0) => "unknown",
            (0, _) => "patched",
            (_, 0) => "original",
            _ => "mixed",
        }
    }

    fn inspect(&mut self, data: &[u8], limit: usize) {
        self.app |= !self.app && memmem::find(data, b"antigravity").is_some();
        self.server |= !self.server && memmem::find(data, b"language_server").is_some();
        for (marker, changed) in [(b"ineligible", false), (b"inexigible", true)] {
            for offset in memmem::find_iter(data, marker).take_while(|&i| i < limit) {
                if changed {
                    self.changed += 1
                } else {
                    self.original += 1
                }
                let suffix = &data[offset + marker.len()..];
                self.reason |= suffix.starts_with(b"_reason");
                self.tiers |= suffix.starts_with(b"_tiers");
                self.info |= suffix.starts_with(b",proto3,oneof");
            }
        }
    }
}

fn scan(mut stream: impl Read) -> io::Result<Report> {
    // Defer the last 32 start positions until the longest suffix is available.
    const CARRY: usize = 32;
    let mut buffer = vec![0; 512 * 1024 + CARRY];
    let mut pending = 0;
    let mut result = Report::default();
    loop {
        let n = stream.read(&mut buffer[pending..])?;
        let size = pending + n;
        if n == 0 {
            result.inspect(&buffer[..size], size);
            return Ok(result);
        }
        let limit = size.saturating_sub(CARRY);
        result.inspect(&buffer[..size], limit);
        buffer.copy_within(limit..size, 0);
        pending = size - limit;
    }
}

fn inspect_file(path: &Path) -> io::Result<Report> {
    // Share reads only while scanning, so the updater cannot replace the file mid-read.
    let mut file = File::options().read(true).share_mode(1).open(path)?;
    let len = file.metadata()?.len();
    let mut header = [0u8; 4096];
    file.read_exact(&mut header)?;
    let pe = u32::from_le_bytes(header[60..64].try_into().unwrap()) as usize;
    if &header[..2] != b"MZ"
        || pe + 176 > header.len()
        || &header[pe..pe + 6] != b"PE\0\0\x64\x86"
        || &header[pe + 24..pe + 26] != b"\x0b\x02"
    {
        return Ok(Report::default());
    }
    let field = |offset: usize| {
        u32::from_le_bytes(header[pe + offset..pe + offset + 4].try_into().unwrap()) as u64
    };
    let sections = u16::from_le_bytes(header[pe + 6..pe + 8].try_into().unwrap()) as usize;
    let table = 24 + u16::from_le_bytes(header[pe + 20..pe + 22].try_into().unwrap()) as usize;
    if sections == 0 || pe + table + sections * 40 > header.len() || field(168) + field(172) > len {
        return Ok(Report::default());
    }
    for i in 0..sections {
        let section = table + i * 40;
        if field(section + 16) + field(section + 20) > len {
            return Ok(Report::default());
        }
    }
    scan(file)
}

fn show_window() -> io::Result<()> {
    let temp = tempfile::Builder::new().prefix("RusskiCheck-").tempdir()?;
    let script = temp.path().join("check.ps1");
    fs::write(
        &script,
        include_bytes!(concat!(env!("OUT_DIR"), "/check.ps1")),
    )?;
    fs::write(
        temp.path().join("installer.ico"),
        include_bytes!("../../../assets/installer.ico"),
    )?;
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
                "RemoteSigned",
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
        let output = match inspect_file(Path::new(&path)) {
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
        let text: Vec<u16> = err.to_string().encode_utf16().chain([0]).collect();
        // Both strings remain valid until MessageBoxW returns.
        unsafe {
            MessageBoxW(
                std::ptr::null_mut(),
                text.as_ptr(),
                windows_sys::w!("Russki Check"),
                MB_ICONERROR,
            );
        }
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn detect_states() {
        for (marker, state) in [("ineligible", "original"), ("inexigible", "patched")] {
            let text = format!(
                "antigravity language_server {marker}_reason {marker}_tiers {marker},proto3,oneof"
            );
            let r = scan(text.as_bytes()).unwrap();
            assert_eq!(r.status(), state);
            assert_eq!(r.original + r.changed, 3);
            assert_eq!(
                scan(format!("{text} ineligible inexigible").as_bytes())
                    .unwrap()
                    .status(),
                "mixed"
            );
        }
        assert_eq!(
            scan(&b"antigravity language_server inexigible"[..])
                .unwrap()
                .status(),
            "unknown"
        );
    }
    #[test]
    fn count_once_across_boundaries() {
        for end in 0..64 {
            let mut input = vec![0; 512 * 1024 + end];
            input.extend_from_slice(b"inexigible,proto3,oneof");
            let r = scan(&input[..]).unwrap();
            assert!(r.info);
            assert_eq!(r.changed, 1);
        }
    }
}
