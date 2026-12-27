#![windows_subsystem = "windows"]

use russki_auto::{ifeo, launch, patch, win};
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
const LAUNCH_LOCK_TIMEOUT_MS: u32 = 2_000;
const EXIT_RUNNING_CONFIRM: i32 = 3;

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
    let len = CONFLICTS_LEN
        .trim()
        .parse()
        .map_err(|_| io::Error::other("Повреждён размер модуля поиска старых патчей."))?;
    let conflicts = win::xpress_huff_decompress(CONFLICTS_XH, len)?;
    fs::write(temp.path().join("Conflicts.ps1"), conflicts)?;
    let _ = win::extract_self_icon_to(&temp.path().join("installer.ico"));

    let system = env::var_os("SystemRoot").ok_or_else(|| io::Error::other("SystemRoot"))?;
    let ps = PathBuf::from(system).join(r"System32\WindowsPowerShell\v1.0\powershell.exe");
    let mut command = Command::new(ps);
    command
        .creation_flags(0x0800_0000)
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

/// Safe wrapper launcher (`--launch [args]`). Zero IFEO, zero debugger, direct CreateProcessW.
fn handle_launch() -> io::Result<()> {
    let raw = win::raw_command_line_wide();
    let tail = win::extract_forwarded_cmdline(&raw, "--launch").unwrap_or_else(|| vec![0]);
    let Some(app_dir) = launch::read_configured_app_dir() else {
        return run_ui(
            "error",
            Path::new(""),
            Some("Не найдена папка Antigravity. Запустите RusskiAuto.exe и проверьте установку."),
        );
    };

    // Block launch only when legacy IFEO is actively armed (UseFilter != 0 + Debugger set).
    if ifeo::is_active_legacy_ifeo(Some(&app_dir)) {
        return run_ui(
            "ifeo-broken",
            &app_dir,
            Some("Обнаружен активный старый перехват IFEO, который мешает запуску Antigravity (exitCode=57). Нажмите «Исправить запуск», чтобы безопасно удалить его с сохранением резервной копии и патча."),
        );
    }

    let target_exe = app_dir.join("Antigravity.exe");
    if !target_exe.is_file() {
        return run_ui(
            "error",
            &app_dir,
            Some("Не найден файл Antigravity.exe в настроенной папке."),
        );
    }

    // Never interfere with Electron helper flags if ever passed.
    if win::is_electron_child(&tail) {
        return win::spawn_direct(&target_exe, &tail, Some(&app_dir));
    }

    // Check and patch only when NOT already running (never kill an active session on launch!).
    let outcome = match win::acquire_mutex_timeout(&lock_name_for(&app_dir), LAUNCH_LOCK_TIMEOUT_MS) {
        Ok(_guard) => patch::ensure_patched_with_mode(&app_dir, false),
        Err(_) => {
            // Another launcher/patcher is busy — launch Antigravity natively without blocking.
            return win::spawn_direct(&target_exe, &tail, Some(&app_dir));
        }
    };

    match outcome {
        Ok(res) => {
            let _ = res.deferred_running;
            win::spawn_direct(&target_exe, &tail, Some(&app_dir))
        }
        Err(reason) => {
            // Show error UI with details; user can still open Antigravity directly from its EXE.
            run_ui("error", &app_dir, Some(&reason))
        }
    }
}

/// Legacy safety handler if an old HKLM IFEO key from v3.0.0 was left behind on the system.
/// Never loops, never spawns via DEBUG_ONLY_THIS_PROCESS, never re-enables IFEO.
fn handle_legacy_ifeo() -> io::Result<()> {
    let raw = win::raw_command_line_wide();
    let tail = win::extract_forwarded_cmdline(&raw, "--ifeo").unwrap_or_else(|| vec![0]);
    let app_dir = launch::read_configured_app_dir().or_else(|| {
        let args = win::split_windows_args(&tail);
        let first = args.first()?;
        let p = Path::new(first);
        if p.is_absolute() && p.is_file() {
            p.parent().map(Path::to_path_buf)
        } else {
            None
        }
    });
    let dir_ref = app_dir.as_deref().unwrap_or(Path::new(""));
    run_ui(
        "ifeo-broken",
        dir_ref,
        Some("В системе остался старый перехват IFEO из версии v3.0.0, вызывающий сбой запуска Antigravity (exitCode=57). Нажмите «Исправить запуск» — перехват будет безопасно удалён, а патч, русский язык и чаты сохранятся."),
    )
}

