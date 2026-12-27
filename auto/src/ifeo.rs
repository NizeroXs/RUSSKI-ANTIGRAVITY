use std::env;
use std::fs;
use std::io;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::ptr::null_mut;

use windows_sys::Win32::Foundation::ERROR_FILE_NOT_FOUND;
use windows_sys::Win32::System::Registry::{
    HKEY, HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, KEY_READ, KEY_WRITE, REG_DWORD, REG_EXPAND_SZ,
    REG_SZ, RegCloseKey, RegDeleteKeyW, RegDeleteValueW, RegOpenKeyExW, RegQueryInfoKeyW,
    RegQueryValueExW,
};

use crate::{patch, win};

const IFEO_BASE: &str = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Antigravity.exe";
const IFEO_BASE_REG: &str = r"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Antigravity.exe";
const IFEO_FILTER_SUBKEY: &str = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Antigravity.exe\RusskiAntigravity";
const LEGACY_REL: &str = r"Russki Antigravity\Auto";
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CleanupResult {
    pub dir_deleted: bool,
    pub deferred_reboot: bool,
    pub failed_locked: bool,
}

pub const CLEANUP_EXIT_BASE: i32 = 0x40; // 64..71 carry exact CleanupResult flags without temp files.

impl CleanupResult {
    pub fn to_exit_code(&self) -> i32 {
        let mut bits = 0i32;
        if self.dir_deleted {
            bits |= 1;
        }
        if self.deferred_reboot {
            bits |= 2;
        }
        if self.failed_locked {
            bits |= 4;
        }
        CLEANUP_EXIT_BASE | bits
    }

    pub fn from_exit_code(code: i32) -> Option<Self> {
        if !(CLEANUP_EXIT_BASE..CLEANUP_EXIT_BASE + 8).contains(&code) {
            return None;
        }
        let bits = code - CLEANUP_EXIT_BASE;
        Some(Self {
            dir_deleted: (bits & 1) != 0,
            deferred_reboot: (bits & 2) != 0,
            failed_locked: (bits & 4) != 0,
        })
    }
}

pub fn legacy_user_dir() -> Option<PathBuf> {
    env::var_os("LOCALAPPDATA").map(|d| PathBuf::from(d).join(LEGACY_REL))
}

pub fn legacy_program_data_dir() -> PathBuf {
    env::var_os("ProgramData")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(r"C:\ProgramData"))
        .join(LEGACY_REL)
}

/// Read FilterFullPath ONLY when legacy IFEO UseFilter is non-zero.
pub fn read_legacy_configured_app_dir() -> Option<PathBuf> {
    let use_filter = reg_read_dword(HKEY_LOCAL_MACHINE, IFEO_BASE, "UseFilter").unwrap_or(0);
    if use_filter == 0 {
        return None;
    }
    let filter_exe = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "FilterFullPath")?;
    let parent = Path::new(filter_exe.trim()).parent()?;
    if parent.is_absolute() && parent.join("Antigravity.exe").is_file() {
        return Some(parent.to_path_buf());
    }
    None
}

fn reg_read_sz(root: HKEY, subkey: &str, value_name: &str) -> Option<String> {
    let sub_w = win::str_to_wide(subkey);
    let val_w = win::str_to_wide(value_name);
    unsafe {
        let mut hkey: HKEY = null_mut();
        if RegOpenKeyExW(root, sub_w.as_ptr(), 0, KEY_READ, &mut hkey) != 0 {
            return None;
        }
        let mut reg_type = 0u32;
        let mut bytes = 0u32;
        let res = RegQueryValueExW(
            hkey,
            val_w.as_ptr(),
            null_mut(),
            &mut reg_type,
            null_mut(),
            &mut bytes,
        );
        if res != 0 || (reg_type != REG_SZ && reg_type != REG_EXPAND_SZ) || bytes < 2 {
            RegCloseKey(hkey);
            return None;
        }
        let mut buf = vec![0u16; (bytes as usize + 1) / 2];
        let res2 = RegQueryValueExW(
            hkey,
            val_w.as_ptr(),
            null_mut(),
            &mut reg_type,
            buf.as_mut_ptr() as *mut u8,
            &mut bytes,
        );
        RegCloseKey(hkey);
        if res2 != 0 {
            return None;
        }
        if let Some(nul) = buf.iter().position(|&c| c == 0) {
            buf.truncate(nul);
        }
        let raw = String::from_utf16_lossy(&buf);
        if reg_type == REG_EXPAND_SZ {
            Some(win::expand_env_vars(&raw))
        } else {
            Some(raw)
        }
    }
}

