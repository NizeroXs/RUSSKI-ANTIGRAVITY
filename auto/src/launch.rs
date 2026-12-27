use std::collections::{HashMap, HashSet};
use std::env;
use std::fs;
use std::io;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use windows_sys::Win32::Foundation::ERROR_FILE_NOT_FOUND;
use windows_sys::Win32::System::Registry::{
    HKEY, HKEY_CURRENT_USER, KEY_READ, KEY_WRITE, REG_EXPAND_SZ, REG_OPTION_NON_VOLATILE, REG_SZ,
    RegCloseKey, RegCreateKeyExW, RegDeleteValueW, RegOpenKeyExW, RegQueryValueExW, RegSetValueExW,
};

use crate::{ifeo, patch, win};

const PROTOCOL_CMD_KEY: &str = r"Software\Classes\antigravity\shell\open\command";
const CONFIG_FILE_NAME: &str = "launch.cfg";
const MANIFEST_FILE_NAME: &str = "shortcuts.manifest";
const CREATED_MARKER_NAME: &str = "created-russki.txt";
pub const RUSSKI_SHORTCUT_NAME: &str = "Russki Antigravity.lnk";
const RUSSKI_SHORTCUT_DESC: &str = "Запуск Antigravity с автопатчем региона (без IFEO)";
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

/// Native Unicode COM (`IShellLinkW` + `IPersistFile`) helper compiled once per PS invocation.
/// Avoids `WScript.Shell` ANSI code page corruption on non-Cyrillic Windows locales (ACP != 1251),
/// preserves extra shortcut properties (`ShowCmd`, `Hotkey`, `AppUserModelID`),
/// and filters NTFS reparse tags so OneDrive Files On-Demand placeholders are never skipped.
const SHELL_LINK_CS: &str = r#"
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

[ComImport, Guid("00021401-0000-0000-C000-000000000046")]
public class ShellLinkCoClass {}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
public interface IShellLinkW {
    void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszFile, int cchMaxPath, IntPtr pfd, uint fFlags);
    void GetIDList(out IntPtr ppidl);
    void SetIDList(IntPtr pidl);
    void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszName, int cchMaxName);
    void SetDescription([In, MarshalAs(UnmanagedType.LPWStr)] string pszName);
    void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszDir, int cchMaxPath);
    void SetWorkingDirectory([In, MarshalAs(UnmanagedType.LPWStr)] string pszDir);
    void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszArgs, int cchMaxPath);
    void SetArguments([In, MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
    void GetHotkey(out short pwHotkey);
    void SetHotkey(short wHotkey);
    void GetShowCmd(out int piShowCmd);
    void SetShowCmd(int iShowCmd);
    void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszIconPath, int cchIconPath, out int piIcon);
    void SetIconLocation([In, MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
    void SetRelativePath([In, MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, uint dwReserved);
    void Resolve(IntPtr hwnd, uint fFlags);
    void SetPath([In, MarshalAs(UnmanagedType.LPWStr)] string pszFile);
}

public static class RaLnk {
    const int STGM_READ = 0;
    const int STGM_READWRITE = 2;
    const uint IO_REPARSE_TAG_MOUNT_POINT = 0xA0000003u;
    const uint IO_REPARSE_TAG_SYMLINK = 0xA000000Cu;
    const uint FILE_ATTRIBUTE_DIRECTORY = 0x10u;
    const uint FILE_ATTRIBUTE_REPARSE_POINT = 0x400u;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WIN32_FIND_DATAW {
        public uint dwFileAttributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME ftCreationTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME ftLastAccessTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME ftLastWriteTime;
        public uint nFileSizeHigh;
        public uint nFileSizeLow;
        public uint dwReserved0;
        public uint dwReserved1;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string cFileName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)]
        public string cAlternateFileName;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr FindFirstFileW(string lpFileName, out WIN32_FIND_DATAW lpFindFileData);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool FindClose(IntPtr hFindFile);

    public static bool IsLinkOrJunction(string path) {
        WIN32_FIND_DATAW fd;
        IntPtr h = FindFirstFileW(path, out fd);
        if (h == new IntPtr(-1)) return false;
        FindClose(h);
        if ((fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0) return false;
        return fd.dwReserved0 == IO_REPARSE_TAG_SYMLINK || fd.dwReserved0 == IO_REPARSE_TAG_MOUNT_POINT;
    }

    public static bool IsAccessDenied(Exception ex) {
        while (ex != null) {
            if (ex is UnauthorizedAccessException || ex.HResult == unchecked((int)0x80070005)) return true;
            ex = ex.InnerException;
        }
        return false;
    }

    public static string[] Read(string path) {
        object obj = new ShellLinkCoClass();
        try {
            IPersistFile pf = (IPersistFile)obj;
            pf.Load(path, STGM_READ);
            IShellLinkW sl = (IShellLinkW)obj;
            StringBuilder sbTarget = new StringBuilder(1024);
            StringBuilder sbArgs = new StringBuilder(4096);
            StringBuilder sbCwd = new StringBuilder(1024);
            StringBuilder sbIcon = new StringBuilder(1024);
            int iconIdx = 0;
            sl.GetPath(sbTarget, sbTarget.Capacity, IntPtr.Zero, 0);
            sl.GetArguments(sbArgs, sbArgs.Capacity);
            sl.GetWorkingDirectory(sbCwd, sbCwd.Capacity);
            sl.GetIconLocation(sbIcon, sbIcon.Capacity, out iconIdx);
            string iconPath = sbIcon.ToString();
            string iconLoc = iconPath.Length > 0 ? (iconPath + "," + iconIdx.ToString()) : ("," + iconIdx.ToString());
            return new string[] { sbTarget.ToString(), sbArgs.ToString(), sbCwd.ToString(), iconLoc };
        } finally {
            Marshal.ReleaseComObject(obj);
        }
    }

    public static void Write(string path, string target, string args, string cwd, string iconPath, int iconIdx, bool hasDesc, string desc) {
        string parent = System.IO.Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(parent) && !System.IO.Directory.Exists(parent)) {
            System.IO.Directory.CreateDirectory(parent);
        }
        bool existed = System.IO.File.Exists(path);
        object obj = new ShellLinkCoClass();
        try {
            IPersistFile pf = (IPersistFile)obj;
            if (existed) {
                pf.Load(path, STGM_READWRITE);
            }
            IShellLinkW sl = (IShellLinkW)obj;
            sl.SetPath(target);
            sl.SetArguments(args ?? "");
            sl.SetWorkingDirectory(cwd ?? "");
            sl.SetIconLocation(iconPath ?? "", iconIdx);
            if (hasDesc) {
                sl.SetDescription(desc ?? "");
            }
            pf.Save(path, true);
        } finally {
            Marshal.ReleaseComObject(obj);
        }
    }
}
"#;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ShortcutScope {
    Desktop,
    Programs,
    CommonDesktop,
    CommonPrograms,
    Taskbar,
}

impl ShortcutScope {
    fn from_tag(tag: &str) -> Self {
        match tag {
            "desktop" => Self::Desktop,
            "programs" => Self::Programs,
            "common-desktop" => Self::CommonDesktop,
            "common-programs" => Self::CommonPrograms,
            "taskbar" => Self::Taskbar,
            _ => Self::Desktop,
        }
    }

    fn as_tag(&self) -> &'static str {
        match self {
            Self::Desktop => "desktop",
            Self::Programs => "programs",
            Self::CommonDesktop => "common-desktop",
            Self::CommonPrograms => "common-programs",
            Self::Taskbar => "taskbar",
        }
    }

    fn write_on_install(&self) -> bool {
        !matches!(self, Self::Taskbar)
    }

    fn is_common(&self) -> bool {
        matches!(self, Self::CommonDesktop | Self::CommonPrograms)
    }
}

#[derive(Debug, Clone)]
pub struct ShortcutRoot {
    pub scope: ShortcutScope,
    pub dir: PathBuf,
    pub recursive: bool,
}

#[derive(Debug, Clone)]
pub struct DiscoveredShortcut {
    pub scope: ShortcutScope,
    pub path: PathBuf,
    pub info: LnkInfo,
}

#[derive(Debug, Clone)]
pub struct LnkInfo {
    pub target: String,
    pub args: String,
    pub cwd: String,
    pub icon: String,
}

#[derive(Debug, Clone)]
struct WriteTask {
    path: PathBuf,
    target: PathBuf,
    args: String,
    cwd: PathBuf,
    icon_path: String,
    icon_idx: i32,
    description: Option<String>,
}

#[derive(Debug, Clone, Default)]
pub struct LaunchStatus {
    pub desktop_wrapped_count: usize,
    pub programs_wrapped_count: usize,
    pub taskbar_wrapped: bool,
    pub protocol_wrapped: bool,
    pub russki_shortcut_present: bool,
    pub any_wrapped: bool,
    pub scan_error: Option<String>,
}

#[derive(Debug, Clone)]
pub struct InstallReport {
    pub wrapped_shortcuts: usize,
    pub protocol_wrapped: bool,
    pub russki_shortcut_created: bool,
    pub russki_shortcut_path: Option<PathBuf>,
    pub skipped_admin_shortcuts: usize,
    pub warnings: Vec<String>,
    pub wrapper_exe: PathBuf,
}

#[derive(Debug, Clone)]
pub struct RestoreReport {
    pub restored_shortcuts: usize,
    pub removed_russki_shortcut: bool,
    pub protocol_restored: bool,
    pub warnings: Vec<String>,
}

pub fn installed_dir(app_dir: &Path) -> PathBuf {
    patch::patcher_dir(app_dir)
}

pub fn installed_exe_path(app_dir: &Path) -> PathBuf {
    installed_dir(app_dir).join("RusskiAuto.exe")
}

pub fn launch_backup_dir(app_dir: &Path) -> PathBuf {
    installed_dir(app_dir).join("backups").join("launch")
}

pub fn config_path(app_dir: &Path) -> PathBuf {
    installed_dir(app_dir).join(CONFIG_FILE_NAME)
}

fn reg_read_string_raw(root: HKEY, subkey: &str, value_name: &str) -> Option<(String, bool)> {
    let sub_w = win::str_to_wide(subkey);
    let val_w = win::str_to_wide(value_name);
    unsafe {
        let mut hkey: HKEY = std::ptr::null_mut();
        if RegOpenKeyExW(root, sub_w.as_ptr(), 0, KEY_READ, &mut hkey) != 0 {
            return None;
        }
        let mut reg_type = 0u32;
        let mut bytes = 0u32;
        let rc = RegQueryValueExW(
            hkey,
            val_w.as_ptr(),
            std::ptr::null_mut(),
            &mut reg_type,
            std::ptr::null_mut(),
            &mut bytes,
        );
        if rc != 0 || (reg_type != REG_SZ && reg_type != REG_EXPAND_SZ) || bytes < 2 {
            RegCloseKey(hkey);
            return None;
        }
        let mut buf = vec![0u16; (bytes as usize + 1) / 2];
        let rc2 = RegQueryValueExW(
            hkey,
            val_w.as_ptr(),
            std::ptr::null_mut(),
            &mut reg_type,
            buf.as_mut_ptr() as *mut u8,
            &mut bytes,
        );
        RegCloseKey(hkey);
        if rc2 != 0 {
            return None;
        }
        if let Some(nul) = buf.iter().position(|&c| c == 0) {
            buf.truncate(nul);
        }
        let raw = String::from_utf16_lossy(&buf);
        Some((raw, reg_type == REG_EXPAND_SZ))
    }
}