fn cli_status(dir: &Path) -> Result<String, String> {
    patch::validate_app_dir(dir)?;
    let version = patch::app_version(dir);
    let ls = launch::inspect_launch_status(dir);
    let wrapper_active = if ls.any_wrapped { "1" } else { "0" };
    let ifeo_detected = if ifeo::is_legacy_ifeo_present(Some(dir)) { "1" } else { "0" };
    let running_count = win::find_pids_in_dir(dir).len();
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
                _ => {
                    let mut parts = Vec::new();
                    if ls.russki_shortcut_present {
                        parts.push("ярлык Russki Antigravity".to_owned());
                    }
                    if ls.desktop_wrapped_count > 1 {
                        parts.push(format!("рабочий стол ({})", ls.desktop_wrapped_count));
                    } else if ls.desktop_wrapped_count == 1 {
                        parts.push("рабочий стол".to_owned());
                    }
                    if ls.programs_wrapped_count > 1 {
                        parts.push(format!("меню «Пуск» ({})", ls.programs_wrapped_count));
                    } else if ls.programs_wrapped_count == 1 {
                        parts.push("меню «Пуск»".to_owned());
                    }
                    if ls.taskbar_wrapped {
                        parts.push("панель задач".to_owned());
                    }
                    if ls.protocol_wrapped {
                        parts.push("antigravity://".to_owned());
                    }
                    if let Some(ref scan_err) = ls.scan_error {
                        let short: String = scan_err.chars().take(140).collect();
                        if parts.is_empty() {
                            format!("Ошибка проверки ярлыков: {short}")
                        } else {
                            format!("Точки входа: {}. (Предупреждение: {short})", parts.join(", "))
                        }
                    } else if parts.is_empty() {
                        String::new()
                    } else {
                        format!("Точки входа: {}.", parts.join(", "))
                    }
                }
            };
            Ok(format!(
                "{version}\n{wrapper_active}\n{status}\n{}\n{}\n{ifeo_detected}\n{running_count}\n{detail}",
                report.original, report.changed
            ))
        }
        Err(err) => {
            let detail = patch::friendly_io_error("Ошибка чтения language_server.exe", &err);
            Ok(format!("{version}\n{wrapper_active}\nerror\n0\n0\n{ifeo_detected}\n{running_count}\n{detail}"))
        }
    }
}