fn reg_read_dword(root: HKEY, subkey: &str, value_name: &str) -> Option<u32> {
    let sub_w = win::str_to_wide(subkey);
    let val_w = win::str_to_wide(value_name);
    unsafe {
        let mut hkey: HKEY = null_mut();
        if RegOpenKeyExW(root, sub_w.as_ptr(), 0, KEY_READ, &mut hkey) != 0 {
            return None;
        }
        let mut reg_type = 0u32;
        let mut val = 0u32;
        let mut bytes = 4u32;
        let res = RegQueryValueExW(
            hkey,
            val_w.as_ptr(),
            null_mut(),
            &mut reg_type,
            (&mut val as *mut u32) as *mut u8,
            &mut bytes,
        );
        RegCloseKey(hkey);
        if res != 0 || reg_type != REG_DWORD {
            return None;
        }
        Some(val)
    }
}

fn reg_key_counts(root: HKEY, subkey: &str) -> Option<(u32, u32)> {
    let sub_w = win::str_to_wide(subkey);
    unsafe {
        let mut hkey: HKEY = null_mut();
        if RegOpenKeyExW(root, sub_w.as_ptr(), 0, KEY_READ, &mut hkey) != 0 {
            return None;
        }
        let mut subkeys = 0u32;
        let mut values = 0u32;
        let rc = RegQueryInfoKeyW(
            hkey,
            null_mut(),
            null_mut(),
            null_mut(),
            &mut subkeys,
            null_mut(),
            null_mut(),
            &mut values,
            null_mut(),
            null_mut(),
            null_mut(),
            null_mut(),
        );
        RegCloseKey(hkey);
        if rc == 0 {
            Some((subkeys, values))
        } else {
            None
        }
    }
}

fn reg_delete_value(root: HKEY, subkey: &str, value_name: &str) -> io::Result<()> {
    let sub_w = win::str_to_wide(subkey);
    let val_w = win::str_to_wide(value_name);
    unsafe {
        let mut hkey: HKEY = null_mut();
        let rc = RegOpenKeyExW(root, sub_w.as_ptr(), 0, KEY_WRITE, &mut hkey);
        if rc == ERROR_FILE_NOT_FOUND {
            return Ok(());
        }
        if rc != 0 {
            return Err(io::Error::from_raw_os_error(rc as i32));
        }
        let rc2 = RegDeleteValueW(hkey, val_w.as_ptr());
        RegCloseKey(hkey);
        if rc2 != 0 && rc2 != ERROR_FILE_NOT_FOUND {
            return Err(io::Error::from_raw_os_error(rc2 as i32));
        }
    }
    Ok(())
}

fn reg_delete_key(root: HKEY, subkey: &str) -> io::Result<()> {
    let sub_w = win::str_to_wide(subkey);
    unsafe {
        let rc = RegDeleteKeyW(root, sub_w.as_ptr());
        if rc != 0 && rc != ERROR_FILE_NOT_FOUND {
            return Err(io::Error::from_raw_os_error(rc as i32));
        }
    }
    Ok(())
}

/// Detect a leftover legacy `RusskiAntigravity` IFEO subkey targeting this installation (or any if `app_dir` is `None`).
/// This module NEVER writes or re-enables IFEO keys (IFEO breaks Chromium sandbox with exitCode=57).
pub fn is_legacy_ifeo_present(app_dir: Option<&Path>) -> bool {
    let has_subkey = reg_key_counts(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY).is_some();
    let has_debugger = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "Debugger")
        .map(|s| !s.trim().is_empty())
        .unwrap_or(false);
    if !(has_subkey || has_debugger) {
        return false;
    }
    let Some(dir) = app_dir else {
        return true;
    };
    if let Some(filter_path) = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "FilterFullPath") {
        let trimmed = filter_path.trim();
        if !trimmed.is_empty() {
            let target_exe = win::strip_unc_prefix(
                &fs::canonicalize(dir.join("Antigravity.exe"))
                    .unwrap_or_else(|_| dir.join("Antigravity.exe")),
            );
            return win::eq_ordinal_icase(trimmed, &target_exe);
        }
    }
    true
}