fn reg_read_string(root: HKEY, subkey: &str, value_name: &str) -> Option<String> {
    let (raw, is_expand) = reg_read_string_raw(root, subkey, value_name)?;
    if is_expand {
        Some(win::expand_env_vars(&raw))
    } else {
        Some(raw)
    }
}

fn reg_write_sz(root: HKEY, subkey: &str, value_name: &str, value: &str) -> io::Result<()> {
    let sub_w = win::str_to_wide(subkey);
    let val_w = win::str_to_wide(value_name);
    let data_w = win::str_to_wide(value);
    unsafe {
        let mut hkey: HKEY = std::ptr::null_mut();
        let rc = RegCreateKeyExW(
            root,
            sub_w.as_ptr(),
            0,
            std::ptr::null(),
            REG_OPTION_NON_VOLATILE,
            KEY_WRITE,
            std::ptr::null(),
            &mut hkey,
            std::ptr::null_mut(),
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

fn reg_delete_value(root: HKEY, subkey: &str, value_name: &str) -> io::Result<()> {
    let sub_w = win::str_to_wide(subkey);
    let val_w = win::str_to_wide(value_name);
    unsafe {
        let mut hkey: HKEY = std::ptr::null_mut();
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

fn powershell_exe() -> io::Result<PathBuf> {
    let system = env::var_os("SystemRoot").ok_or_else(|| io::Error::other("SystemRoot не задан."))?;
    Ok(PathBuf::from(system).join(r"System32\WindowsPowerShell\v1.0\powershell.exe"))
}

fn run_ps_env(
    script: &str,
    envs: &[(&str, &str)],
    stdin_bytes: Option<&[u8]>,
) -> Result<String, String> {
    use std::io::Write;
    use std::process::Stdio;
    let ps = powershell_exe().map_err(|e| e.to_string())?;
    let wrapped = format!(
        "[Console]::OutputEncoding=[Text.Encoding]::UTF8;$OutputEncoding=[Text.Encoding]::UTF8;$ErrorActionPreference='Stop';trap{{$b=[Text.Encoding]::UTF8.GetBytes(($_|Out-String));$s=[Console]::OpenStandardError();$s.Write($b,0,$b.Length);$s.Flush();exit 1}};{script}"
    );
    let mut cmd = Command::new(ps);
    cmd.creation_flags(CREATE_NO_WINDOW)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .stdin(if stdin_bytes.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .args([
            "-NoLogo",
            "-NoProfile",
            "-NonInteractive",
            "-STA",
            "-ExecutionPolicy",
            "Bypass",
            "-Command",
            &wrapped,
        ]);
    for (k, v) in envs {
        cmd.env(k, v);
    }
    let mut child = cmd.spawn().map_err(|e| e.to_string())?;
    // Write stdin on a dedicated thread to avoid pipe deadlocks on large batches.
    let output = std::thread::scope(|s| {
        if let Some(input) = stdin_bytes {
            if let Some(mut stdin) = child.stdin.take() {
                s.spawn(move || {
                    let _ = stdin.write_all(input);
                });
            }
        }
        child.wait_with_output()
    })
    .map_err(|e| e.to_string())?;
    if !output.status.success() {
        let err = String::from_utf8_lossy(&output.stderr).trim().to_owned();
        let out = String::from_utf8_lossy(&output.stdout).trim().to_owned();
        return Err(if !err.is_empty() { err } else { out });
    }
    Ok(String::from_utf8_lossy(&output.stdout).into_owned())
}

fn encode_b64_utf8(s: &str) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let bytes = s.as_bytes();
    let mut out = String::with_capacity((bytes.len() + 2) / 3 * 4);
    for chunk in bytes.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let triple = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((triple >> 18) & 0x3F) as usize] as char);
        out.push(TABLE[((triple >> 12) & 0x3F) as usize] as char);
        out.push(if chunk.len() > 1 {
            TABLE[((triple >> 6) & 0x3F) as usize] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            TABLE[(triple & 0x3F) as usize] as char
        } else {
            '='
        });
    }
    out
}

fn decode_b64_utf8(s: &str) -> Option<String> {
    let clean: Vec<u8> = s.bytes().filter(|b| !b.is_ascii_whitespace()).collect();
    if clean.is_empty() {
        return Some(String::new());
    }
    if clean.len() % 4 != 0 {
        return None;
    }
    let val = |b: u8| -> Option<u8> {
        match b {
            b'A'..=b'Z' => Some(b - b'A'),
            b'a'..=b'z' => Some(b - b'a' + 26),
            b'0'..=b'9' => Some(b - b'0' + 52),
            b'+' => Some(62),
            b'/' => Some(63),
            _ => None,
        }
    };
    let mut out = Vec::with_capacity(clean.len() * 3 / 4);
    let last_idx = clean.len() / 4 - 1;
    for (idx, chunk) in clean.chunks_exact(4).enumerate() {
        let a = val(chunk[0])?;
        let b = val(chunk[1])?;
        out.push((a << 2) | (b >> 4));
        if chunk[2] == b'=' {
            if idx != last_idx || chunk[3] != b'=' {
                return None;
            }
            continue;
        }
        let c = val(chunk[2])?;
        out.push((b << 4) | (c >> 2));
        if chunk[3] == b'=' {
            if idx != last_idx {
                return None;
            }
            continue;
        }
        let d = val(chunk[3])?;
        out.push((c << 6) | d);
    }
    String::from_utf8(out).ok()
}

/// Split `path,index` safely even when `path` contains commas (e.g., `C:\Users\Doe, John\app.exe,0`).
fn split_icon_location(icon_loc: &str) -> (String, i32) {
    let trimmed = icon_loc.trim();
    if let Some((left, right)) = trimmed.rsplit_once(',') {
        if let Ok(idx) = right.trim().parse::<i32>() {
            return (left.trim().trim_matches('"').to_owned(), idx);
        }
    }
    (trimmed.trim_matches('"').to_owned(), 0)
}

fn system_shortcut_roots() -> (Option<PathBuf>, Option<PathBuf>, Vec<ShortcutRoot>) {
    let script = r#"
$pairs = @(
    @('desktop', [Environment]::GetFolderPath('Desktop')),
    @('programs', [Environment]::GetFolderPath('Programs')),
    @('appdata', [Environment]::GetFolderPath('ApplicationData')),
    @('common-desktop', [Environment]::GetFolderPath('CommonDesktopDirectory')),
    @('common-programs', [Environment]::GetFolderPath('CommonPrograms'))
)
foreach ($p in $pairs) {
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$p[1]))
    [Console]::WriteLine($p[0] + "`t" + $b64)
}
"#;
    let mut user_desktop: Option<PathBuf> = None;
    let mut user_appdata: Option<PathBuf> = None;
    let mut roots: Vec<ShortcutRoot> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let push_root = |roots: &mut Vec<ShortcutRoot>,
                     seen: &mut HashSet<String>,
                     scope: ShortcutScope,
                     path: PathBuf,
                     recursive: bool| {
        if !path.is_dir() {
            return;
        }
        let key = canonical_clean(&path).to_lowercase();
        if seen.insert(key) {
            roots.push(ShortcutRoot {
                scope,
                dir: path,
                recursive,
            });
        }
    };

    if let Ok(out) = run_ps_env(script, &[], None) {
        for line in out.lines() {
            let Some((tag, b64)) = line.split_once('\t') else {
                continue;
            };
            let Some(raw) = decode_b64_utf8(b64) else {
                continue;
            };
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                continue;
            }
            let p = PathBuf::from(trimmed);
            match tag.trim() {
                "appdata" => {
                    if p.is_dir() {
                        user_appdata = Some(p);
                    }
                }
                t => {
                    let scope = ShortcutScope::from_tag(t);
                    if scope == ShortcutScope::Desktop && user_desktop.is_none() && p.is_dir() {
                        user_desktop = Some(p.clone());
                    }
                    let recursive = matches!(scope, ShortcutScope::Programs | ShortcutScope::CommonPrograms);
                    push_root(&mut roots, &mut seen, scope, p, recursive);
                }
            }
        }
    }

    // Fallback to User Shell Folders only if KnownFolder returned empty (already expanded by reg_read_string).
    let reg_desktop = reg_read_string(
        HKEY_CURRENT_USER,
        r"Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders",
        "Desktop",
    );
    if user_desktop.is_none() {
        if let Some(ref raw) = reg_desktop {
            let p = PathBuf::from(raw);
            if p.is_dir() {
                user_desktop = Some(p.clone());
                push_root(&mut roots, &mut seen, ShortcutScope::Desktop, p, false);
            }
        }
    }
    // Use USERPROFILE\Desktop only if no redirected Desktop is configured.
    if user_desktop.is_none() && reg_desktop.is_none() {
        if let Some(p) = env::var_os("USERPROFILE").map(|u| PathBuf::from(u).join("Desktop")) {
            if p.is_dir() {
                user_desktop = Some(p.clone());
                push_root(&mut roots, &mut seen, ShortcutScope::Desktop, p, false);
            }
        }
    }
    let appdata_opt = user_appdata
        .clone()
        .or_else(|| env::var_os("APPDATA").map(PathBuf::from));
    if let Some(ref appdata) = appdata_opt {
        push_root(
            &mut roots,
            &mut seen,
            ShortcutScope::Programs,
            appdata.join(r"Microsoft\Windows\Start Menu\Programs"),
            true,
        );
        push_root(
            &mut roots,
            &mut seen,
            ShortcutScope::Taskbar,
            appdata.join(r"Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar"),
            false,
        );
    }

    (user_desktop, appdata_opt, roots)
}

