use std::env;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::ptr::{null, null_mut};

use windows_sys::Win32::Foundation::ERROR_FILE_NOT_FOUND;
use windows_sys::Win32::System::Registry::{
    HKEY, HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, KEY_READ, KEY_WRITE, REG_DWORD,
    REG_OPTION_NON_VOLATILE, REG_SZ, RegCloseKey, RegCreateKeyExW, RegDeleteKeyW,
    RegDeleteValueW, RegOpenKeyExW, RegQueryInfoKeyW, RegQueryValueExW, RegSetValueExW,
};

use crate::{patch, win};

const IFEO_BASE: &str = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Antigravity.exe";
const IFEO_FILTER_SUBKEY: &str = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Antigravity.exe\RusskiAntigravity";
const LEGACY_REL: &str = r"Russki Antigravity\Auto";

pub fn installed_dir(app_dir: &Path) -> PathBuf {
    patch::patcher_dir(app_dir)
}

pub fn installed_exe_path(app_dir: &Path) -> PathBuf {
    installed_dir(app_dir).join("RusskiAuto.exe")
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

pub fn read_configured_app_dir() -> Option<PathBuf> {
    // 1. Primary: HKLM IFEO FilterFullPath (zero external config files needed)
    if let Some(filter_exe) = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "FilterFullPath") {
        let p = Path::new(filter_exe.trim());
        if let Some(parent) = p.parent() {
            if parent.is_absolute() && parent.join("Antigravity.exe").is_file() {
                return Some(parent.to_path_buf());
            }
        }
    }
    // 2. Sibling folder: <parent>\<name> Russki\RusskiAuto.exe -> <parent>\<name>
    if let Ok(exe) = env::current_exe() {
        if let Some(folder) = exe.parent() {
            if let (Some(parent), Some(name)) = (folder.parent(), folder.file_name()) {
                let s = name.to_string_lossy();
                if let Some(base) = s.strip_suffix(" Russki") {
                    let sib = parent.join(base);
                    if sib.join("Antigravity.exe").is_file() {
                        return Some(sib);
                    }
                }
                if s.eq_ignore_ascii_case("RusskiAuto") && parent.join("Antigravity.exe").is_file()
                {
                    return Some(parent.to_path_buf());
                }
            }
        }
    }
    // 3. Legacy fallbacks
    if let Ok(text) = fs::read_to_string(legacy_program_data_dir().join("config.txt")) {
        if let Some(first) = text.lines().next() {
            let p = PathBuf::from(first.trim());
            if p.is_absolute() && p.join("Antigravity.exe").is_file() {
                return Some(p);
            }
        }
    }
    if let Some(legacy) = legacy_user_dir() {
        if let Ok(text) = fs::read_to_string(legacy.join("launch.txt")) {
            if let Some(first) = text.lines().next() {
                let p = PathBuf::from(first.trim());
                if p.is_absolute() && p.join("Antigravity.exe").is_file() {
                    return Some(p);
                }
            }
        }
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
        if res != 0 || reg_type != REG_SZ || bytes < 2 {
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
        Some(String::from_utf16_lossy(&buf))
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

fn reg_write_dword(root: HKEY, subkey: &str, value_name: &str, val: u32) -> io::Result<()> {
    let sub_w = win::str_to_wide(subkey);
    let val_w = win::str_to_wide(value_name);
    unsafe {
        let mut hkey: HKEY = null_mut();
        let rc = RegCreateKeyExW(
            root,
            sub_w.as_ptr(),
            0,
            null(),
            REG_OPTION_NON_VOLATILE,
            KEY_WRITE,
            null(),
            &mut hkey,
            null_mut(),
        );
        if rc != 0 {
            return Err(io::Error::from_raw_os_error(rc as i32));
        }
        let rc2 = RegSetValueExW(
            hkey,
            val_w.as_ptr(),
            0,
            REG_DWORD,
            (&val as *const u32) as *const u8,
            4,
        );
        RegCloseKey(hkey);
        if rc2 != 0 {
            return Err(io::Error::from_raw_os_error(rc2 as i32));
        }
    }
    Ok(())
}

fn reg_write_sz(root: HKEY, subkey: &str, value_name: &str, val: &str) -> io::Result<()> {
    let sub_w = win::str_to_wide(subkey);
    let val_w = win::str_to_wide(value_name);
    let data_w = win::str_to_wide(val);
    unsafe {
        let mut hkey: HKEY = null_mut();
        let rc = RegCreateKeyExW(
            root,
            sub_w.as_ptr(),
            0,
            null(),
            REG_OPTION_NON_VOLATILE,
            KEY_WRITE,
            null(),
            &mut hkey,
            null_mut(),
        );
        if rc != 0 {
            return Err(io::Error::from_raw_os_error(rc as i32));
        }
        let rc2 = RegSetValueExW(
            hkey,
            val_w.as_ptr(),
            0,
            REG_SZ,
            data_w.as_ptr() as *const u8,
            (data_w.len() * 2) as u32,
        );
        RegCloseKey(hkey);
        if rc2 != 0 {
            return Err(io::Error::from_raw_os_error(rc2 as i32));
        }
    }
    Ok(())
}

fn reg_subkey_count(root: HKEY, subkey: &str) -> Option<u32> {
    let sub_w = win::str_to_wide(subkey);
    unsafe {
        let mut hkey: HKEY = null_mut();
        if RegOpenKeyExW(root, sub_w.as_ptr(), 0, KEY_READ, &mut hkey) != 0 {
            return None;
        }
        let mut subkeys = 0u32;
        let rc = RegQueryInfoKeyW(
            hkey,
            null_mut(),
            null_mut(),
            null_mut(),
            &mut subkeys,
            null_mut(),
            null_mut(),
            null_mut(),
            null_mut(),
            null_mut(),
            null_mut(),
            null_mut(),
        );
        RegCloseKey(hkey);
        if rc == 0 { Some(subkeys) } else { None }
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

pub fn expected_debugger_value(app_dir: &Path) -> String {
    let exe = win::strip_unc_prefix(
        &fs::canonicalize(installed_exe_path(app_dir))
            .unwrap_or_else(|_| installed_exe_path(app_dir)),
    );
    format!("{} --ifeo", win::quote_win_arg(&exe))
}

fn files_identical(a: &Path, b: &Path) -> bool {
    let (Ok(ma), Ok(mb)) = (fs::metadata(a), fs::metadata(b)) else {
        return false;
    };
    if ma.len() != mb.len() {
        return false;
    }
    match (fs::read(a), fs::read(b)) {
        (Ok(ba), Ok(bb)) => ba == bb,
        _ => false,
    }
}

pub fn is_hook_active_for(app_dir: &Path) -> bool {
    let use_filter = reg_read_dword(HKEY_LOCAL_MACHINE, IFEO_BASE, "UseFilter").unwrap_or(0);
    if use_filter == 0 {
        return false;
    }
    let Some(filter_path) = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "FilterFullPath")
    else {
        return false;
    };
    let Some(debugger) = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "Debugger") else {
        return false;
    };
    let dest_exe = installed_exe_path(app_dir);
    if !dest_exe.is_file() {
        return false;
    }
    let canonical_exe = win::strip_unc_prefix(
        &fs::canonicalize(app_dir.join("Antigravity.exe"))
            .unwrap_or_else(|_| app_dir.join("Antigravity.exe")),
    );
    win::eq_ordinal_icase(&filter_path, &canonical_exe)
        && win::eq_ordinal_icase(&debugger, &expected_debugger_value(app_dir))
}

fn cleanup_legacy_dirs(app_dir: &Path) {
    let pd = legacy_program_data_dir();
    if pd.exists() {
        let _ = fs::remove_dir_all(&pd);
    }
    if let Some(parent) = pd.parent() {
        let _ = fs::remove_dir(parent);
    }
    let old_inside = app_dir.join("RusskiAuto");
    if old_inside.is_dir() {
        let _ = fs::remove_dir_all(&old_inside);
    }
}

pub fn register_ifeo_elevated(app_dir: &Path, source_exe: &Path) -> io::Result<()> {
    let canonical_dir_str = win::strip_unc_prefix(
        &fs::canonicalize(app_dir).unwrap_or_else(|_| app_dir.to_path_buf()),
    );
    let canonical_dir = PathBuf::from(&canonical_dir_str);
    let target_dir = installed_dir(&canonical_dir);
    fs::create_dir_all(&target_dir)?;

    // Migrate backups from previous in-folder `<app_dir>\RusskiAuto\backups` if present.
    let old_backups = canonical_dir.join("RusskiAuto").join("backups");
    let new_backups = target_dir.join("backups");
    if old_backups.is_dir() && !new_backups.exists() {
        let _ = fs::rename(&old_backups, &new_backups);
    }

    let dest_exe = installed_exe_path(&canonical_dir);
    let canonical_src = fs::canonicalize(source_exe).unwrap_or_else(|_| source_exe.to_path_buf());
    let canonical_dst = fs::canonicalize(&dest_exe).unwrap_or_else(|_| dest_exe.clone());
    if !win::eq_ordinal_icase(
        &win::strip_unc_prefix(&canonical_src),
        &win::strip_unc_prefix(&canonical_dst),
    ) {
        let id = win::next_unique_id();
        let tmp_exe = target_dir.join(format!("RusskiAuto.{id}.tmp"));
        fs::copy(source_exe, &tmp_exe)?;
        if dest_exe.exists() {
            if fs::remove_file(&dest_exe).is_err() {
                let old_exe = target_dir.join(format!("RusskiAuto.old.{id}"));
                fs::rename(&dest_exe, &old_exe)?;
                win::schedule_delete_on_reboot(&old_exe);
            }
        }
        fs::rename(&tmp_exe, &dest_exe)?;
    }

    let filter_exe = win::strip_unc_prefix(&canonical_dir.join("Antigravity.exe"));
    let debugger = format!(
        "{} --ifeo",
        win::quote_win_arg(&win::strip_unc_prefix(&dest_exe))
    );
    reg_write_dword(HKEY_LOCAL_MACHINE, IFEO_BASE, "UseFilter", 1)?;
    reg_write_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "FilterFullPath", &filter_exe)?;
    reg_write_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "Debugger", &debugger)?;
    cleanup_legacy_dirs(&canonical_dir);
    Ok(())
}

fn is_safe_patcher_dir_name(dir: &Path) -> bool {
    dir.file_name()
        .map(|n| {
            let s = n.to_string_lossy();
            s.ends_with(" Russki") || s.eq_ignore_ascii_case("RusskiAuto")
        })
        .unwrap_or(false)
}

pub fn unregister_ifeo_elevated(app_dir: Option<&Path>, remove_backups: bool) -> io::Result<()> {
    let mut dirs_to_clean = Vec::new();
    if let Some(d) = app_dir {
        dirs_to_clean.push(installed_dir(d));
        dirs_to_clean.push(d.join("RusskiAuto"));
    }
    if let Some(filter_exe) = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "FilterFullPath") {
        if let Some(parent) = Path::new(filter_exe.trim()).parent() {
            let cand = installed_dir(parent);
            if !dirs_to_clean.contains(&cand) {
                dirs_to_clean.push(cand);
            }
        }
    }

    reg_delete_key(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY)?;
    // Only remove UseFilter and IFEO_BASE when no other subkeys remain.
    if reg_subkey_count(HKEY_LOCAL_MACHINE, IFEO_BASE) == Some(0) {
        let _ = reg_delete_value(HKEY_LOCAL_MACHINE, IFEO_BASE, "UseFilter");
        let _ = reg_delete_key(HKEY_LOCAL_MACHINE, IFEO_BASE);
    }

    let pd = legacy_program_data_dir();
    if pd.exists() {
        let _ = fs::remove_dir_all(&pd);
    }

    for dir in dirs_to_clean {
        if !dir.is_dir() || !is_safe_patcher_dir_name(&dir) {
            continue;
        }
        if remove_backups {
            let _ = fs::remove_dir_all(dir.join("backups"));
        }
        if let Ok(entries) = fs::read_dir(dir.join("cache")) {
            for ent in entries.flatten() {
                let p = ent.path();
                if p.is_file() && fs::remove_file(&p).is_err() {
                    win::schedule_delete_on_reboot(&p);
                }
            }
        }
        let _ = fs::remove_dir(dir.join("cache"));
        let _ = fs::remove_file(dir.join("config.txt"));
        let exe = dir.join("RusskiAuto.exe");
        if exe.is_file() && fs::remove_file(&exe).is_err() {
            win::schedule_delete_on_reboot(&exe);
            win::schedule_delete_on_reboot(&dir);
        } else {
            let _ = fs::remove_dir(&dir);
        }
    }
    let _ = reg_delete_key(HKEY_CURRENT_USER, r"Software\Russki Antigravity");
    Ok(())
}