/// True ONLY when legacy IFEO is actively armed (`UseFilter != 0` and non-empty `Debugger` is set).
/// Used on `--launch` so an inert `UseFilter = 0` leftover never blocks launching Antigravity.
pub fn is_active_legacy_ifeo(app_dir: Option<&Path>) -> bool {
    let use_filter = reg_read_dword(HKEY_LOCAL_MACHINE, IFEO_BASE, "UseFilter").unwrap_or(0);
    if use_filter == 0 {
        return false;
    }
    let has_debugger = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "Debugger")
        .map(|s| !s.trim().is_empty())
        .unwrap_or(false);
    if !has_debugger {
        return false;
    }
    let Some(dir) = app_dir else {
        return true;
    };
    if let Some(filter_path) = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "FilterFullPath") {
        let trimmed = filter_path.trim();
        if !trimmed.is_empty() {
            let target_exe = win::strip_unc_prefix(
                &fs::canonicalize(dir.join("Antigravity.exe"))
                    .unwrap_or_else(|_| dir.join("Antigravity.exe")),
            );
            return win::eq_ordinal_icase(trimmed, &target_exe);
        }
    }
    true
}

fn export_ifeo_backup(app_dir: Option<&Path>) -> Result<Option<PathBuf>, String> {
    if reg_key_counts(HKEY_LOCAL_MACHINE, IFEO_BASE).is_none() {
        return Ok(None);
    }
    let bak_dir = match app_dir {
        Some(d) => patch::patcher_dir(d).join("backups"),
        None => env::var_os("LOCALAPPDATA")
            .map(|l| PathBuf::from(l).join(r"Programs\Antigravity Russki\backups"))
            .unwrap_or_else(env::temp_dir),
    };
    fs::create_dir_all(&bak_dir)
        .map_err(|e| format!("Не удалось создать папку для резервной копии IFEO: {e}"))?;
    let dst = bak_dir.join(format!("ifeo-before-recovery-{}.reg", win::next_unique_id()));
    let system = env::var_os("SystemRoot").ok_or_else(|| "SystemRoot не задан.".to_owned())?;
    let reg_exe = PathBuf::from(system).join(r"System32\reg.exe");
    let output = Command::new(reg_exe)
        .creation_flags(CREATE_NO_WINDOW)
        .args(["export", IFEO_BASE_REG])
        .arg(&dst)
        .arg("/y")
        .output()
        .map_err(|e| format!("Не удалось запустить reg.exe export для копии IFEO: {e}"))?;
    if !output.status.success() || !dst.is_file() {
        return Err(format!(
            "Не удалось сохранить резервную копию IFEO в «{}» (код {:?}). Удаление остановлено для безопасности.",
            dst.display(),
            output.status.code()
        ));
    }
    Ok(Some(dst))
}

fn is_safe_patcher_dir_name(dir: &Path) -> bool {
    dir.file_name()
        .map(|n| {
            let s = n.to_string_lossy();
            let lower = s.to_ascii_lowercase();
            lower.ends_with(" russki") || lower == "russkiauto"
        })
        .unwrap_or(false)
}

