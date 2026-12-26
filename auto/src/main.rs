#![windows_subsystem = "windows"]

use russki_auto::{ifeo, patch, win};
use std::env;
use std::ffi::OsStr;
use std::fs;
use std::io::{self, Write};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;

const AUTO_PS1_XH: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/auto.ps1.xh"));
const AUTO_PS1_LEN_STR: &str = include_str!(concat!(env!("OUT_DIR"), "/auto.ps1.len"));
const CONFLICTS_XH: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/conflicts.ps1.xh"));
const CONFLICTS_LEN: &str = include_str!(concat!(env!("OUT_DIR"), "/conflicts.ps1.len"));
const LOCK_TIMEOUT_MS: u32 = 15_000;

fn lock_name_for(app_dir: &Path) -> String {
    let clean = win::strip_unc_prefix(
        &fs::canonicalize(app_dir).unwrap_or_else(|_| app_dir.to_path_buf()),
    )
    .to_lowercase();
    let tag = win::sha256_hex(clean.as_bytes())
        .map(|h| h[..12].to_owned())
        .unwrap_or_else(|| "default".to_owned());
    format!(r"Local\RusskiAg_{tag}")
}

fn run_ui(action: &str, app: &Path, error_message: Option<&str>) -> io::Result<()> {
    let expected_len: usize = AUTO_PS1_LEN_STR
        .trim()
        .parse()
        .map_err(|_| io::Error::other("Повреждён размер встроенного интерфейса."))?;
    let script_bytes = win::xpress_huff_decompress(AUTO_PS1_XH, expected_len)?;

    let temp = win::TempDirGuard::new("RusskiAuto-")?;
    let script = temp.path().join("auto.ps1");
    fs::write(&script, script_bytes)?;
    let len = CONFLICTS_LEN.trim().parse()
        .map_err(|_| io::Error::other("Повреждён размер модуля поиска старых патчей."))?;
    let conflicts = win::xpress_huff_decompress(CONFLICTS_XH, len)?;
    fs::write(temp.path().join("Conflicts.ps1"), conflicts)?;
    let _ = win::extract_self_icon_to(&temp.path().join("installer.ico"));

    let system = env::var_os("SystemRoot").ok_or_else(|| io::Error::other("SystemRoot"))?;
    let ps = PathBuf::from(system).join(r"System32\WindowsPowerShell\v1.0\powershell.exe");
    let mut command = Command::new(ps);
    command
        .creation_flags(0x08000000)
        .env("RUSSKI_SOURCE", env::current_exe()?)
        .env("RUSSKI_ERROR", error_message.unwrap_or(""))
        .args([
            "-NoLogo",
            "-NoProfile",
            "-NonInteractive",
            "-STA",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
        ])
        .arg(&script)
        .args(["-Action", action]);
    if !app.as_os_str().is_empty() {
        command.arg("-AppPath").arg(app);
    }
    let output = command.output()?;
    if !output.status.success() {
        return Err(io::Error::other(format!(
            "Ошибка интерфейса: {}",
            String::from_utf8_lossy(&output.stderr)
                .chars()
                .take(400)
                .collect::<String>()
        )));
    }
    Ok(())
}

fn resolve_app_dir_from_tail(tail: &[u16]) -> Option<PathBuf> {
    if let Some(cfg) = ifeo::read_configured_app_dir() {
        if cfg.join("Antigravity.exe").is_file() {
            return Some(cfg);
        }
    }
    let args = win::split_windows_args(tail);
    let first = args.first()?;
    let p = Path::new(first);
    if p.is_absolute() && p.is_file() {
        return p.parent().map(Path::to_path_buf);
    }
    None
}