/// Scan multiple roots for all `.lnk` files in ONE PowerShell invocation using native `IShellLinkW`.
/// Skips symlinks and junctions via NTFS reparse tags while preserving OneDrive cloud placeholders.
fn scan_shortcuts_batch(roots: &[ShortcutRoot]) -> Result<Vec<DiscoveredShortcut>, String> {
    if roots.is_empty() {
        return Ok(Vec::new());
    }
    let mut spec = String::new();
    for root in roots {
        if !root.dir.is_dir() {
            continue;
        }
        let rec = if root.recursive { "1" } else { "0" };
        spec.push_str(root.scope.as_tag());
        spec.push('\t');
        spec.push_str(rec);
        spec.push('\t');
        spec.push_str(&encode_b64_utf8(&win::strip_unc_prefix(&root.dir)));
        spec.push('\n');
    }
    if spec.is_empty() {
        return Ok(Vec::new());
    }

    let script = format!(
        r#"
Add-Type -TypeDefinition $env:RA_CS
$stdin = [Console]::OpenStandardInput()
$sr = New-Object IO.StreamReader($stdin, [Text.Encoding]::UTF8)
$allText = $sr.ReadToEnd()
$sr.Dispose()
foreach ($line in ($allText -split "`r?`n")) {{
    if ([string]::IsNullOrWhiteSpace($line)) {{ continue }}
    $parts = $line -split "`t", 3
    if ($parts.Count -lt 3) {{ continue }}
    $scope = $parts[0]
    $rec = ($parts[1] -eq '1')
    $rootDir = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($parts[2]))
    if (!(Test-Path -LiteralPath $rootDir -PathType Container)) {{ continue }}
    $stack = New-Object 'System.Collections.Generic.Stack[object]'
    $stack.Push(@($rootDir, 0))
    while ($stack.Count -gt 0) {{
        $item = $stack.Pop()
        $curDir = [string]$item[0]
        $depth = [int]$item[1]
        $entries = $null
        try {{ $entries = [IO.Directory]::EnumerateFileSystemEntries($curDir) }} catch {{ continue }}
        foreach ($entry in $entries) {{
            try {{
                if ([RaLnk]::IsLinkOrJunction($entry)) {{ continue }}
                $attr = [IO.File]::GetAttributes($entry)
                if (($attr -band [IO.FileAttributes]::Directory) -ne 0) {{
                    if ($rec -and $depth -lt 3) {{ $stack.Push(@($entry, ($depth + 1))) }}
                }} elseif ($entry.EndsWith('.lnk', [StringComparison]::OrdinalIgnoreCase)) {{
                    $vals = [RaLnk]::Read($entry)
                    $enc = {{
                        param([string]$v)
                        if ($null -eq $v) {{ $v = '' }}
                        [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($v))
                    }}
                    [Console]::WriteLine($scope + "`t" + (& $enc $entry) + "`t" + (& $enc $vals[0]) + "`t" + (& $enc $vals[1]) + "`t" + (& $enc $vals[2]) + "`t" + (& $enc $vals[3]))
                }}
            }} catch {{ continue }}
        }}
    }}
}}
"#
    );

    let out = run_ps_env(&script, &[("RA_CS", SHELL_LINK_CS)], Some(spec.as_bytes()))?;
    let mut found = Vec::new();
    for line in out.lines() {
        let parts: Vec<&str> = line.split('\t').collect();
        if parts.len() < 6 {
            continue;
        }
        let (Some(path_s), Some(target), Some(args), Some(cwd), Some(icon)) = (
            decode_b64_utf8(parts[1]),
            decode_b64_utf8(parts[2]),
            decode_b64_utf8(parts[3]),
            decode_b64_utf8(parts[4]),
            decode_b64_utf8(parts[5]),
        ) else {
            continue;
        };
        if path_s.trim().is_empty() {
            continue;
        }
        found.push(DiscoveredShortcut {
            scope: ShortcutScope::from_tag(parts[0].trim()),
            path: PathBuf::from(path_s),
            info: LnkInfo {
                target: target.trim().to_owned(),
                args,
                cwd,
                icon,
            },
        });
    }
    Ok(found)
}

/// Write/create a batch of shortcuts in ONE PowerShell invocation via native `IShellLinkW`.
/// Returns one status per task: `"OK"`, `"DENIED"`, or `"ERR:<message>"`.
fn write_shortcuts_batch(tasks: &[WriteTask]) -> Result<Vec<String>, String> {
    if tasks.is_empty() {
        return Ok(Vec::new());
    }
    let mut spec = String::new();
    for t in tasks {
        let desc = t.description.as_deref().unwrap_or("");
        let has_desc = if t.description.is_some() { "1" } else { "0" };
        spec.push_str(&encode_b64_utf8(&win::strip_unc_prefix(&t.path)));
        spec.push('\t');
        spec.push_str(&encode_b64_utf8(&win::strip_unc_prefix(&t.target)));
        spec.push('\t');
        spec.push_str(&encode_b64_utf8(&t.args));
        spec.push('\t');
        spec.push_str(&encode_b64_utf8(&win::strip_unc_prefix(&t.cwd)));
        spec.push('\t');
        spec.push_str(&encode_b64_utf8(&t.icon_path));
        spec.push('\t');
        spec.push_str(&t.icon_idx.to_string());
        spec.push('\t');
        spec.push_str(has_desc);
        spec.push('\t');
        spec.push_str(&encode_b64_utf8(desc));
        spec.push('\n');
    }

    let script = r#"
Add-Type -TypeDefinition $env:RA_CS
$stdin = [Console]::OpenStandardInput()
$sr = New-Object IO.StreamReader($stdin, [Text.Encoding]::UTF8)
$allText = $sr.ReadToEnd()
$sr.Dispose()
foreach ($line in ($allText -split "`r?`n")) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $parts = $line -split "`t", 8
    if ($parts.Count -lt 8) {
        [Console]::WriteLine('ERR:' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('Bad task line')))
        continue
    }
    $dec = { param([string]$s) [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s)) }
    try {
        $lnkPath = & $dec $parts[0]
        $target = & $dec $parts[1]
        $argsVal = & $dec $parts[2]
        $cwdVal = & $dec $parts[3]
        $iconPath = & $dec $parts[4]
        $iconIdx = [int]$parts[5]
        $hasDesc = ($parts[6] -eq '1')
        $descVal = & $dec $parts[7]
        [RaLnk]::Write($lnkPath, $target, $argsVal, $cwdVal, $iconPath, $iconIdx, $hasDesc, $descVal)
        [Console]::WriteLine('OK')
    } catch {
        if ([RaLnk]::IsAccessDenied($_.Exception)) {
            [Console]::WriteLine('DENIED')
        } else {
            [Console]::WriteLine('ERR:' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_.Exception.Message)))
        }
    }
}
"#;

    let out = run_ps_env(script, &[("RA_CS", SHELL_LINK_CS)], Some(spec.as_bytes()))?;
    let mut statuses = Vec::with_capacity(tasks.len());
    for line in out.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(b64) = trimmed.strip_prefix("ERR:") {
            let msg = decode_b64_utf8(b64).unwrap_or_else(|| "Ошибка записи ярлыка".to_owned());
            statuses.push(format!("ERR:{msg}"));
        } else {
            statuses.push(trimmed.to_owned());
        }
    }
    if statuses.len() != tasks.len() {
        return Err(format!(
            "Неполный ответ при обновлении ярлыков (ожидалось {}, получено {}).",
            tasks.len(),
            statuses.len()
        ));
    }
    Ok(statuses)
}

/// Read shortcut fields via native Unicode `IShellLinkW` + Base64-encoded UTF-8 lines.
pub fn read_lnk_info(lnk_path: &Path) -> Result<Option<LnkInfo>, String> {
    if !lnk_path.is_file() {
        return Ok(None);
    }
    let path_s = win::strip_unc_prefix(lnk_path);
    let script = r#"
Add-Type -TypeDefinition $env:RA_CS
$vals = [RaLnk]::Read($env:RA_LNK)
foreach ($v in $vals) {
    [Console]::WriteLine([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$v)))
}
"#;
    let out = run_ps_env(script, &[("RA_CS", SHELL_LINK_CS), ("RA_LNK", &path_s)], None)?;
    let lines: Vec<&str> = out.lines().collect();
    if lines.len() < 4 {
        return Err(format!("Неполный ответ при чтении ярлыка {}", lnk_path.display()));
    }
    Ok(Some(LnkInfo {
        target: decode_b64_utf8(lines[0])
            .ok_or_else(|| format!("Повреждён TargetPath при чтении ярлыка {}", lnk_path.display()))?
            .trim()
            .to_owned(),
        args: decode_b64_utf8(lines[1])
            .ok_or_else(|| format!("Повреждён Arguments при чтении ярлыка {}", lnk_path.display()))?,
        cwd: decode_b64_utf8(lines[2])
            .ok_or_else(|| format!("Повреждён WorkingDirectory при чтении ярлыка {}", lnk_path.display()))?,
        icon: decode_b64_utf8(lines[3])
            .ok_or_else(|| format!("Повреждён IconLocation при чтении ярлыка {}", lnk_path.display()))?,
    }))
}

pub fn write_lnk_fields(
    lnk_path: &Path,
    target_exe: &Path,
    args: &str,
    work_dir: &Path,
    icon_loc: &str,
) -> Result<(), String> {
    let (icon_path, icon_idx) = split_icon_location(icon_loc);
    let statuses = write_shortcuts_batch(&[WriteTask {
        path: lnk_path.to_path_buf(),
        target: target_exe.to_path_buf(),
        args: args.to_owned(),
        cwd: work_dir.to_path_buf(),
        icon_path,
        icon_idx,
        description: None,
    }])?;
    match statuses.first().map(String::as_str) {
        Some("OK") => Ok(()),
        Some("DENIED") => Err("Отказано в доступе к ярлыку.".to_owned()),
        Some(other) => Err(other.strip_prefix("ERR:").unwrap_or(other).to_owned()),
        None => Err("Пустой ответ при записи ярлыка.".to_owned()),
    }
}

pub fn strip_launch_prefix(args: &str) -> Option<&str> {
    let trimmed = args.trim_start();
    let head = trimmed.as_bytes().get(..8)?;
    if !head.eq_ignore_ascii_case(b"--launch") {
        return None;
    }
    let rest = &trimmed[8..];
    if rest.is_empty() || rest.starts_with(|c: char| c.is_ascii_whitespace()) {
        Some(rest.trim_start())
    } else {
        None
    }
}

fn resolve_icon_location(existing_icon: &str, real_exe: &Path) -> (String, i32) {
    let (icon_path, icon_idx) = split_icon_location(existing_icon);
    let points_to_wrapper = Path::new(&icon_path)
        .file_name()
        .map(|n| n.to_string_lossy().eq_ignore_ascii_case("RusskiAuto.exe"))
        .unwrap_or(false);
    if !icon_path.is_empty() && !points_to_wrapper {
        (icon_path, icon_idx)
    } else {
        (win::strip_unc_prefix(real_exe), 0)
    }
}

fn raw_protocol_tail(cmdline: &str) -> String {
    let wide: Vec<u16> = cmdline.encode_utf16().collect();
    let (_, after_exe, _) = win::scan_win_token(&wide, 0);
    String::from_utf16_lossy(&wide[after_exe..])
}

fn is_protocol_command_wrapped(proto_cmd: &str, wrapper_exe: &Path) -> bool {
    cmdline_targets_exe(proto_cmd, wrapper_exe)
        && strip_launch_prefix(&raw_protocol_tail(proto_cmd)).is_some()
}