/// Remove ONLY our legacy `RusskiAntigravity` IFEO subkey matching `app_dir` after saving a verified `.reg` backup.
/// Preserves unrelated subkeys, values (e.g., MitigationOptions, GlobalFlag), and other Antigravity installations.
pub fn remove_legacy_ifeo_elevated(
    app_dir: Option<&Path>,
    remove_backups: bool,
) -> io::Result<CleanupResult> {
    let mut dirs_to_clean = Vec::new();
    if let Some(d) = app_dir {
        dirs_to_clean.push(patch::patcher_dir(d));
        dirs_to_clean.push(d.join("RusskiAuto"));
    } else if let Some(filter_exe) = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "FilterFullPath") {
        if let Some(parent) = Path::new(filter_exe.trim()).parent() {
            let cand = patch::patcher_dir(parent);
            if !dirs_to_clean.contains(&cand) {
                dirs_to_clean.push(cand);
            }
        }
    }

    let matches_this_install = is_legacy_ifeo_present(app_dir);
    let mut saved_reg_backup = None;
    if matches_this_install {
        // Backup MUST succeed before deleting anything in HKLM IFEO.
        saved_reg_backup = export_ifeo_backup(app_dir).map_err(io::Error::other)?;
        reg_delete_key(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY)?;
    }

    if let Some((subkeys, values)) = reg_key_counts(HKEY_LOCAL_MACHINE, IFEO_BASE) {
        if subkeys == 0 && matches_this_install {
            let _ = reg_delete_value(HKEY_LOCAL_MACHINE, IFEO_BASE, "UseFilter");
            if let Some((s2, v2)) = reg_key_counts(HKEY_LOCAL_MACHINE, IFEO_BASE) {
                if s2 == 0 && v2 == 0 {
                    let _ = reg_delete_key(HKEY_LOCAL_MACHINE, IFEO_BASE);
                }
            }
        } else if subkeys == 0 && values == 0 {
            let _ = reg_delete_key(HKEY_LOCAL_MACHINE, IFEO_BASE);
        }
    }

    let mut result = CleanupResult::default();
    // Do not wipe a .reg backup we just exported in this same invocation.
    if remove_backups && saved_reg_backup.is_none() {
        let pd = legacy_program_data_dir();
        if pd.exists() {
            let _ = fs::remove_dir_all(&pd);
        }
        for dir in dirs_to_clean {
            let r = cleanup_patcher_dir(&dir, true);
            result.dir_deleted |= r.dir_deleted;
            result.deferred_reboot |= r.deferred_reboot;
            result.failed_locked |= r.failed_locked;
        }
        let _ = reg_delete_key(HKEY_CURRENT_USER, r"Software\Russki Antigravity");
    }
    Ok(result)
}

fn remove_or_defer(path: &Path, res: &mut CleanupResult) -> bool {
    if fs::remove_file(path).is_ok() {
        return true;
    }
    if win::schedule_delete_on_reboot(path) {
        res.deferred_reboot = true;
    } else {
        res.failed_locked = true;
    }
    false
}

pub fn cleanup_patcher_dir(dir: &Path, remove_backups: bool) -> CleanupResult {
    let mut res = CleanupResult::default();
    if !dir.is_dir() || !is_safe_patcher_dir_name(dir) {
        return res;
    }
    if remove_backups {
        let _ = fs::remove_dir_all(dir.join("backups"));
    }
    let cache_dir = dir.join("cache");
    let mut cache_deferred = false;
    if let Ok(entries) = fs::read_dir(&cache_dir) {
        for ent in entries.flatten() {
            let p = ent.path();
            if p.is_file() && !remove_or_defer(&p, &mut res) {
                cache_deferred = true;
            }
        }
    }
    if cache_dir.is_dir() && fs::remove_dir(&cache_dir).is_err() && cache_deferred {
        let _ = win::schedule_delete_on_reboot(&cache_dir);
    }
    let _ = fs::remove_file(dir.join("config.txt"));
    let _ = fs::remove_file(dir.join("launch.cfg"));

    let mut child_deferred = cache_deferred;
    if let Ok(entries) = fs::read_dir(dir) {
        for ent in entries.flatten() {
            let name = ent.file_name().to_string_lossy().into_owned();
            if name.starts_with("RusskiAuto.old.")
                || (name.starts_with("RusskiAuto.") && name.ends_with(".tmp"))
            {
                let p = ent.path();
                if !remove_or_defer(&p, &mut res) {
                    child_deferred = true;
                }
            }
        }
    }

    let exe = dir.join("RusskiAuto.exe");
    if exe.is_file() && fs::remove_file(&exe).is_err() {
        if win::schedule_delete_on_reboot(&exe) {
            let _ = win::schedule_delete_on_reboot(dir);
            res.deferred_reboot = true;
        } else {
            res.failed_locked = true;
        }
        return res;
    }
    if fs::remove_dir(dir).is_ok() {
        res.dir_deleted = true;
    } else if dir.exists() && remove_backups {
        let is_empty = fs::read_dir(dir)
            .map(|mut it| it.next().is_none())
            .unwrap_or(false);
        if is_empty || child_deferred {
            if win::schedule_delete_on_reboot(dir) {
                res.deferred_reboot = true;
            } else {
                res.failed_locked = true;
            }
        } else {
            res.failed_locked = true;
        }
    }
    res
}