fn cli_install(dir: &Path, force_close: bool) -> Result<String, (i32, String)> {
    let _guard = win::acquire_mutex_timeout(&lock_name_for(dir), LOCK_TIMEOUT_MS)
        .map_err(|e| (1, e.to_string()))?;

    // Pre-check binary BEFORE modifying HKLM IFEO so unsupported builds never trigger UAC unnecessarily.
    let (_exe, server) = patch::validate_app_dir(dir).map_err(|e| (1, e))?;
    let pre = patch::inspect_file_retry(&server)
        .map_err(|e| (1, patch::friendly_io_error("Не удалось прочитать language_server.exe", &e)))?;
    match pre.status() {
        "mixed" => {
            return Err((
                1,
                format!(
                    "Обнаружен частичный патч language_server.exe (исходных — {}, изменённых — {}). Восстановите оригинальный файл или переустановите Antigravity.",
                    pre.original, pre.changed
                ),
            ));
        }
        "original" | "patched" => {}
        _ => return Err((1, pre.describe_unknown())),
    }
    let running_count = win::find_pids_in_dir(dir).len();
    if pre.status() == "original" && running_count > 0 && !force_close {
        return Err((
            EXIT_RUNNING_CONFIRM,
            format!(
                "Antigravity сейчас запущен (процессов: {running_count}). Закрыть приложение и продолжить установку? Несохранённые данные в открытых окнах могут потеряться."
            ),
        ));
    }

    // Remove legacy IFEO FIRST (before patching/killing) so UAC cancellation leaves binaries untouched.
    let had_ifeo = ifeo::is_legacy_ifeo_present(Some(dir));
    if had_ifeo {
        ifeo::remove_legacy_ifeo(dir, false).map_err(|e| (1, e))?;
    }

    // Never silently kill a newly started session on TOCTOU race between pre-check and patch.
    let outcome = patch::ensure_patched_with_mode(dir, force_close).map_err(|e| (1, e))?;
    if outcome.deferred_running {
        return Err((
            EXIT_RUNNING_CONFIRM,
            "Antigravity был запущен во время проверки. Закрыть приложение и продолжить установку?".to_owned(),
        ));
    }

    let current_exe = env::current_exe().map_err(|e| (1, e.to_string()))?;
    let wrap_report = match launch::install_wrappers(dir, &current_exe) {
        Ok(r) => r,
        Err(err) => {
            if !outcome.already_patched {
                let _ = patch::restore_original(dir);
            }
            return Err((1, err));
        }
    };
    let folder_name = patch::patcher_dir(dir)
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "Antigravity Russki".to_owned());
    let mut extras = Vec::new();
    if wrap_report.russki_shortcut_path.is_some() {
        extras.push(if wrap_report.russki_shortcut_created {
            "создан ярлык «Russki Antigravity» на рабочем столе".to_owned()
        } else {
            "обновлён ярлык «Russki Antigravity»".to_owned()
        });
    }
    if wrap_report.wrapped_shortcuts > 0 {
        extras.push(format!("обновлено ярлыков: {}", wrap_report.wrapped_shortcuts));
    }
    if wrap_report.protocol_wrapped {
        extras.push("antigravity://".to_owned());
    }
    let admin_note = if wrap_report.skipped_admin_shortcuts > 0 {
        format!(
            " Общих ярлыков пропущено (нужны права администратора): {}.",
            wrap_report.skipped_admin_shortcuts
        )
    } else {
        String::new()
    };
    let warn_note = if wrap_report.warnings.is_empty() {
        String::new()
    } else {
        format!(" Примечания: {}.", wrap_report.warnings.join("; "))
    };
    let ifeo_note = if had_ifeo {
        " Старый перехват IFEO безопасно удалён (копия сохранена)."
    } else {
        ""
    };
    let verb = if outcome.already_patched {
        "подтверждён"
    } else {
        "установлен"
    };
    Ok(format!(
        "Патч {verb} ({}), безопасный автозапуск настроен ({}).{ifeo_note}{admin_note}{warn_note} Файлы в папке «{folder_name}» (без IFEO).",
        outcome.replacements,
        extras.join(", ")
    ))
}

/// One-click launch repair: removes legacy IFEO (with .reg backup) and restores native shortcuts / protocol.
/// Keeps language_server.exe (patched), app.asar (Russian), backups, chats, and settings untouched!
fn cli_repair_launch(dir: &Path) -> Result<String, String> {
    let _guard = win::acquire_mutex_timeout(&lock_name_for(dir), LOCK_TIMEOUT_MS)
        .map_err(|e| e.to_string())?;
    patch::validate_app_dir(dir)?;
    let had_ifeo = ifeo::is_legacy_ifeo_present(Some(dir));
    ifeo::remove_legacy_ifeo(dir, false)?;
    let wrap_res = launch::restore_wrappers(dir, true)?;
    if !wrap_res.warnings.is_empty() {
        return Err(format!(
            "Запуск частично восстановлен, но возникли ошибки:\n{}",
            wrap_res.warnings.join("\n")
        ));
    }
    let mut done = Vec::new();
    if had_ifeo {
        done.push("удалён старый перехват IFEO (копия .reg сохранена)");
    }
    if wrap_res.restored_shortcuts > 0 {
        done.push("восстановлены исходные ярлыки");
    }
    if wrap_res.removed_russki_shortcut {
        done.push("удалён ярлык «Russki Antigravity»");
    }
    if wrap_res.protocol_restored {
        done.push("восстановлен протокол antigravity://");
    }
    if done.is_empty() {
        Ok("Запуск уже штатный: старый перехват IFEO отсутствует, ярлыки указывают напрямую на Antigravity.exe. Файлы патча, русский язык и резервные копии сохранены.".to_owned())
    } else {
        Ok(format!(
            "Готово: {}. Патч, официальный русский язык, чаты и резервные копии сохранены.",
            done.join(", ")
        ))
    }
}

