#![windows_subsystem = "windows"]
use sha2::{Digest, Sha256};
use std::env;
use std::fs::{self, File};
use std::io::{self, Read};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use windows_sys::Win32::UI::WindowsAndMessaging::{MB_ICONERROR, MessageBoxW};

fn state_dir() -> io::Result<PathBuf> {
    env::var_os("LOCALAPPDATA")
        .map(|dir| PathBuf::from(dir).join(r"Russki Antigravity\Auto"))
        .ok_or_else(|| io::Error::other("Не удалось определить каталог пользователя."))
}

fn registration() -> io::Result<(PathBuf, String)> {
    let text = fs::read_to_string(state_dir()?.join("launch.txt"))?;
    let mut fields = text.lines();
    let dir = PathBuf::from(fields.next().unwrap_or_default());
    let hash = fields.next().unwrap_or_default();
    if !dir.is_absolute()
        || hash.len() != 64
        || !hash.bytes().all(|b| b.is_ascii_hexdigit())
        || fields.next().is_some()
    {
        return Err(io::Error::other("Повторите установку автопатча."));
    }
    Ok((dir, hash.to_owned()))
}

fn fingerprint(path: &Path) -> io::Result<String> {
    let mut file = File::open(path)?;
    let mut hash = Sha256::new();
    let mut buf = vec![0u8; 256 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hash.update(&buf[..n]);
    }
    Ok(format!("{:x}", hash.finalize()))
}

// Only installation, a changed file or an explicit UI request needs WPF/PowerShell.
fn run_installer(action: &str, app: &Path) -> io::Result<bool> {
    let temp = tempfile::Builder::new().prefix("RusskiAuto-").tempdir()?;
    let script = temp.path().join("auto.ps1");
    fs::write(
        &script,
        include_bytes!(concat!(env!("OUT_DIR"), "/auto.ps1")),
    )?;
    fs::write(
        temp.path().join("installer.ico"),
        include_bytes!("../../assets/installer.ico"),
    )?;
    fs::write(
        temp.path().join("catalog.json"),
        include_bytes!("../catalog.json"),
    )?;
    let system = env::var_os("SystemRoot").ok_or_else(|| io::Error::other("SystemRoot"))?;
    let ps = PathBuf::from(system).join(r"System32\WindowsPowerShell\v1.0\powershell.exe");
    let mut command = Command::new(ps);
    command
        .creation_flags(0x08000000)
        .env("RUSSKI_SOURCE", env::current_exe()?)
        .args([
            "-NoLogo",
            "-NoProfile",
            "-NonInteractive",
            "-STA",
            "-ExecutionPolicy",
            "RemoteSigned",
            "-File",
        ])
        .arg(&script)
        .args(["-Action", action]);
    if !app.as_os_str().is_empty() {
        command.arg("-AppPath").arg(app);
    }
    let output = command.output()?;
    match output.status.code() {
        Some(0) => Ok(true),
        Some(12) => Ok(false),
        _ => Err(io::Error::other(format!(
            "Ошибка запуска установщика. {}",
            String::from_utf8_lossy(&output.stderr)
                .chars()
                .take(400)
                .collect::<String>()
        ))),
    }
}

fn launch() -> io::Result<()> {
    let (dir, expected) = match registration() {
        Ok(value) => value,
        Err(_) => return run_installer("gui", Path::new("")).map(|_| ()),
    };
    let server = dir.join(r"resources\bin\language_server.exe");
    let exe = dir.join("Antigravity.exe");
    if !exe.is_file()
        || !dir.join("resources/app.asar").is_file()
        || fingerprint(&server).ok().as_ref() != Some(&expected)
    {
        if !run_installer("sync", &dir)? {
            return Ok(());
        }
        let (updated, verified) = registration()?;
        if updated != dir || fingerprint(&server)? != verified {
            return Err(io::Error::other(
                "Файлы изменились во время проверки. Повторите запуск.",
            ));
        }
    }
    Command::new(exe)
        .current_dir(dir)
        .args(env::args_os().skip(2))
        .spawn()?;
    Ok(())
}

fn main() {
    let result = if env::args_os().nth(1).as_deref() == Some(std::ffi::OsStr::new("--launch")) {
        launch()
    } else {
        run_installer("gui", Path::new("")).map(|_| ())
    };
    if let Err(error) = result {
        let msg: Vec<u16> = error.to_string().encode_utf16().chain([0]).collect();
        // Both strings are NUL-terminated and live throughout the modal call.
        unsafe {
            MessageBoxW(
                std::ptr::null_mut(),
                msg.as_ptr(),
                windows_sys::w!("Russki Antigravity"),
                MB_ICONERROR,
            );
        }
        std::process::exit(1);
    }
}