fn extract_protocol_tail(cmdline: &str) -> String {
    let tail = raw_protocol_tail(cmdline);
    let after_trim = tail.trim_start();
    match strip_launch_prefix(after_trim) {
        Some(rest) => rest.to_owned(),
        None => after_trim.to_owned(),
    }
}

pub fn build_wrapped_protocol_command(current_proto: &str, wrapper_exe: &Path) -> String {
    let wrapper_quoted = win::quote_win_arg(&win::strip_unc_prefix(wrapper_exe));
    let tail = extract_protocol_tail(current_proto);
    if tail.is_empty() {
        format!("{wrapper_quoted} --launch \"%1\"")
    } else {
        format!("{wrapper_quoted} --launch {tail}")
    }
}

pub fn read_configured_app_dir() -> Option<PathBuf> {
    if let Ok(exe) = env::current_exe() {
        if let Some(folder) = exe.parent() {
            let cfg_file = folder.join(CONFIG_FILE_NAME);
            if let Ok(text) = fs::read_to_string(&cfg_file) {
                if let Some(first) = text.lines().next() {
                    let p = PathBuf::from(first.trim_start_matches('\u{feff}').trim());
                    if p.is_absolute() && p.join("Antigravity.exe").is_file() {
                        return Some(p);
                    }
                }
            }
            if let (Some(parent), Some(name)) = (folder.parent(), folder.file_name()) {
                let s = name.to_string_lossy();
                let lower = s.to_ascii_lowercase();
                if lower.ends_with(" russki") && s.len() > 7 {
                    let sib = parent.join(&s[..s.len() - 7]);
                    if sib.join("Antigravity.exe").is_file() {
                        return Some(sib);
                    }
                }
                if lower == "russkiauto" && parent.join("Antigravity.exe").is_file() {
                    return Some(parent.to_path_buf());
                }
            }
        }
    }
    if let Some(dir) = ifeo::read_legacy_configured_app_dir() {
        return Some(dir);
    }
    for path in [
        Some(ifeo::legacy_program_data_dir().join("config.txt")),
        ifeo::legacy_user_dir().map(|d| d.join("launch.txt")),
    ]
    .into_iter()
    .flatten()
    {
        if let Ok(text) = fs::read_to_string(path) {
            if let Some(first) = text.lines().next() {
                let p = PathBuf::from(first.trim_start_matches('\u{feff}').trim());
                if p.is_absolute() && p.join("Antigravity.exe").is_file() {
                    return Some(p);
                }
            }
        }
    }
    None
}

fn canonical_clean(path: &Path) -> String {
    win::strip_unc_prefix(&fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf()))
}

fn shortcut_hash(path: &Path) -> String {
    let key = canonical_clean(path).to_lowercase();
    win::sha256_hex(key.as_bytes())
        .map(|h| h[..16].to_owned())
        .unwrap_or_else(|| win::next_unique_id())
}

fn target_matches_exe(target: &str, expected: &Path) -> bool {
    if target.trim().is_empty() {
        return false;
    }
    let lhs = canonical_clean(Path::new(target.trim()));
    let rhs = canonical_clean(expected);
    win::eq_ordinal_icase(&lhs, &rhs)
}

fn cmdline_targets_exe(cmdline: &str, expected: &Path) -> bool {
    let wide = win::str_to_wide(cmdline);
    let args = win::split_windows_args(&wide);
    let Some(first) = args.first() else {
        return false;
    };
    target_matches_exe(&first.to_string_lossy(), expected)
}

pub fn expected_launch_args(orig_args: &str) -> String {
    let trimmed = orig_args.trim();
    if trimmed.is_empty() {
        "--launch".to_owned()
    } else {
        format!("--launch {trimmed}")
    }
}

fn read_manifest(bak_dir: &Path) -> HashMap<String, PathBuf> {
    let mut map = HashMap::new();
    let path = bak_dir.join(MANIFEST_FILE_NAME);
    let Ok(text) = fs::read_to_string(path) else {
        return map;
    };
    for line in text.lines() {
        let clean = line.trim_start_matches('\u{feff}');
        let Some((hash, p)) = clean.split_once('\t') else {
            continue;
        };
        let h = hash.trim();
        let pt = p.trim();
        if !h.is_empty() && !pt.is_empty() {
            map.insert(h.to_owned(), PathBuf::from(pt));
        }
    }
    map
}

/// Atomic manifest replace on Windows NTFS (`fs::rename` replaces existing atomically without deleting first).
fn write_manifest_atomic(bak_dir: &Path, map: &HashMap<String, PathBuf>) -> io::Result<()> {
    let dst = bak_dir.join(MANIFEST_FILE_NAME);
    if map.is_empty() {
        let _ = fs::remove_file(&dst);
        return Ok(());
    }
    let mut keys: Vec<&String> = map.keys().collect();
    keys.sort();
    let mut body = String::new();
    for k in keys {
        body.push_str(k);
        body.push('\t');
        body.push_str(&win::strip_unc_prefix(&map[k]));
        body.push('\n');
    }
    let tmp = bak_dir.join(format!("shortcuts.{}.tmp", win::next_unique_id()));
    fs::write(&tmp, body.as_bytes())?;
    if let Err(err) = fs::rename(&tmp, &dst) {
        let _ = fs::remove_file(&tmp);
        return Err(err);
    }
    Ok(())
}

pub fn inspect_launch_status(app_dir: &Path) -> LaunchStatus {
    let (user_desktop, _appdata, roots) = system_shortcut_roots();
    inspect_launch_status_in_roots(app_dir, user_desktop.as_deref(), &roots, true)
}

fn inspect_launch_status_in_roots(
    app_dir: &Path,
    user_desktop: Option<&Path>,
    roots: &[ShortcutRoot],
    check_protocol: bool,
) -> LaunchStatus {
    let wrapper_exe = installed_exe_path(app_dir);
    let russki_lnk = user_desktop.map(|d| d.join(RUSSKI_SHORTCUT_NAME));
    let mut status = LaunchStatus::default();
    match scan_shortcuts_batch(roots) {
        Ok(found) => {
            for item in found {
                let is_wrap = target_matches_exe(&item.info.target, &wrapper_exe)
                    && strip_launch_prefix(&item.info.args).is_some();
                if !is_wrap {
                    continue;
                }
                if let Some(ref rl) = russki_lnk {
                    if win::eq_ordinal_icase(&canonical_clean(&item.path), &canonical_clean(rl)) {
                        status.russki_shortcut_present = true;
                        continue;
                    }
                }
                match item.scope {
                    ShortcutScope::Desktop | ShortcutScope::CommonDesktop => {
                        status.desktop_wrapped_count += 1;
                    }
                    ShortcutScope::Programs | ShortcutScope::CommonPrograms => {
                        status.programs_wrapped_count += 1;
                    }
                    ShortcutScope::Taskbar => status.taskbar_wrapped = true,
                }
            }
        }
        Err(err) => status.scan_error = Some(err),
    }
    if check_protocol {
        if let Some(proto_cmd) = reg_read_string(HKEY_CURRENT_USER, PROTOCOL_CMD_KEY, "") {
            status.protocol_wrapped = is_protocol_command_wrapped(&proto_cmd, &wrapper_exe);
        }
    }
    status.any_wrapped = status.russki_shortcut_present
        || status.desktop_wrapped_count > 0
        || status.programs_wrapped_count > 0
        || status.taskbar_wrapped
        || status.protocol_wrapped;
    status
}

fn migrate_old_backups(canonical_dir: &Path, target_dir: &Path) {
    let old_backups = canonical_dir.join("RusskiAuto").join("backups");
    let new_backups = target_dir.join("backups");
    if !old_backups.is_dir() {
        return;
    }
    let _ = fs::create_dir_all(&new_backups);
    if let Ok(entries) = fs::read_dir(&old_backups) {
        for ent in entries.flatten() {
            let dst = new_backups.join(ent.file_name());
            if !dst.exists() {
                let _ = fs::rename(ent.path(), dst);
            }
        }
    }
}

pub fn deploy_wrapper_binary(app_dir: &Path, source_exe: &Path) -> io::Result<PathBuf> {
    let canonical_dir = PathBuf::from(canonical_clean(app_dir));
    let target_dir = installed_dir(&canonical_dir);
    fs::create_dir_all(&target_dir)?;
    migrate_old_backups(&canonical_dir, &target_dir);

    let dest_exe = installed_exe_path(&canonical_dir);
    let src_clean = canonical_clean(source_exe);
    let dst_clean = canonical_clean(&dest_exe);
    if !win::eq_ordinal_icase(&src_clean, &dst_clean) {
        let id = win::next_unique_id();
        let tmp_exe = target_dir.join(format!("RusskiAuto.{id}.tmp"));
        struct RmGuard(PathBuf);
        impl Drop for RmGuard {
            fn drop(&mut self) {
                let _ = fs::remove_file(&self.0);
            }
        }
        let _tmp_guard = RmGuard(tmp_exe.clone());
        fs::copy(source_exe, &tmp_exe)?;

        let mut old_backup: Option<PathBuf> = None;
        if dest_exe.exists() {
            let old_exe = target_dir.join(format!("RusskiAuto.old.{id}"));
            fs::rename(&dest_exe, &old_exe)?;
            old_backup = Some(old_exe);
        }
        if let Err(err) = fs::rename(&tmp_exe, &dest_exe) {
            if let Some(ref old_exe) = old_backup {
                let _ = fs::rename(old_exe, &dest_exe);
            }
            return Err(err);
        }
        if let Some(ref old_exe) = old_backup {
            if fs::remove_file(old_exe).is_err() {
                let _ = win::schedule_delete_on_reboot(old_exe);
            }
        }
    }

    fs::write(config_path(&canonical_dir), canonical_clean(&canonical_dir).as_bytes())?;
    Ok(dest_exe)
}

/// Install safe reversible entry-point wrappers strictly in Start Menu and Desktop:
/// - Start Menu (`Programs`, recursive): replaces all existing matching shortcuts, or adds
///   `Russki Antigravity.lnk` (with Russki Antigravity icon) if none exist.
/// - Desktop (OneDrive-aware): replaces all existing matching shortcuts and adds
///   `Russki Antigravity.lnk` (with Russki Antigravity icon) if not already present.
/// Does NOT modify `antigravity://`, taskbar pins, or IFEO.
pub fn install_wrappers(app_dir: &Path, source_exe: &Path) -> Result<InstallReport, String> {
    let (user_desktop, user_appdata, roots) = system_shortcut_roots();
    let user_programs = roots
        .iter()
        .find(|r| r.scope == ShortcutScope::Programs)
        .map(|r| r.dir.clone())
        .or_else(|| {
            user_appdata
                .as_ref()
                .map(|a| a.join(r"Microsoft\Windows\Start Menu\Programs"))
        });
    install_wrappers_in_roots(
        app_dir,
        source_exe,
        user_desktop.as_deref(),
        user_programs.as_deref(),
        &roots,
        false,
        true,
    )
}