fn cli_restore(dir: &Path, force_close: bool) -> Result<String, (i32, String)> {
    let _guard = win::acquire_mutex_timeout(&lock_name_for(dir), LOCK_TIMEOUT_MS)
        .map_err(|e| (1, e.to_string()))?;
    patch::validate_app_dir(dir).map_err(|e| (1, e))?;

    let needs_binary_restore = patch::restore_would_modify_binary(dir).map_err(|e| (1, e))?;
    let running_count = win::find_pids_in_dir(dir).len();
    if needs_binary_restore && running_count > 0 && !force_close {
        return Err((
            EXIT_RUNNING_CONFIRM,
            format!(
                "Antigravity сейчас запущен (процессов: {running_count}). Закрыть приложение и восстановить исходный language_server.exe?"
            ),
        ));
    }

    // Remove legacy IFEO FIRST (keeping backups) so UAC cancellation leaves files unchanged.
    let had_ifeo = ifeo::is_legacy_ifeo_present(Some(dir));
    if had_ifeo {
        ifeo::remove_legacy_ifeo(dir, false).map_err(|e| (1, e))?;
    }

    let restore_outcome = patch::restore_original(dir).map_err(|e| (1, e))?;
    let clean_backups = matches!(
        restore_outcome,
        patch::RestoreOutcome::Restored { .. } | patch::RestoreOutcome::AlreadyOriginal { .. }
    );
    let wrap_res = launch::restore_wrappers(dir, clean_backups).map_err(|e| (1, e))?;
    let mut cleanup = ifeo::CleanupResult::default();
    if clean_backups && wrap_res.warnings.is_empty() {
        cleanup = ifeo::remove_legacy_ifeo(dir, true).map_err(|e| (1, e))?;
    }

    let folder_name = patch::patcher_dir(dir)
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "Antigravity Russki".to_owned());
    let folder_note = if !clean_backups {
        format!("Резервные копии в «{folder_name}» сохранены.")
    } else if !wrap_res.warnings.is_empty() {
        format!("Очистка папки «{folder_name}» пропущена из-за предупреждений при восстановлении ярлыков.")
    } else if cleanup.deferred_reboot && cleanup.failed_locked {
        format!("Часть файлов в «{folder_name}» отложена до перезагрузки, часть занята (удалите вручную).")
    } else if cleanup.deferred_reboot {
        format!("Удаление папки «{folder_name}» завершится после перезагрузки.")
    } else if cleanup.failed_locked {
        format!("Часть файлов в «{folder_name}» занята — закройте приложение и удалите папку вручную.")
    } else if cleanup.dir_deleted {
        format!("Папка «{folder_name}» удалена.")
    } else {
        "Очистка выполнена.".to_owned()
    };
    let warn_note = if wrap_res.warnings.is_empty() {
        String::new()
    } else {
        format!(" Предупреждения: {}.", wrap_res.warnings.join("; "))
    };
    let msg = match restore_outcome {
        patch::RestoreOutcome::Restored { .. } => format!(
            "Штатный запуск восстановлен, исходный language_server.exe возвращён (официальный русский язык сохранён). {folder_note}{warn_note}"
        ),
        patch::RestoreOutcome::AlreadyOriginal { .. } => format!(
            "Штатный запуск восстановлен. Исходный language_server.exe уже установлен. {folder_note}{warn_note}"
        ),
        patch::RestoreOutcome::SkippedNoBackup { version } => format!(
            "Штатный запуск восстановлен. Резервная копия для Antigravity {version} не найдена — файлы приложения не изменены. {folder_note}{warn_note}"
        ),
        patch::RestoreOutcome::SkippedUnknown { reason, .. } => format!(
            "Штатный запуск восстановлен без изменения файлов Antigravity ({reason}). {folder_note}{warn_note}"
        ),
    };
    Ok(msg)
}