fn handle_ifeo() -> io::Result<()> {
    let raw = win::raw_command_line_wide();
    let tail = win::extract_forwarded_cmdline(&raw, "--ifeo").ok_or_else(|| {
        io::Error::other("Не удалось разобрать параметры запуска Antigravity (--ifeo).")
    })?;
    let app_dir = resolve_app_dir_from_tail(&tail).ok_or_else(|| {
        io::Error::other(
            "Не найдена папка Antigravity. Запустите RusskiAuto.exe и укажите её вручную.",
        )
    })?;
    let target_exe = app_dir.join("Antigravity.exe");

    // Fast path (<0.1ms): forward Electron child processes untouched.
    if win::is_electron_child(&tail) {
        return win::spawn_bypassing_ifeo(&target_exe, &tail);
    }

    let result = {
        let _guard = win::acquire_mutex_timeout(&lock_name_for(&app_dir), LOCK_TIMEOUT_MS)?;
        patch::ensure_patched(&app_dir)
    };

    match result {
        Ok(_) => win::spawn_bypassing_ifeo(&target_exe, &tail),
        Err(reason) => run_ui("error", &app_dir, Some(&reason)),
    }
}

fn cli_status(dir: &Path) -> Result<String, String> {
    patch::validate_app_dir(dir)?;
    let version = patch::app_version(dir);
    let hook = if ifeo::is_hook_active_for(dir) { "1" } else { "0" };
    let server = dir.join(r"resources\bin\language_server.exe");
    match patch::inspect_file_retry(&server) {
        Ok(report) => {
            let status = report.status();
            let detail = match status {
                "mixed" => format!(
                    "Частичный патч: исходных — {}, изменённых — {}.",
                    report.original, report.changed
                ),
                "unknown" => report.describe_unknown(),
                _ => String::new(),
            };
            Ok(format!(
                "{version}\n{hook}\n{status}\n{}\n{}\n{detail}",
                report.original, report.changed
            ))
        }
        Err(err) => {
            let detail = patch::friendly_io_error("Ошибка чтения language_server.exe", &err);
            Ok(format!("{version}\n{hook}\nerror\n0\n0\n{detail}"))
        }
    }
}

fn cli_install(dir: &Path) -> Result<String, String> {
    let _guard = win::acquire_mutex_timeout(&lock_name_for(dir), LOCK_TIMEOUT_MS)
        .map_err(|e| e.to_string())?;
    let outcome = patch::ensure_patched(dir)?;
    let current_exe = env::current_exe().map_err(|e| e.to_string())?;
    if let Err(err) = ifeo::install_hook(dir, &current_exe) {
        // Roll back only if this call just applied the patch (atomic install on UAC cancel).
        if !outcome.already_patched {
            let _ = patch::restore_original(dir);
        }
        return Err(err);
    }
    let folder_name = patch::patcher_dir(dir)
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "Antigravity Russki".to_owned());
    if outcome.already_patched {
        Ok(format!(
            "Патч подтверждён ({}), автоперехват включён. Файлы лежат рядом в папке «{folder_name}».",
            outcome.replacements
        ))
    } else {
        Ok(format!(
            "Патч установлен ({}), автоперехват включён. Файлы лежат рядом в папке «{folder_name}».",
            outcome.replacements
        ))
    }
}

fn cli_restore(dir: &Path) -> Result<String, String> {
    let _guard = win::acquire_mutex_timeout(&lock_name_for(dir), LOCK_TIMEOUT_MS)
        .map_err(|e| e.to_string())?;
    // Restore BEFORE deleting `<parent>\<name> Russki\backups`.
    let restore_outcome = patch::restore_original(dir)?;
    let remove_backups = matches!(
        restore_outcome,
        patch::RestoreOutcome::Restored { .. } | patch::RestoreOutcome::AlreadyOriginal { .. }
    );
    ifeo::remove_hook(dir, remove_backups)?;
    let folder_name = patch::patcher_dir(dir)
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "Antigravity Russki".to_owned());
    match restore_outcome {
        patch::RestoreOutcome::Restored { .. } => Ok(format!(
            "Перехват отключён, папка «{folder_name}» удалена. Исходный language_server.exe восстановлен (официальная локализация сохранена)."
        )),
        patch::RestoreOutcome::AlreadyOriginal { .. } => Ok(format!(
            "Перехват отключён, папка «{folder_name}» удалена. Исходный language_server.exe уже установлен."
        )),
        patch::RestoreOutcome::SkippedNoBackup { version } => Ok(format!(
            "Перехват отключён. Резервная копия для Antigravity {version} не найдена — файлы приложения не изменены."
        )),
        patch::RestoreOutcome::SkippedUnknown { reason, .. } => Ok(format!(
            "Перехват отключён без изменения файлов Antigravity ({reason})."
        )),
    }
}