fn desktop_dir() -> Option<PathBuf> {
    if let Some(raw) = reg_read_sz(
        HKEY_CURRENT_USER,
        r"Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders",
        "Desktop",
    ) {
        let expanded = if let Some(rest) = raw.strip_prefix("%USERPROFILE%") {
            env::var_os("USERPROFILE").map(|u| format!("{}{}", u.to_string_lossy(), rest))
        } else {
            Some(raw)
        };
        if let Some(p) = expanded {
            let path = PathBuf::from(p);
            if path.is_dir() {
                return Some(path);
            }
        }
    }
    env::var_os("USERPROFILE").map(|u| PathBuf::from(u).join("Desktop"))
}

/// Restore any `.lnk` shortcuts rewritten by the earlier prototype.
pub fn cleanup_legacy_shortcuts() {
    let Some(legacy) = legacy_user_dir() else {
        return;
    };
    let desktop = desktop_dir().map(|d| d.join("Antigravity.lnk"));
    let programs = env::var_os("APPDATA").map(|a| {
        PathBuf::from(a).join(r"Microsoft\Windows\Start Menu\Programs\Antigravity.lnk")
    });
    for (orig_name, link_opt) in [("desktop.original", desktop), ("programs.original", programs)] {
        let orig = legacy.join(orig_name);
        if orig.is_file() {
            if let Some(link) = link_opt {
                let _ = fs::copy(&orig, &link);
            }
            let _ = fs::remove_file(&orig);
        }
    }
    let _ = fs::remove_file(legacy.join("launch.txt"));
    let _ = fs::remove_file(legacy.join("operation.lock"));
    let _ = fs::remove_dir(&legacy);
    if let Some(parent) = legacy.parent() {
        let _ = fs::remove_dir(parent);
    }
}