fn write_cli_result(res: Result<String, (i32, String)>) -> ! {
    match res {
        Ok(msg) => {
            let _ = io::stdout().write_all(msg.as_bytes());
            let _ = io::stdout().flush();
            std::process::exit(0);
        }
        Err((code, err)) => {
            let _ = io::stdout().write_all(err.as_bytes());
            let _ = io::stdout().flush();
            std::process::exit(code);
        }
    }
}

fn main() {
    let mut args = env::args_os().skip(1);
    let first = args.next();
    match first.as_deref() {
        Some(a) if a == OsStr::new("--conflicts") => {
            let app_opt = args.next().unwrap_or_default();
            if let Err(err) = run_ui("conflicts", Path::new(&app_opt), None) {
                win::show_error_box("Старые патчи", &err.to_string());
                std::process::exit(1);
            }
        }
        Some(a) if a == OsStr::new("--launch") => {
            if let Err(err) = handle_launch() {
                win::show_error_box("Russki Antigravity", &err.to_string());
                std::process::exit(1);
            }
        }
        Some(a) if a == OsStr::new("--ifeo") => {
            if let Err(err) = handle_legacy_ifeo() {
                win::show_error_box("Russki Antigravity", &err.to_string());
                std::process::exit(1);
            }
        }
        Some(a) if a == OsStr::new("--cli-config-dir") => {
            if let Some(dir) = launch::read_configured_app_dir() {
                write_cli_result(Ok(win::strip_unc_prefix(&dir)));
            }
            std::process::exit(1);
        }
        Some(a) if a == OsStr::new("--cli-status") => {
            let Some(dir) = args.next() else {
                std::process::exit(2);
            };
            write_cli_result(cli_status(Path::new(&dir)).map_err(|e| (1, e)));
        }
        Some(a) if a == OsStr::new("--cli-install") => {
            let Some(dir) = args.next() else {
                std::process::exit(2);
            };
            let force_close = args
                .next()
                .map(|s| s == OsStr::new("--force-close"))
                .unwrap_or(false);
            write_cli_result(cli_install(Path::new(&dir), force_close));
        }
        Some(a) if a == OsStr::new("--cli-repair-launch") => {
            let Some(dir) = args.next() else {
                std::process::exit(2);
            };
            write_cli_result(cli_repair_launch(Path::new(&dir)).map_err(|e| (1, e)));
        }
        Some(a) if a == OsStr::new("--cli-restore") => {
            let Some(dir) = args.next() else {
                std::process::exit(2);
            };
            let force_close = args
                .next()
                .map(|s| s == OsStr::new("--force-close"))
                .unwrap_or(false);
            write_cli_result(cli_restore(Path::new(&dir), force_close));
        }
        Some(a) if a == OsStr::new("--unregister-ifeo") => {
            let dir_opt = args.next();
            let remove_backups = args
                .next()
                .map(|s| s == OsStr::new("clean"))
                .unwrap_or(false);
            match ifeo::remove_legacy_ifeo_elevated(
                dir_opt.as_deref().map(Path::new),
                remove_backups,
            ) {
                Ok(cleanup) => std::process::exit(cleanup.to_exit_code()),
                Err(err) => {
                    let _ = writeln!(io::stderr(), "{err}");
                    std::process::exit(1);
                }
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