fn install_wrappers_in_roots(
    app_dir: &Path,
    source_exe: &Path,
    user_desktop: Option<&Path>,
    user_programs: Option<&Path>,
    roots: &[ShortcutRoot],
    touch_protocol: bool,
    notify_shell: bool,
) -> Result<InstallReport, String> {
    let canonical_dir = PathBuf::from(canonical_clean(app_dir));
    let real_exe = canonical_dir.join("Antigravity.exe");
    let expected_wrapper = installed_exe_path(&canonical_dir);
    let russki_lnk = user_desktop.map(|d| d.join(RUSSKI_SHORTCUT_NAME));
    let prog_russki_lnk = user_programs.map(|p| p.join(RUSSKI_SHORTCUT_NAME));

    let discovered = scan_shortcuts_batch(roots)
        .map_err(|e| format!("Не удалось просканировать ярлыки Antigravity: {e}"))?;
    let mut existing_targets: Vec<DiscoveredShortcut> = Vec::new();
    let mut russki_lnk_existing: Option<LnkInfo> = None;
    let mut prog_russki_existing: Option<LnkInfo> = None;
    let mut has_other_programs_match = false;

    for item in discovered {
        if let Some(ref rl) = russki_lnk {
            if win::eq_ordinal_icase(&canonical_clean(&item.path), &canonical_clean(rl)) {
                russki_lnk_existing = Some(item.info);
                continue;
            }
        }
        if let Some(ref pl) = prog_russki_lnk {
            if win::eq_ordinal_icase(&canonical_clean(&item.path), &canonical_clean(pl)) {
                prog_russki_existing = Some(item.info);
                continue;
            }
        }
        if !item.scope.write_on_install() {
            continue;
        }
        let is_real = target_matches_exe(&item.info.target, &real_exe);
        let is_wrap = target_matches_exe(&item.info.target, &expected_wrapper);
        if is_real || is_wrap {
            if matches!(item.scope, ShortcutScope::Programs | ShortcutScope::CommonPrograms) {
                has_other_programs_match = true;
            }
            existing_targets.push(item);
        }
    }

    let mut create_russki_mode: Option<&'static str> = None;
    let mut warnings: Vec<String> = Vec::new();
    if let Some(ref rl) = russki_lnk {
        if rl.is_file() {
            let info_opt = match russki_lnk_existing.clone() {
                Some(i) => Some(i),
                None => read_lnk_info(rl).ok().flatten(),
            };
            match info_opt {
                Some(ref info) if target_matches_exe(&info.target, &expected_wrapper) => {
                    create_russki_mode = Some("refresh");
                }
                Some(ref info) if target_matches_exe(&info.target, &real_exe) => {
                    existing_targets.push(DiscoveredShortcut {
                        scope: ShortcutScope::Desktop,
                        path: rl.clone(),
                        info: info.clone(),
                    });
                    create_russki_mode = Some("wrapped-existing");
                }
                _ => {
                    warnings.push(format!(
                        "На рабочем столе уже есть сторонний ярлык «{}» — он не был перезаписан.",
                        RUSSKI_SHORTCUT_NAME
                    ));
                }
            }
        } else {
            create_russki_mode = Some("create");
        }
    }

    // Start Menu: create Programs\Russki Antigravity.lnk ONLY if no other Start Menu Antigravity shortcut exists
    // (or refresh it if we already created it earlier).
    let mut create_prog_russki_mode: Option<&'static str> = None;
    if let Some(ref pl) = prog_russki_lnk {
        if pl.is_file() {
            let info_opt = match prog_russki_existing.clone() {
                Some(i) => Some(i),
                None => read_lnk_info(pl).ok().flatten(),
            };
            match info_opt {
                Some(ref info) if target_matches_exe(&info.target, &expected_wrapper) => {
                    create_prog_russki_mode = Some("refresh");
                }
                Some(ref info) if target_matches_exe(&info.target, &real_exe) => {
                    existing_targets.push(DiscoveredShortcut {
                        scope: ShortcutScope::Programs,
                        path: pl.clone(),
                        info: info.clone(),
                    });
                    create_prog_russki_mode = Some("wrapped-existing");
                }
                _ => {}
            }
        } else if !has_other_programs_match {
            create_prog_russki_mode = Some("create");
        }
    }

    let proto_candidate = if touch_protocol {
        reg_read_string(HKEY_CURRENT_USER, PROTOCOL_CMD_KEY, "").filter(|cmd| {
            cmdline_targets_exe(cmd, &real_exe) || cmdline_targets_exe(cmd, &expected_wrapper)
        })
    } else {
        None
    };

    if existing_targets.is_empty()
        && proto_candidate.is_none()
        && create_russki_mode.is_none()
        && create_prog_russki_mode.is_none()
    {
        return Err("Не удалось найти рабочий стол или меню «Пуск» для ярлыков.".to_owned());
    }

    let wrapper_exe = deploy_wrapper_binary(&canonical_dir, source_exe)
        .map_err(|e| format!("Не удалось скопировать лаунчер в папку Russki: {e}"))?;
    let bak_dir = launch_backup_dir(&canonical_dir);
    fs::create_dir_all(&bak_dir)
        .map_err(|e| format!("Не удалось создать папку резервных копий запуска: {e}"))?;

    let prev_manifest_bytes = fs::read(bak_dir.join(MANIFEST_FILE_NAME)).ok();
    let prev_created_bytes = fs::read(bak_dir.join(CREATED_MARKER_NAME)).ok();
    let mut manifest = read_manifest(&bak_dir);
    let mut created_backups: Vec<PathBuf> = Vec::new();
    let mut prev_shortcut_bytes: Vec<(PathBuf, Vec<u8>)> = Vec::new();
    let mut write_tasks: Vec<WriteTask> = Vec::new();
    let mut task_is_common: Vec<bool> = Vec::new();
    let mut task_is_russki_shortcut: Vec<bool> = Vec::new();
    let mut task_is_created_russki: Vec<bool> = Vec::new();
    let mut task_backup_info: Vec<Option<(String, PathBuf)>> = Vec::new();

    for item in existing_targets {
        let is_real = target_matches_exe(&item.info.target, &real_exe);
        let is_russki_item = create_russki_mode == Some("wrapped-existing")
            && russki_lnk
                .as_ref()
                .map(|r| win::eq_ordinal_icase(&canonical_clean(r), &canonical_clean(&item.path)))
                .unwrap_or(false);
        let Ok(prev_bytes) = fs::read(&item.path) else {
            if item.scope.is_common() {
                warnings.push(format!("Нет доступа к ярлыку {}.", item.path.display()));
                continue;
            }
            rollback_changes(
                &[],
                None,
                &created_backups,
                &[],
                prev_manifest_bytes.as_deref(),
                prev_created_bytes.as_deref(),
                &bak_dir,
            );
            return Err(format!("Не удалось прочитать ярлык {}.", item.path.display()));
        };

        let mut new_bak_entry = None;
        if is_real {
            let mut hash = shortcut_hash(&item.path);
            // Avoid theoretical hash collision against a different manifest entry.
            if let Some(existing_p) = manifest.get(&hash) {
                if !win::eq_ordinal_icase(&canonical_clean(existing_p), &canonical_clean(&item.path)) {
                    hash = win::next_unique_id();
                }
            }
            let bak_file = bak_dir.join(format!("lnk-{hash}.original"));
            if !bak_file.is_file() {
                if let Err(err) = fs::copy(&item.path, &bak_file) {
                    rollback_changes(
                        &[],
                        None,
                        &created_backups,
                        &[],
                        prev_manifest_bytes.as_deref(),
                        prev_created_bytes.as_deref(),
                        &bak_dir,
                    );
                    return Err(format!("Не удалось сохранить копию ярлыка {}: {err}", item.path.display()));
                }
                created_backups.push(bak_file);
                new_bak_entry = Some((hash, item.path.clone()));
            }
        }

        let clean_orig_args = if is_real {
            item.info.args.as_str()
        } else {
            strip_launch_prefix(&item.info.args).unwrap_or("")
        };
        let wrap_args = expected_launch_args(clean_orig_args);
        let (icon_path, icon_idx) = if is_russki_item {
            (win::strip_unc_prefix(&wrapper_exe), 0)
        } else {
            resolve_icon_location(&item.info.icon, &real_exe)
        };
        let work_dir = if !item.info.cwd.trim().is_empty() && Path::new(item.info.cwd.trim()).is_dir() {
            PathBuf::from(item.info.cwd.trim())
        } else {
            canonical_dir.clone()
        };

        prev_shortcut_bytes.push((item.path.clone(), prev_bytes));
        write_tasks.push(WriteTask {
            path: item.path,
            target: wrapper_exe.clone(),
            args: wrap_args,
            cwd: work_dir,
            icon_path,
            icon_idx,
            description: None,
        });
        task_is_common.push(item.scope.is_common());
        task_is_russki_shortcut.push(is_russki_item);
        task_is_created_russki.push(false);
        task_backup_info.push(new_bak_entry);
    }

    let mut russki_task_idx = None;
    if let (Some(rl), Some(mode)) = (&russki_lnk, create_russki_mode) {
        if mode == "create" || mode == "refresh" {
            let (args, cwd, desc) = if mode == "refresh" {
                if let Ok(b) = fs::read(rl) {
                    prev_shortcut_bytes.push((rl.clone(), b));
                }
                let prev_args = russki_lnk_existing
                    .as_ref()
                    .and_then(|i| strip_launch_prefix(&i.args))
                    .unwrap_or("");
                let prev_cwd = russki_lnk_existing
                    .as_ref()
                    .map(|i| i.cwd.trim())
                    .filter(|c| !c.is_empty() && Path::new(c).is_dir())
                    .map(PathBuf::from)
                    .unwrap_or_else(|| canonical_dir.clone());
                (expected_launch_args(prev_args), prev_cwd, None)
            } else {
                ("--launch".to_owned(), canonical_dir.clone(), Some(RUSSKI_SHORTCUT_DESC.to_owned()))
            };
            russki_task_idx = Some(write_tasks.len());
            write_tasks.push(WriteTask {
                path: rl.clone(),
                target: wrapper_exe.clone(),
                args,
                cwd,
                icon_path: win::strip_unc_prefix(&wrapper_exe),
                icon_idx: 0,
                description: desc,
            });
            task_is_common.push(false);
            task_is_russki_shortcut.push(true);
            task_is_created_russki.push(mode == "create");
            task_backup_info.push(None);
        }
    }

    if let (Some(pl), Some(mode)) = (&prog_russki_lnk, create_prog_russki_mode) {
        if mode == "create" || mode == "refresh" {
            let (args, cwd, desc) = if mode == "refresh" {
                if let Ok(b) = fs::read(pl) {
                    prev_shortcut_bytes.push((pl.clone(), b));
                }
                let prev_args = prog_russki_existing
                    .as_ref()
                    .and_then(|i| strip_launch_prefix(&i.args))
                    .unwrap_or("");
                let prev_cwd = prog_russki_existing
                    .as_ref()
                    .map(|i| i.cwd.trim())
                    .filter(|c| !c.is_empty() && Path::new(c).is_dir())
                    .map(PathBuf::from)
                    .unwrap_or_else(|| canonical_dir.clone());
                (expected_launch_args(prev_args), prev_cwd, None)
            } else {
                ("--launch".to_owned(), canonical_dir.clone(), Some(RUSSKI_SHORTCUT_DESC.to_owned()))
            };
            write_tasks.push(WriteTask {
                path: pl.clone(),
                target: wrapper_exe.clone(),
                args,
                cwd,
                icon_path: win::strip_unc_prefix(&wrapper_exe),
                icon_idx: 0,
                description: desc,
            });
            task_is_common.push(false);
            task_is_russki_shortcut.push(true);
            task_is_created_russki.push(mode == "create");
            task_backup_info.push(None);
        }
    }

    let statuses = match write_shortcuts_batch(&write_tasks) {
        Ok(s) => s,
        Err(err) => {
            // Restore any shortcut whose bytes changed before the batch failed (e.g. PS crash mid-loop).
            let dirty: Vec<(PathBuf, Vec<u8>)> = prev_shortcut_bytes
                .into_iter()
                .filter(|(p, orig)| fs::read(p).ok().as_deref() != Some(orig.as_slice()))
                .collect();
            let mut created_lnks = Vec::new();
            for (cand, mode) in [(&russki_lnk, create_russki_mode), (&prog_russki_lnk, create_prog_russki_mode)] {
                if mode == Some("create") {
                    if let Some(p) = cand.as_deref() {
                        let ours = read_lnk_info(p)
                            .ok()
                            .flatten()
                            .map(|i| target_matches_exe(&i.target, &wrapper_exe))
                            .unwrap_or(false);
                        if ours {
                            created_lnks.push(p);
                        }
                    }
                }
            }
            rollback_changes(
                &dirty,
                None,
                &created_backups,
                &created_lnks,
                prev_manifest_bytes.as_deref(),
                prev_created_bytes.as_deref(),
                &bak_dir,
            );
            return Err(err);
        }
    };

    let mut modified_existing: Vec<(PathBuf, Vec<u8>)> = Vec::new();
    let mut wrapped_shortcuts = 0usize;
    let mut skipped_admin_shortcuts = 0usize;
    let mut russki_created_now = false;
    let mut russki_created_paths: Vec<PathBuf> = Vec::new();
    let mut russki_path_out = None;
    let mut prev_map: HashMap<PathBuf, Vec<u8>> = prev_shortcut_bytes.into_iter().collect();
    let mut created_for_notify: Vec<PathBuf> = Vec::new();
    let mut updated_for_notify: Vec<PathBuf> = Vec::new();

    for (idx, st) in statuses.iter().enumerate() {
        let task = &write_tasks[idx];
        match st.as_str() {
            "OK" => {
                if let Some((hash, p)) = &task_backup_info[idx] {
                    manifest.insert(hash.clone(), p.clone());
                }
                if let Some(orig) = prev_map.remove(&task.path) {
                    modified_existing.push((task.path.clone(), orig));
                }
                if task_is_russki_shortcut[idx] {
                    if task_is_created_russki[idx] {
                        russki_created_now = true;
                        russki_created_paths.push(task.path.clone());
                        created_for_notify.push(task.path.clone());
                    } else {
                        updated_for_notify.push(task.path.clone());
                    }
                    if russki_path_out.is_none() {
                        russki_path_out = Some(task.path.clone());
                    }
                } else {
                    updated_for_notify.push(task.path.clone());
                    wrapped_shortcuts += 1;
                }
            }
            "DENIED" if task_is_common[idx] => {
                skipped_admin_shortcuts += 1;
                if let Some((hash, _)) = &task_backup_info[idx] {
                    let _ = fs::remove_file(bak_dir.join(format!("lnk-{hash}.original")));
                }
            }
            other => {
                let err_detail = other.strip_prefix("ERR:").unwrap_or(other);
                let created_refs: Vec<&Path> = russki_created_paths.iter().map(PathBuf::as_path).collect();
                rollback_changes(
                    &modified_existing,
                    None,
                    &created_backups,
                    &created_refs,
                    prev_manifest_bytes.as_deref(),
                    prev_created_bytes.as_deref(),
                    &bak_dir,
                );
                return Err(format!(
                    "Не удалось обновить ярлык {}: {err_detail}",
                    task.path.display()
                ));
            }
        }
    }
    let _ = russki_task_idx;

    if let Err(err) = write_manifest_atomic(&bak_dir, &manifest) {
        let created_refs: Vec<&Path> = russki_created_paths.iter().map(PathBuf::as_path).collect();
        rollback_changes(
            &modified_existing,
            None,
            &created_backups,
            &created_refs,
            prev_manifest_bytes.as_deref(),
            prev_created_bytes.as_deref(),
            &bak_dir,
        );
        return Err(format!("Не удалось сохранить список резервных копий ярлыков: {err}"));
    }

    if !russki_created_paths.is_empty() {
        let marker_path = bak_dir.join(CREATED_MARKER_NAME);
        let mut lines: Vec<String> = fs::read_to_string(&marker_path)
            .unwrap_or_default()
            .lines()
            .map(|l| l.trim_start_matches('\u{feff}').trim().to_owned())
            .filter(|l| !l.is_empty())
            .collect();
        for p in &russki_created_paths {
            let ps = win::strip_unc_prefix(p);
            if !lines.iter().any(|existing| win::eq_ordinal_icase(existing, &ps)) {
                lines.push(ps);
            }
        }
        let _ = fs::write(&marker_path, lines.join("\n").as_bytes());
    }

    let mut protocol_wrapped = false;
    if let Some(current_proto) = proto_candidate {
        let bak_file = bak_dir.join("protocol.original");
        if !bak_file.is_file() && !cmdline_targets_exe(&current_proto, &wrapper_exe) {
            if let Err(err) = fs::write(&bak_file, current_proto.as_bytes()) {
                let created_refs: Vec<&Path> = russki_created_paths.iter().map(PathBuf::as_path).collect();
                rollback_changes(
                    &modified_existing,
                    None,
                    &created_backups,
                    &created_refs,
                    prev_manifest_bytes.as_deref(),
                    prev_created_bytes.as_deref(),
                    &bak_dir,
                );
                return Err(format!("Не удалось сохранить копию протокола antigravity://: {err}"));
            }
            created_backups.push(bak_file);
        }
        let new_cmd = build_wrapped_protocol_command(&current_proto, &wrapper_exe);
        if let Err(err) = reg_write_sz(HKEY_CURRENT_USER, PROTOCOL_CMD_KEY, "", &new_cmd) {
            let created_refs: Vec<&Path> = russki_created_paths.iter().map(PathBuf::as_path).collect();
            rollback_changes(
                &modified_existing,
                Some(Some(current_proto)),
                &created_backups,
                &created_refs,
                prev_manifest_bytes.as_deref(),
                prev_created_bytes.as_deref(),
                &bak_dir,
            );
            return Err(format!("Не удалось обновить протокол antigravity://: {err}"));
        }
        protocol_wrapped = true;
    }

    if wrapped_shortcuts == 0 && !protocol_wrapped && russki_path_out.is_none() {
        return Err(if skipped_admin_shortcuts > 0 {
            "Все найденные ярлыки являются общими (для всех пользователей), а создать «Russki Antigravity» на рабочем столе не удалось. Запустите от имени администратора."
                .to_owned()
        } else {
            "Не удалось настроить ни одной точки входа автозапуска.".to_owned()
        });
    }

    if notify_shell {
        for p in &created_for_notify {
            win::notify_shell_create(p);
        }
        for p in &updated_for_notify {
            win::notify_shell_item(p);
        }
        if protocol_wrapped {
            win::notify_shell_assoc_changed();
        }
    }

    Ok(InstallReport {
        wrapped_shortcuts,
        protocol_wrapped,
        russki_shortcut_created: russki_created_now,
        russki_shortcut_path: russki_path_out,
        skipped_admin_shortcuts,
        warnings,
        wrapper_exe,
    })
}