/// Remove leftover legacy IFEO hook if present (never installs IFEO).
/// Keeps backups intact when `remove_backups` is false.
/// Uses the child exit code bitmask (`0x40..0x47`) to return exact `CleanupResult` without temp files.
pub fn remove_legacy_ifeo(app_dir: &Path, remove_backups: bool) -> Result<CleanupResult, String> {
    if !is_legacy_ifeo_present(Some(app_dir)) {
        if remove_backups {
            let mut res = CleanupResult::default();
            let pd = legacy_program_data_dir();
            if pd.exists() {
                let _ = fs::remove_dir_all(&pd);
            }
            for dir in [patch::patcher_dir(app_dir), app_dir.join("RusskiAuto")] {
                let r = cleanup_patcher_dir(&dir, true);
                res.dir_deleted |= r.dir_deleted;
                res.deferred_reboot |= r.deferred_reboot;
                res.failed_locked |= r.failed_locked;
            }
            let _ = reg_delete_key(HKEY_CURRENT_USER, r"Software\Russki Antigravity");
            return Ok(res);
        }
        return Ok(CleanupResult::default());
    }
    if win::is_elevated() {
        return remove_legacy_ifeo_elevated(Some(app_dir), remove_backups)
            .map_err(|e| format!("Не удалось удалить старый перехват IFEO: {e}"));
    }
    let dir_s = win::strip_unc_prefix(app_dir);
    let keep_flag = if remove_backups { "clean" } else { "keep-backups" };
    let code = win::run_elevated_self(&["--unregister-ifeo", &dir_s, keep_flag])
        .map_err(|e| e.to_string())?;
    if code != 0 && CleanupResult::from_exit_code(code).is_none() {
        return Err(format!("Не удалось удалить старый перехват IFEO (код {code})."));
    }
    if is_legacy_ifeo_present(Some(app_dir)) {
        return Err("Старый перехват IFEO всё ещё присутствует в реестре Windows.".to_owned());
    }
    if remove_backups {
        let _ = reg_delete_key(HKEY_CURRENT_USER, r"Software\Russki Antigravity");
    }
    Ok(CleanupResult::from_exit_code(code).unwrap_or_default())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn safe_patcher_dir_name_rejects_app_dir() {
        assert!(!is_safe_patcher_dir_name(Path::new(r"C:\Apps\Antigravity")));
        assert!(is_safe_patcher_dir_name(Path::new(r"C:\Apps\Antigravity Russki")));
        assert!(is_safe_patcher_dir_name(Path::new(r"C:\Apps\Antigravity russki")));
        assert!(is_safe_patcher_dir_name(Path::new(r"C:\Apps\Antigravity\RusskiAuto")));
    }

    #[test]
    fn cleanup_exit_code_roundtrip() {
        let r = CleanupResult {
            dir_deleted: true,
            deferred_reboot: false,
            failed_locked: true,
        };
        let code = r.to_exit_code();
        assert_eq!(CleanupResult::from_exit_code(code), Some(r));
        assert_eq!(CleanupResult::from_exit_code(0), None);
        assert_eq!(CleanupResult::from_exit_code(1), None);
    }

    #[test]
    fn cleanup_patcher_dir_removes_leftover_tmp_and_reports_deleted() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("Antigravity Russki");
        fs::create_dir_all(dir.join("cache")).unwrap();
        fs::create_dir_all(dir.join("backups")).unwrap();
        fs::write(dir.join("RusskiAuto.old.123"), b"old").unwrap();
        fs::write(dir.join("RusskiAuto.456.tmp"), b"tmp").unwrap();
        fs::write(dir.join("launch.cfg"), b"C:\\Apps\\Antigravity").unwrap();
        let res = cleanup_patcher_dir(&dir, true);
        assert!(res.dir_deleted);
        assert!(!res.deferred_reboot);
        assert!(!res.failed_locked);
        assert!(!dir.exists());
    }
}