fn write_cli_result(res: Result<String, String>) -> ! {
    match res {
        Ok(msg) => {
            let _ = io::stdout().write_all(msg.as_bytes());
            let _ = io::stdout().flush();
            std::process::exit(0);
        }
        Err(err) => {
            let _ = io::stdout().write_all(err.as_bytes());
            let _ = io::stdout().flush();
            std::process::exit(1);
        }
    }
}

fn main() {
    let mut args = env::args_os().skip(1);
    let first = args.next();
    match first.as_deref() {
        Some(a) if a == OsStr::new("--conflicts") => {
            if let Err(err) = run_ui("conflicts", Path::new(""), None) {
                win::show_error_box("Старые патчи", &err.to_string());
                std::process::exit(1);
            }
        }
        Some(a) if a == OsStr::new("--ifeo") => {
            if let Err(err) = handle_ifeo() {
                win::show_error_box("Russki Antigravity", &err.to_string());
                std::process::exit(1);
            }
        }
        Some(a) if a == OsStr::new("--cli-config-dir") => {
            if let Some(dir) = ifeo::read_configured_app_dir() {
                write_cli_result(Ok(win::strip_unc_prefix(&dir)));
            }
            std::process::exit(1);
        }
        Some(a) if a == OsStr::new("--cli-status") => {
            let Some(dir) = args.next() else {
                std::process::exit(2);
            };
            write_cli_result(cli_status(Path::new(&dir)));
        }
        Some(a) if a == OsStr::new("--cli-install") => {
            let Some(dir) = args.next() else {
                std::process::exit(2);
            };
            write_cli_result(cli_install(Path::new(&dir)));
        }
        Some(a) if a == OsStr::new("--cli-restore") => {
            let Some(dir) = args.next() else {
                std::process::exit(2);
            };
            write_cli_result(cli_restore(Path::new(&dir)));
        }
        Some(a) if a == OsStr::new("--register-ifeo") => {
            let (Some(dir), Some(src)) = (args.next(), args.next()) else {
                std::process::exit(2);
            };
            if let Err(err) = ifeo::register_ifeo_elevated(Path::new(&dir), Path::new(&src)) {
                let _ = writeln!(io::stderr(), "{err}");
                std::process::exit(1);
            }
        }
        Some(a) if a == OsStr::new("--unregister-ifeo") => {
            let dir_opt = args.next();
            let remove_backups = args
                .next()
                .map(|s| s == OsStr::new("clean"))
                .unwrap_or(false);
            if let Err(err) = ifeo::unregister_ifeo_elevated(
                dir_opt.as_deref().map(Path::new),
                remove_backups,
            ) {
                let _ = writeln!(io::stderr(), "{err}");
                std::process::exit(1);
            }
        }
        Some(a) if a == OsStr::new("--cli-dump-icon") => {
            let Some(dst) = args.next() else {
                std::process::exit(2);
            };
            if win::extract_self_icon_to(Path::new(&dst)).is_err() {
                std::process::exit(1);
            }
        }
        _ => {
            if let Err(err) = run_ui("gui", Path::new(""), None) {
                win::show_error_box("Russki Antigravity", &err.to_string());
                std::process::exit(1);
            }
        }
    }
}