fn rollback_changes(
    changed_shortcuts: &[(PathBuf, Vec<u8>)],
    prev_proto: Option<Option<String>>,
    created_backups: &[PathBuf],
    created_russki_lnks: &[&Path],
    prev_manifest_bytes: Option<&[u8]>,
    prev_created_bytes: Option<&[u8]>,
    bak_dir: &Path,
) {
    for (path, bytes) in changed_shortcuts {
        let _ = fs::write(path, bytes);
    }
    for rl in created_russki_lnks {
        let _ = fs::remove_file(rl);
    }
    if let Some(proto_opt) = prev_proto {
        match proto_opt {
            Some(old) => {
                let _ = reg_write_sz(HKEY_CURRENT_USER, PROTOCOL_CMD_KEY, "", &old);
            }
            None => {
                let _ = reg_delete_value(HKEY_CURRENT_USER, PROTOCOL_CMD_KEY, "");
            }
        }
    }
    for bak in created_backups {
        let _ = fs::remove_file(bak);
    }
    let mpath = bak_dir.join(MANIFEST_FILE_NAME);
    match prev_manifest_bytes {
        Some(b) => {
            let _ = fs::write(mpath, b);
        }
        None => {
            let _ = fs::remove_file(mpath);
        }
    }
    let cpath = bak_dir.join(CREATED_MARKER_NAME);
    match prev_created_bytes {
        Some(b) => {
            let _ = fs::write(cpath, b);
        }
        None => {
            let _ = fs::remove_file(cpath);
        }
    }
}

/// Restore all modified shortcuts, delete our created `Russki Antigravity.lnk`,
/// and restore `antigravity://` without touching `language_server.exe` or `app.asar`.
/// When `delete_launch_backups` is true, cleans obsolete `backups\launch\` entries after clean restore
/// so future user shortcut edits aren't overwritten by stale backups on reinstall.
pub fn restore_wrappers(app_dir: &Path, delete_launch_backups: bool) -> Result<RestoreReport, String> {
    let (user_desktop, user_appdata, roots) = system_shortcut_roots();
    restore_wrappers_in_roots(
        app_dir,
        delete_launch_backups,
        user_desktop.as_deref(),
        user_appdata.as_deref(),
        &roots,
        true,
    )
}