pub fn install_hook(app_dir: &Path, source_exe: &Path) -> Result<(), String> {
    cleanup_legacy_shortcuts();
    // Skip elevation only when hook is active AND installed binary matches current EXE bytes.
    if is_hook_active_for(app_dir) && files_identical(source_exe, &installed_exe_path(app_dir)) {
        return Ok(());
    }
    if win::is_elevated() {
        register_ifeo_elevated(app_dir, source_exe)
            .map_err(|e| format!("Не удалось подключить перехват запуска: {e}"))?;
        return Ok(());
    }
    let dir_s = win::strip_unc_prefix(app_dir);
    let src_s = win::strip_unc_prefix(source_exe);
    let code = win::run_elevated_self(&["--register-ifeo", &dir_s, &src_s])
        .map_err(|e| e.to_string())?;
    if code != 0 {
        return Err(format!(
            "Не удалось зарегистрировать перехват запуска Antigravity (код {code})."
        ));
    }
    if !is_hook_active_for(app_dir) {
        return Err("Перехват запуска не подтверждён в реестре Windows.".to_owned());
    }
    Ok(())
}

pub fn remove_hook(app_dir: &Path, remove_backups: bool) -> Result<(), String> {
    cleanup_legacy_shortcuts();
    let has_anything = reg_read_sz(HKEY_LOCAL_MACHINE, IFEO_FILTER_SUBKEY, "Debugger").is_some()
        || reg_read_dword(HKEY_LOCAL_MACHINE, IFEO_BASE, "UseFilter").is_some()
        || installed_dir(app_dir).exists()
        || app_dir.join("RusskiAuto").exists()
        || legacy_program_data_dir().exists();
    if !has_anything {
        return Ok(());
    }
    if win::is_elevated() {
        unregister_ifeo_elevated(Some(app_dir), remove_backups)
            .map_err(|e| format!("Не удалось удалить перехват запуска: {e}"))?;
        return Ok(());
    }
    let dir_s = win::strip_unc_prefix(app_dir);
    let keep_flag = if remove_backups { "clean" } else { "keep-backups" };
    let code = win::run_elevated_self(&["--unregister-ifeo", &dir_s, keep_flag])
        .map_err(|e| e.to_string())?;
    if code != 0 {
        return Err(format!("Не удалось удалить перехват запуска (код {code})."));
    }
    Ok(())
}