fn restore_wrappers_in_roots(
    app_dir: &Path,
    delete_launch_backups: bool,
    user_desktop: Option<&Path>,
    user_appdata: Option<&Path>,
    roots: &[ShortcutRoot],
    touch_protocol: bool,
) -> Result<RestoreReport, String> {
    let canonical_dir = PathBuf::from(canonical_clean(app_dir));
    let real_exe = canonical_dir.join("Antigravity.exe");
    let wrapper_exe = installed_exe_path(&canonical_dir);
    let bak_dir = launch_backup_dir(&canonical_dir);
    let mut restored_shortcuts = 0usize;
    let mut removed_russki_shortcut = false;
    let mut protocol_restored = false;
    let mut warnings = Vec::new();
    let mut restored_paths: HashSet<String> = HashSet::new();
    let mut updated_for_notify: Vec<PathBuf> = Vec::new();
    let mut deleted_for_notify: Vec<PathBuf> = Vec::new();

    // Pre-scan all roots so we only restore shortcuts that STILL exist and point to our wrapper.
    let scanned_map: HashMap<String, DiscoveredShortcut> = match scan_shortcuts_batch(roots) {
        Ok(list) => list
            .into_iter()
            .map(|i| (canonical_clean(&i.path).to_lowercase(), i))
            .collect(),
        Err(err) => {
            warnings.push(format!("Не удалось просканировать часть ярлыков: {err}"));
            HashMap::new()
        }
    };

    // 1. Restore dynamically recorded shortcuts from shortcuts.manifest (skip deleted/repointed shortcuts).
    let mut manifest = read_manifest(&bak_dir);
    let manifest_paths_lower: HashSet<String> = manifest
        .values()
        .map(|p| canonical_clean(p).to_lowercase())
        .collect();
    let keys: Vec<String> = manifest.keys().cloned().collect();
    for hash in keys {
        let orig_path = manifest[&hash].clone();
        let orig_key = canonical_clean(&orig_path).to_lowercase();
        let bak_file = bak_dir.join(format!("lnk-{hash}.original"));
        if !bak_file.is_file() {
            if delete_launch_backups {
                manifest.remove(&hash);
            }
            continue;
        }
        // Do not resurrect manually deleted shortcuts or overwrite shortcuts repointed by the user.
        if !orig_path.is_file() {
            if delete_launch_backups {
                let _ = fs::remove_file(&bak_file);
                manifest.remove(&hash);
            }
            continue;
        }
        let still_ours = scanned_map
            .get(&orig_key)
            .map(|i| target_matches_exe(&i.info.target, &wrapper_exe))
            .or_else(|| {
                read_lnk_info(&orig_path)
                    .ok()
                    .flatten()
                    .map(|i| target_matches_exe(&i.target, &wrapper_exe))
            })
            .unwrap_or(false);
        if !still_ours {
            if delete_launch_backups {
                let _ = fs::remove_file(&bak_file);
                manifest.remove(&hash);
            }
            continue;
        }
        if let Err(err) = fs::copy(&bak_file, &orig_path) {
            warnings.push(format!("Ярлык {}: {err}", orig_path.display()));
            continue;
        }
        restored_paths.insert(orig_key);
        updated_for_notify.push(orig_path);
        if delete_launch_backups {
            let _ = fs::remove_file(&bak_file);
            manifest.remove(&hash);
        }
        restored_shortcuts += 1;
    }
    if delete_launch_backups {
        let _ = write_manifest_atomic(&bak_dir, &manifest);
    }

    // 2. Legacy fixed backup names from earlier builds.
    let mut legacy_targets: Vec<(&str, Option<PathBuf>)> = vec![(
        "desktop",
        user_desktop.map(|d| d.join("Antigravity.lnk")),
    )];
    if let Some(appdata) = user_appdata {
        legacy_targets.push((
            "programs",
            Some(appdata.join(r"Microsoft\Windows\Start Menu\Programs\Antigravity.lnk")),
        ));
        legacy_targets.push((
            "taskbar",
            Some(appdata.join(r"Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar\Antigravity.lnk")),
        ));
    }
    for (id, dst_opt) in legacy_targets {
        let bak_file = bak_dir.join(format!("{id}.lnk.original"));
        if !bak_file.is_file() {
            continue;
        }
        let Some(dst) = dst_opt else { continue };
        let key = canonical_clean(&dst).to_lowercase();
        if restored_paths.contains(&key) || !dst.is_file() {
            if delete_launch_backups {
                let _ = fs::remove_file(&bak_file);
            }
            continue;
        }
        let still_ours = scanned_map
            .get(&key)
            .map(|i| target_matches_exe(&i.info.target, &wrapper_exe))
            .or_else(|| {
                read_lnk_info(&dst)
                    .ok()
                    .flatten()
                    .map(|i| target_matches_exe(&i.target, &wrapper_exe))
            })
            .unwrap_or(false);
        if !still_ours {
            if delete_launch_backups {
                let _ = fs::remove_file(&bak_file);
            }
            continue;
        }
        if let Err(err) = fs::copy(&bak_file, &dst) {
            warnings.push(format!("Ярлык {}: {err}", dst.display()));
            continue;
        }
        restored_paths.insert(key);
        updated_for_notify.push(dst);
        if delete_launch_backups {
            let _ = fs::remove_file(&bak_file);
        }
        restored_shortcuts += 1;
    }

    // 3. Remove dedicated Russki Antigravity.lnk shortcut(s) we created (Desktop and/or Start Menu).
    let marker = bak_dir.join(CREATED_MARKER_NAME);
    let created_paths: Vec<PathBuf> = fs::read_to_string(&marker)
        .unwrap_or_default()
        .lines()
        .map(|s| PathBuf::from(s.trim_start_matches('\u{feff}').trim()))
        .filter(|p| p.is_absolute())
        .collect();
    if !created_paths.is_empty() {
        for created_lnk in &created_paths {
            if created_lnk.is_file() {
                let still_ours = read_lnk_info(created_lnk)
                    .ok()
                    .flatten()
                    .map(|i| target_matches_exe(&i.target, &wrapper_exe))
                    .unwrap_or(false);
                if still_ours {
                    if let Err(err) = fs::remove_file(created_lnk) {
                        warnings.push(format!("Ярлык {}: {err}", created_lnk.display()));
                    } else {
                        restored_paths.insert(canonical_clean(created_lnk).to_lowercase());
                        deleted_for_notify.push(created_lnk.clone());
                        removed_russki_shortcut = true;
                    }
                }
            }
        }
        if delete_launch_backups && warnings.is_empty() {
            let _ = fs::remove_file(&marker);
        }
    }

    // 4. Fallback: repoint any remaining shortcut still targeting our wrapper directly back to Antigravity.exe.
    let mut fallback_tasks = Vec::new();
    for (key, item) in scanned_map {
        if restored_paths.contains(&key) {
            continue;
        }
        if !target_matches_exe(&item.info.target, &wrapper_exe) {
            continue;
        }
        // Only remove RUSSKI_SHORTCUT_NAME if it was NOT a pre-existing user shortcut recorded in manifest.
        let is_russki_name = item
            .path
            .file_name()
            .map(|n| win::eq_ordinal_icase(&n.to_string_lossy(), RUSSKI_SHORTCUT_NAME))
            .unwrap_or(false);
        if is_russki_name && !manifest_paths_lower.contains(&key) {
            if let Err(err) = fs::remove_file(&item.path) {
                warnings.push(format!("Ярлык {}: {err}", item.path.display()));
            } else {
                deleted_for_notify.push(item.path);
                removed_russki_shortcut = true;
            }
            continue;
        }
        let clean_args = strip_launch_prefix(&item.info.args).unwrap_or("");
        let (icon_path, icon_idx) = resolve_icon_location(&item.info.icon, &real_exe);
        let work_dir = if !item.info.cwd.trim().is_empty() && Path::new(item.info.cwd.trim()).is_dir() {
            PathBuf::from(item.info.cwd.trim())
        } else {
            canonical_dir.clone()
        };
        fallback_tasks.push(WriteTask {
            path: item.path,
            target: real_exe.clone(),
            args: clean_args.to_owned(),
            cwd: work_dir,
            icon_path,
            icon_idx,
            description: None,
        });
    }
    if !fallback_tasks.is_empty() {
        match write_shortcuts_batch(&fallback_tasks) {
            Ok(statuses) => {
                for (task, st) in fallback_tasks.into_iter().zip(statuses) {
                    if st == "OK" {
                        updated_for_notify.push(task.path);
                        restored_shortcuts += 1;
                    } else if st == "DENIED" {
                        warnings.push(format!("Нет прав восстановить ярлык {}.", task.path.display()));
                    } else {
                        warnings.push(format!(
                            "Ярлык {}: {}",
                            task.path.display(),
                            st.strip_prefix("ERR:").unwrap_or(&st)
                        ));
                    }
                }
            }
            Err(err) => warnings.push(err),
        }
    }

    // 5. Restore antigravity:// protocol handler.
    if touch_protocol {
        let proto_bak = bak_dir.join("protocol.original");
        if proto_bak.is_file() {
            let saved = fs::read_to_string(&proto_bak).unwrap_or_default();
            let res = if saved.trim() == "<ABSENT>" {
                reg_delete_value(HKEY_CURRENT_USER, PROTOCOL_CMD_KEY, "")
            } else if !saved.is_empty() {
                reg_write_sz(HKEY_CURRENT_USER, PROTOCOL_CMD_KEY, "", &saved)
            } else {
                Ok(())
            };
            match res {
                Ok(()) => {
                    protocol_restored = true;
                    if delete_launch_backups {
                        let _ = fs::remove_file(&proto_bak);
                    }
                }
                Err(err) => warnings.push(format!("Протокол antigravity://: {err}")),
            }
        } else if let Some(current_proto) = reg_read_string(HKEY_CURRENT_USER, PROTOCOL_CMD_KEY, "") {
            if cmdline_targets_exe(&current_proto, &wrapper_exe) {
                let tail = extract_protocol_tail(&current_proto);
                let direct_proto = if tail.is_empty() {
                    format!("{} \"%1\"", win::quote_win_arg(&win::strip_unc_prefix(&real_exe)))
                } else {
                    format!("{} {tail}", win::quote_win_arg(&win::strip_unc_prefix(&real_exe)))
                };
                match reg_write_sz(HKEY_CURRENT_USER, PROTOCOL_CMD_KEY, "", &direct_proto) {
                    Ok(()) => protocol_restored = true,
                    Err(err) => warnings.push(format!("Протокол antigravity://: {err}")),
                }
            }
        }

        for p in &deleted_for_notify {
            win::notify_shell_delete(p);
        }
        for p in &updated_for_notify {
            win::notify_shell_item(p);
        }
        if protocol_restored {
            win::notify_shell_assoc_changed();
        }
    }

    if delete_launch_backups && warnings.is_empty() {
        let _ = fs::remove_dir(&bak_dir);
    }

    Ok(RestoreReport {
        restored_shortcuts,
        removed_russki_shortcut,
        protocol_restored,
        warnings,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strip_launch_prefix_enforces_boundary_and_unicode_safety() {
        assert_eq!(strip_launch_prefix("--launch"), Some(""));
        assert_eq!(strip_launch_prefix("--LAUNCH   --foo"), Some("--foo"));
        assert_eq!(strip_launch_prefix("--launch-minimized"), None);
        assert_eq!(strip_launch_prefix("--other"), None);
        assert_eq!(strip_launch_prefix("aПривет!"), None);
        assert_eq!(strip_launch_prefix("Привет мир"), None);
    }

    #[test]
    fn extract_protocol_tail_handles_even_trailing_backslashes() {
        assert_eq!(
            extract_protocol_tail(r#""C:\Dir\\" --open-url -- "%1""#),
            r#"--open-url -- "%1""#
        );
    }

    #[test]
    fn is_protocol_command_wrapped_detects_launch_flag_without_double_strip() {
        let wrap = Path::new(r"C:\Apps\Antigravity Russki\RusskiAuto.exe");
        assert!(is_protocol_command_wrapped(
            r#""C:\Apps\Antigravity Russki\RusskiAuto.exe" --launch "%1""#,
            wrap
        ));
        assert!(is_protocol_command_wrapped(
            r#""C:\Apps\Antigravity Russki\RusskiAuto.exe" --launch --open-url -- "%1""#,
            wrap
        ));
        assert!(!is_protocol_command_wrapped(
            r#""C:\Apps\Antigravity Russki\RusskiAuto.exe" "%1""#,
            wrap
        ));
        assert!(!is_protocol_command_wrapped(
            r#""C:\Apps\Antigravity\Antigravity.exe" "%1""#,
            wrap
        ));
    }

    #[test]
    fn resolve_icon_location_handles_commas_and_bare_index() {
        let real = Path::new(r"C:\Apps\Antigravity\Antigravity.exe");
        assert_eq!(resolve_icon_location(",0", real), (r"C:\Apps\Antigravity\Antigravity.exe".to_owned(), 0));
        assert_eq!(resolve_icon_location("", real), (r"C:\Apps\Antigravity\Antigravity.exe".to_owned(), 0));
        assert_eq!(
            resolve_icon_location(r"C:\Users\Doe, John\Antigravity Russki\RusskiAuto.exe,0", real),
            (r"C:\Apps\Antigravity\Antigravity.exe".to_owned(), 0)
        );
        assert_eq!(
            resolve_icon_location(r"C:\Users\Doe, John\custom.ico,2", real),
            (r"C:\Users\Doe, John\custom.ico".to_owned(), 2)
        );
    }

    #[test]
    fn build_wrapped_protocol_command_preserves_extra_flags() {
        let wrap = Path::new(r"C:\Apps\Antigravity Russki\RusskiAuto.exe");
        assert_eq!(
            build_wrapped_protocol_command(
                r#""C:\Apps\Antigravity\Antigravity.exe" --open-url -- "%1""#,
                wrap
            ),
            r#""C:\Apps\Antigravity Russki\RusskiAuto.exe" --launch --open-url -- "%1""#
        );
        assert_eq!(
            build_wrapped_protocol_command(
                r#""C:\Apps\Antigravity Russki\RusskiAuto.exe" --launch --open-url -- "%1""#,
                wrap
            ),
            r#""C:\Apps\Antigravity Russki\RusskiAuto.exe" --launch --open-url -- "%1""#
        );
    }

    #[test]
    fn b64_roundtrip_and_strict_padding() {
        assert_eq!(decode_b64_utf8(""), Some(String::new()));
        let sample = r"C:\Users\Андрей\OneDrive\Рабочий стол\Ярлык (1).lnk";
        assert_eq!(decode_b64_utf8(&encode_b64_utf8(sample)), Some(sample.to_owned()));
        assert_eq!(decode_b64_utf8("AA=A"), None);
        assert_eq!(decode_b64_utf8("AAAA=AAA"), None);
    }

    #[test]
    fn lnk_roundtrip_native_unicode_cyrillic_and_spaces() {
        let tmp = tempfile::tempdir().unwrap();
        let lnk = tmp.path().join("Ярлык Antigravity (日本語).lnk");
        let target = tmp.path().join("Antigravity.exe");
        let cwd = tmp.path().join("Папка С Пробелами, И Запятой");
        fs::write(&target, b"MZ").unwrap();
        fs::create_dir_all(&cwd).unwrap();
        let icon = format!("{},0", win::strip_unc_prefix(&target));
        write_lnk_fields(&lnk, &target, "--launch --flag=\"a b\"", &cwd, &icon).unwrap();
        let info = read_lnk_info(&lnk).unwrap().unwrap();
        assert!(win::eq_ordinal_icase(&info.target, &win::strip_unc_prefix(&target)));
        assert_eq!(info.args, "--launch --flag=\"a b\"");
        assert!(win::eq_ordinal_icase(&info.cwd, &win::strip_unc_prefix(&cwd)));
    }

    #[test]
    fn universal_install_reinstall_and_restore_nested_and_portable() {
        let tmp = tempfile::tempdir().unwrap();
        let app = tmp.path().join("Antigravity");
        let desk = tmp.path().join("OneDrive Рабочий стол");
        let programs = tmp.path().join("Пуск Программы");
        let sub_prog = programs.join("Google");
        let fake_src = tmp.path().join("installer-src.exe");
        fs::create_dir_all(&app).unwrap();
        fs::create_dir_all(&desk).unwrap();
        fs::create_dir_all(&sub_prog).unwrap();
        let real_exe = app.join("Antigravity.exe");
        fs::write(&real_exe, b"MZ_REAL").unwrap();
        fs::write(&fake_src, b"MZ_WRAPPER").unwrap();

        let desk_lnk = desk.join("Мой Антигравити.lnk");
        let prog_lnk1 = programs.join("Antigravity.lnk");
        let prog_lnk2 = sub_prog.join("Antigravity.lnk");
        let other_lnk = desk.join("Other App.lnk");
        let other_exe = tmp.path().join("other.exe");
        fs::write(&other_exe, b"MZ_OTHER").unwrap();
        let real_icon = format!("{},0", win::strip_unc_prefix(&real_exe));
        write_lnk_fields(&desk_lnk, &real_exe, "--new-window", &app, &real_icon).unwrap();
        write_lnk_fields(&prog_lnk1, &real_exe, "", &app, &real_icon).unwrap();
        write_lnk_fields(&prog_lnk2, &real_exe, "--flag", &app, &real_icon).unwrap();
        write_lnk_fields(
            &other_lnk,
            &other_exe,
            "",
            tmp.path(),
            &format!("{},0", win::strip_unc_prefix(&other_exe)),
        )
        .unwrap();

        let orig_desk = fs::read(&desk_lnk).unwrap();
        let orig_prog1 = fs::read(&prog_lnk1).unwrap();
        let _orig_prog2 = fs::read(&prog_lnk2).unwrap();
        let orig_other = fs::read(&other_lnk).unwrap();

        let roots = vec![
            ShortcutRoot { scope: ShortcutScope::Desktop, dir: desk.clone(), recursive: false },
            ShortcutRoot { scope: ShortcutScope::Programs, dir: programs.clone(), recursive: true },
        ];

        // Install #1
        let r1 = install_wrappers_in_roots(&app, &fake_src, Some(&desk), Some(&programs), &roots, false, false).unwrap();
        assert_eq!(r1.wrapped_shortcuts, 3);
        assert!(r1.russki_shortcut_created);
        assert!(!programs.join(RUSSKI_SHORTCUT_NAME).exists()); // not duplicated since Start Menu already had shortcuts
        let russki_lnk = desk.join(RUSSKI_SHORTCUT_NAME);
        assert!(russki_lnk.is_file());
        let ri = read_lnk_info(&russki_lnk).unwrap().unwrap();
        assert!(win::eq_ordinal_icase(&ri.target, &win::strip_unc_prefix(&r1.wrapper_exe)));
        assert_eq!(ri.args, "--launch");
        assert!(win::eq_ordinal_icase(
            &ri.icon,
            &format!("{},0", win::strip_unc_prefix(&r1.wrapper_exe))
        ));
        assert_eq!(fs::read(&other_lnk).unwrap(), orig_other);

        // Status
        let st = inspect_launch_status_in_roots(&app, Some(&desk), &roots, false);
        assert!(st.any_wrapped);
        assert!(st.russki_shortcut_present);
        assert!(st.scan_error.is_none());
        assert_eq!(st.desktop_wrapped_count, 1);
        assert_eq!(st.programs_wrapped_count, 2);

        // Reinstall #2 is idempotent and preserves backups
        let r2 = install_wrappers_in_roots(&app, &fake_src, Some(&desk), Some(&programs), &roots, false, false).unwrap();
        assert_eq!(r2.wrapped_shortcuts, 3);
        assert!(!r2.russki_shortcut_created);

        // Manually deleted shortcut must NOT be resurrected on restore
        fs::remove_file(&prog_lnk2).unwrap();

        let rr = restore_wrappers_in_roots(&app, true, Some(&desk), None, &roots, false).unwrap();
        assert_eq!(rr.restored_shortcuts, 2);
        assert!(rr.removed_russki_shortcut);
        assert!(rr.warnings.is_empty());
        assert!(!russki_lnk.exists());
        assert!(!prog_lnk2.exists());
        assert_eq!(fs::read(&desk_lnk).unwrap(), orig_desk);
        assert_eq!(fs::read(&prog_lnk1).unwrap(), orig_prog1);
        assert_eq!(fs::read(&other_lnk).unwrap(), orig_other);

        // Portable install with zero existing shortcuts creates Russki Antigravity.lnk on BOTH Desktop and Start Menu!
        let empty_desk = tmp.path().join("Empty Desktop");
        let empty_prog = tmp.path().join("Empty Start Menu");
        fs::create_dir_all(&empty_desk).unwrap();
        fs::create_dir_all(&empty_prog).unwrap();
        let empty_roots = vec![
            ShortcutRoot { scope: ShortcutScope::Desktop, dir: empty_desk.clone(), recursive: false },
            ShortcutRoot { scope: ShortcutScope::Programs, dir: empty_prog.clone(), recursive: true },
        ];
        let rp = install_wrappers_in_roots(&app, &fake_src, Some(&empty_desk), Some(&empty_prog), &empty_roots, false, false).unwrap();
        assert_eq!(rp.wrapped_shortcuts, 0);
        assert!(rp.russki_shortcut_created);
        assert!(empty_desk.join(RUSSKI_SHORTCUT_NAME).is_file());
        assert!(empty_prog.join(RUSSKI_SHORTCUT_NAME).is_file());
        let rrp = restore_wrappers_in_roots(&app, true, Some(&empty_desk), None, &empty_roots, false).unwrap();
        assert!(rrp.removed_russki_shortcut);
        assert!(!empty_desk.join(RUSSKI_SHORTCUT_NAME).exists());
        assert!(!empty_prog.join(RUSSKI_SHORTCUT_NAME).exists());
    }
}
