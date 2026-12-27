use std::env;
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io;
use std::os::windows::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use windows_sys::Win32::Foundation::{
    CloseHandle, ERROR_ACCESS_DENIED, ERROR_CANCELLED, HANDLE, HWND, LPARAM, LocalFree,
    STILL_ACTIVE, WAIT_ABANDONED, WAIT_OBJECT_0, WAIT_TIMEOUT,
};
use windows_sys::Win32::Storage::FileSystem::{
    GetDiskFreeSpaceExW, MOVEFILE_DELAY_UNTIL_REBOOT, MoveFileExW,
};
use windows_sys::Win32::System::Diagnostics::ToolHelp::{
    CreateToolhelp32Snapshot, PROCESSENTRY32W, Process32FirstW, Process32NextW, TH32CS_SNAPPROCESS,
};
use windows_sys::Win32::System::Environment::{ExpandEnvironmentStringsW, GetCommandLineW};
use windows_sys::Win32::System::Threading::{
    CreateMutexW, CreateProcessW, GetCurrentProcessId, GetExitCodeProcess, GetStartupInfoW,
    INFINITE, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_SYNCHRONIZE,
    PROCESS_TERMINATE, QueryFullProcessImageNameW, ReleaseMutex, STARTUPINFOW, TerminateProcess,
    WaitForSingleObject,
};
use windows_sys::Win32::UI::Shell::{
    CommandLineToArgvW, IsUserAnAdmin, SEE_MASK_NOCLOSEPROCESS, SHELLEXECUTEINFOW,
    ShellExecuteExW,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    EnumWindows, GetWindowThreadProcessId, MB_ICONERROR, MessageBoxW, PostMessageW, SW_HIDE,
    WM_CLOSE,
};

#[link(name = "ntdll")]
unsafe extern "system" {
    fn RtlGetCompressionWorkSpaceSize(
        compression_format_and_engine: u16,
        compress_buffer_work_space_size: *mut u32,
        compress_fragment_work_space_size: *mut u32,
    ) -> i32;
    fn RtlDecompressBufferEx(
        compression_format: u16,
        uncompressed_buffer: *mut u8,
        uncompressed_buffer_size: u32,
        compressed_buffer: *const u8,
        compressed_buffer_size: u32,
        final_uncompressed_size: *mut u32,
        work_space: *mut u8,
    ) -> i32;
}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn CompareStringOrdinal(
        lp_string1: *const u16,
        cch_count1: i32,
        lp_string2: *const u16,
        cch_count2: i32,
        b_ignore_case: i32,
    ) -> i32;
    fn GetTickCount64() -> u64;
    fn FindResourceW(hmodule: *mut core::ffi::c_void, lp_name: *const u16, lp_type: *const u16) -> *mut core::ffi::c_void;
    fn LoadResource(hmodule: *mut core::ffi::c_void, hres_info: *mut core::ffi::c_void) -> *mut core::ffi::c_void;
    fn LockResource(hres_data: *mut core::ffi::c_void) -> *const u8;
    fn SizeofResource(hmodule: *mut core::ffi::c_void, hres_info: *mut core::ffi::c_void) -> u32;
}

#[link(name = "version")]
unsafe extern "system" {
    fn GetFileVersionInfoSizeW(lptstr_filename: *const u16, lpdw_handle: *mut u32) -> u32;
    fn GetFileVersionInfoW(
        lptstr_filename: *const u16,
        dw_handle: u32,
        dw_len: u32,
        lp_data: *mut u8,
    ) -> i32;
    fn VerQueryValueW(
        p_block: *const u8,
        lp_sub_block: *const u16,
        lplp_buffer: *mut *const u8,
        pu_len: *mut u32,
    ) -> i32;
}

#[link(name = "shell32")]
unsafe extern "system" {
    fn SHChangeNotify(
        w_event_id: i32,
        u_flags: u32,
        dw_item1: *const core::ffi::c_void,
        dw_item2: *const core::ffi::c_void,
    );
}

#[link(name = "bcrypt")]
unsafe extern "system" {
    fn BCryptOpenAlgorithmProvider(
        ph_algorithm: *mut *mut core::ffi::c_void,
        psz_alg_id: *const u16,
        psz_implementation: *const u16,
        dw_flags: u32,
    ) -> i32;
    fn BCryptCloseAlgorithmProvider(h_algorithm: *mut core::ffi::c_void, dw_flags: u32) -> i32;
    fn BCryptHash(
        h_algorithm: *mut core::ffi::c_void,
        pb_secret: *const u8,
        cb_secret: u32,
        pb_input: *const u8,
        cb_input: u32,
        pb_output: *mut u8,
        cb_output: u32,
    ) -> i32;
    fn BCryptCreateHash(
        h_algorithm: *mut core::ffi::c_void,
        ph_hash: *mut *mut core::ffi::c_void,
        pb_hash_object: *mut u8,
        cb_hash_object: u32,
        pb_secret: *const u8,
        cb_secret: u32,
        dw_flags: u32,
    ) -> i32;
    fn BCryptHashData(
        h_hash: *mut core::ffi::c_void,
        pb_input: *const u8,
        cb_input: u32,
        dw_flags: u32,
    ) -> i32;
    fn BCryptFinishHash(
        h_hash: *mut core::ffi::c_void,
        pb_output: *mut u8,
        cb_output: u32,
        dw_flags: u32,
    ) -> i32;
    fn BCryptDestroyHash(h_hash: *mut core::ffi::c_void) -> i32;
}

#[repr(C)]
struct VsFixedFileInfo {
    dw_signature: u32,
    dw_struc_version: u32,
    dw_file_version_ms: u32,
    dw_file_version_ls: u32,
    dw_product_version_ms: u32,
    dw_product_version_ls: u32,
}

static TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

pub fn to_wide(s: &OsStr) -> Vec<u16> {
    s.encode_wide().chain(Some(0)).collect()
}

pub fn str_to_wide(s: &str) -> Vec<u16> {
    to_wide(OsStr::new(s))
}

pub fn tick_count_u64() -> u64 {
    unsafe { GetTickCount64() }
}

pub fn next_unique_id() -> String {
    let pid = unsafe { GetCurrentProcessId() };
    let tick = tick_count_u64();
    let seq = TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
    format!("{pid}-{tick:x}-{seq}")
}

/// SHA-256 hex digest using Windows CNG (`bcrypt.dll`), zero crate overhead.
pub fn sha256_hex(data: &[u8]) -> Option<String> {
    let alg_name = str_to_wide("SHA256");
    let mut alg: *mut core::ffi::c_void = null_mut();
    let mut digest = [0u8; 32];
    unsafe {
        if BCryptOpenAlgorithmProvider(&mut alg, alg_name.as_ptr(), null(), 0) != 0 || alg.is_null()
        {
            return None;
        }
        let st = BCryptHash(
            alg,
            null(),
            0,
            data.as_ptr(),
            data.len() as u32,
            digest.as_mut_ptr(),
            digest.len() as u32,
        );
        BCryptCloseAlgorithmProvider(alg, 0);
        if st != 0 {
            return None;
        }
    }
    let mut out = String::with_capacity(64);
    for b in digest {
        use std::fmt::Write;
        let _ = write!(&mut out, "{b:02x}");
    }
    Some(out)
}

/// Streaming SHA-256 hex digest over a file using Windows CNG (4 MB buffer, zero full-file RAM spike).
pub fn sha256_file_stream(path: &Path) -> Option<String> {
    use std::io::Read;
    let mut file = fs::File::open(path).ok()?;
    let alg_name = str_to_wide("SHA256");
    let mut alg: *mut core::ffi::c_void = null_mut();
    let mut hash: *mut core::ffi::c_void = null_mut();
    let mut digest = [0u8; 32];
    unsafe {
        if BCryptOpenAlgorithmProvider(&mut alg, alg_name.as_ptr(), null(), 0) != 0 || alg.is_null()
        {
            return None;
        }
        if BCryptCreateHash(alg, &mut hash, null_mut(), 0, null(), 0, 0) != 0 || hash.is_null() {
            BCryptCloseAlgorithmProvider(alg, 0);
            return None;
        }
        let mut buf = vec![0u8; 4 * 1024 * 1024];
        let ok = loop {
            match file.read(&mut buf) {
                Ok(0) => break true,
                Ok(n) => {
                    if BCryptHashData(hash, buf.as_ptr(), n as u32, 0) != 0 {
                        break false;
                    }
                }
                Err(_) => break false,
            }
        };
        let fin_ok = ok && BCryptFinishHash(hash, digest.as_mut_ptr(), digest.len() as u32, 0) == 0;
        BCryptDestroyHash(hash);
        BCryptCloseAlgorithmProvider(alg, 0);
        if !fin_ok {
            return None;
        }
    }
    let mut out = String::with_capacity(64);
    for b in digest {
        use std::fmt::Write;
        let _ = write!(&mut out, "{b:02x}");
    }
    Some(out)
}
pub fn eq_ordinal_icase(a: &str, b: &str) -> bool {
    let aw: Vec<u16> = a.encode_utf16().collect();
    let bw: Vec<u16> = b.encode_utf16().collect();
    if aw.len() != bw.len() {
        return false;
    }
    if aw.is_empty() {
        return true;
    }
    unsafe {
        CompareStringOrdinal(
            aw.as_ptr(),
            aw.len() as i32,
            bw.as_ptr(),
            bw.len() as i32,
            1,
        ) == 2 // CSTR_EQUAL
    }
}

/// Strip `\\?\` / `\\?\UNC\` safely while keeping trailing `\` on drive roots (`C:\`).
pub fn strip_unc_prefix(path: &Path) -> String {
    let s = path.to_string_lossy();
    let clean = if let Some(rest) = s.strip_prefix(r"\\?\UNC\") {
        format!(r"\\{rest}")
    } else if let Some(rest) = s.strip_prefix(r"\\?\") {
        rest.to_owned()
    } else {
        s.into_owned()
    };
    let trimmed = clean.trim_end_matches('\\');
    let bytes = trimmed.as_bytes();
    if bytes.len() == 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
        return format!("{trimmed}\\");
    }
    trimmed.to_owned()
}

/// Quote one argument following MSVC / `CommandLineToArgvW` backslash rules.
pub fn quote_win_arg(arg: &str) -> String {
    if !arg.is_empty() && !arg.chars().any(|c| matches!(c, ' ' | '\t' | '\n' | '\r' | '"')) {
        return arg.to_owned();
    }
    let mut out = String::with_capacity(arg.len() + 2);
    out.push('"');
    let mut backslashes = 0usize;
    for ch in arg.chars() {
        if ch == '\\' {
            backslashes += 1;
        } else if ch == '"' {
            for _ in 0..(backslashes * 2 + 1) {
                out.push('\\');
            }
            out.push('"');
            backslashes = 0;
        } else {
            for _ in 0..backslashes {
                out.push('\\');
            }
            out.push(ch);
            backslashes = 0;
        }
    }
    for _ in 0..(backslashes * 2) {
        out.push('\\');
    }
    out.push('"');
    out
}

pub fn raw_command_line_wide() -> Vec<u16> {
    unsafe {
        let ptr = GetCommandLineW();
        if ptr.is_null() {
            return vec![0];
        }
        let mut len = 0usize;
        while *ptr.add(len) != 0 {
            len += 1;
        }
        std::slice::from_raw_parts(ptr, len + 1).to_vec()
    }
}

/// Advance past one Windows CRT command-line token respecting backslash-quote rules.
pub(crate) fn scan_win_token(slice: &[u16], mut i: usize) -> (usize, usize, String) {
    let n = slice.len();
    while i < n && (slice[i] == b' ' as u16 || slice[i] == b'\t' as u16) {
        i += 1;
    }
    let start = i;
    let mut in_quotes = false;
    let mut unquoted = Vec::new();
    while i < n && slice[i] != 0 {
        let c = slice[i];
        if c == b'\\' as u16 {
            let mut bs = 0usize;
            while i < n && slice[i] == b'\\' as u16 {
                bs += 1;
                i += 1;
            }
            if i < n && slice[i] == b'"' as u16 {
                for _ in 0..(bs / 2) {
                    unquoted.push(b'\\' as u16);
                }
                if bs % 2 == 1 {
                    unquoted.push(b'"' as u16);
                } else {
                    in_quotes = !in_quotes;
                }
                i += 1;
            } else {
                for _ in 0..bs {
                    unquoted.push(b'\\' as u16);
                }
            }
            continue;
        }
        if c == b'"' as u16 {
            if in_quotes && i + 1 < n && slice[i + 1] == b'"' as u16 {
                unquoted.push(b'"' as u16);
                i += 2;
                continue;
            }
            in_quotes = !in_quotes;
            i += 1;
            continue;
        }
        if !in_quotes && (c == b' ' as u16 || c == b'\t' as u16) {
            break;
        }
        unquoted.push(c);
        i += 1;
    }
    (start, i, String::from_utf16_lossy(&unquoted))
}

/// Extract the exact raw command line tail after argv[0] and `flag` (case-insensitive, quote-safe).
pub fn extract_forwarded_cmdline(raw_with_nul: &[u16], flag: &str) -> Option<Vec<u16>> {
    let slice = match raw_with_nul.iter().position(|&c| c == 0) {
        Some(pos) => &raw_with_nul[..pos],
        None => raw_with_nul,
    };
    let n = slice.len();
    let (_, after_argv0, _) = scan_win_token(slice, 0);
    let (_, after_flag, flag_val) = scan_win_token(slice, after_argv0);
    if !flag_val.eq_ignore_ascii_case(flag) {
        return None;
    }
    let mut tail_start = after_flag;
    while tail_start < n && (slice[tail_start] == b' ' as u16 || slice[tail_start] == b'\t' as u16) {
        tail_start += 1;
    }
    let mut out = slice[tail_start..].to_vec();
    out.push(0);
    Some(out)
}

/// Split a Windows command line using the OS `CommandLineToArgvW` parser.
pub fn split_windows_args(cmdline_with_nul: &[u16]) -> Vec<OsString> {
    let mut owned;
    let ptr = if cmdline_with_nul.last() == Some(&0) {
        cmdline_with_nul.as_ptr()
    } else {
        owned = cmdline_with_nul.to_vec();
        owned.push(0);
        owned.as_ptr()
    };
    if unsafe { *ptr } == 0 {
        return Vec::new();
    }
    let mut argc = 0i32;
    let argv = unsafe { CommandLineToArgvW(ptr, &mut argc) };
    if argv.is_null() {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(argc.max(0) as usize);
    for idx in 0..argc.max(0) as usize {
        unsafe {
            let p = *argv.add(idx);
            if p.is_null() {
                continue;
            }
            let mut len = 0usize;
            while *p.add(len) != 0 {
                len += 1;
            }
            out.push(OsString::from_wide(std::slice::from_raw_parts(p, len)));
        }
    }
    unsafe {
        LocalFree(argv as _);
    }
    out
}

pub fn is_electron_child(forwarded_cmdline: &[u16]) -> bool {
    if let Some(val) = env::var_os("ELECTRON_RUN_AS_NODE") {
        let s = val.to_string_lossy();
        if !s.is_empty() && s != "0" {
            return true;
        }
    }
    // Check every token (not just skip(1)) so callers omitting argv[0] still bypass safely.
    for arg in split_windows_args(forwarded_cmdline) {
        let s = arg.to_string_lossy();
        if s.starts_with("--type=")
            || s == "--type"
            || s == "--ms-enable-electron-run-as-node"
        {
            return true;
        }
    }
    false
}

pub fn expand_env_vars(raw: &str) -> String {
    let input = str_to_wide(raw);
    unsafe {
        let needed = ExpandEnvironmentStringsW(input.as_ptr(), null_mut(), 0);
        if needed == 0 {
            return raw.to_owned();
        }
        let mut buf = vec![0u16; needed as usize];
        let written = ExpandEnvironmentStringsW(input.as_ptr(), buf.as_mut_ptr(), needed);
        if written == 0 {
            return raw.to_owned();
        }
        let len = (written as usize).saturating_sub(1).min(buf.len());
        String::from_utf16_lossy(&buf[..len])
    }
}

/// Launch `target_exe` directly via Win32 `CreateProcessW` (`dwCreationFlags = 0`).
/// Never attaches a debugger, never interferes with Chromium's sandbox broker.
pub fn spawn_direct(
    target_exe: &Path,
    forwarded_args: &[u16],
    work_dir: Option<&Path>,
) -> io::Result<()> {
    let exe_clean = strip_unc_prefix(target_exe);
    let app_w = str_to_wide(&exe_clean);
    let quoted_exe = quote_win_arg(&exe_clean);
    let tail_slice = match forwarded_args.iter().position(|&c| c == 0) {
        Some(pos) => &forwarded_args[..pos],
        None => forwarded_args,
    };
    let tail_trim_start = tail_slice
        .iter()
        .position(|&c| c != b' ' as u16 && c != b'\t' as u16)
        .unwrap_or(tail_slice.len());
    let mut cmd_w: Vec<u16> = quoted_exe.encode_utf16().collect();
    if tail_trim_start < tail_slice.len() {
        cmd_w.push(b' ' as u16);
        cmd_w.extend_from_slice(&tail_slice[tail_trim_start..]);
    }
    cmd_w.push(0);

    let cwd_w = work_dir.map(|d| str_to_wide(&strip_unc_prefix(d)));
    let cwd_ptr = cwd_w.as_ref().map(|v| v.as_ptr()).unwrap_or(null());

    unsafe {
        let mut si: STARTUPINFOW = std::mem::zeroed();
        si.cb = std::mem::size_of::<STARTUPINFOW>() as u32;
        GetStartupInfoW(&mut si);
        let mut pi: windows_sys::Win32::System::Threading::PROCESS_INFORMATION = std::mem::zeroed();
        // Do not inherit redirected pipes so callers launching `--launch` exit immediately.
        let ok = CreateProcessW(
            app_w.as_ptr(),
            cmd_w.as_mut_ptr(),
            null(),
            null(),
            0,
            0,
            null(),
            cwd_ptr,
            &si,
            &mut pi,
        );
        if ok == 0 {
            return Err(io::Error::last_os_error());
        }
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
    }
    Ok(())
}

pub fn read_product_version(exe: &Path) -> io::Result<String> {
    let path_w = to_wide(exe.as_os_str());
    unsafe {
        let mut handle = 0u32;
        let size = GetFileVersionInfoSizeW(path_w.as_ptr(), &mut handle);
        if size == 0 {
            return Err(io::Error::last_os_error());
        }
        let mut buf = vec![0u8; size as usize];
        if GetFileVersionInfoW(path_w.as_ptr(), 0, size, buf.as_mut_ptr()) == 0 {
            return Err(io::Error::last_os_error());
        }
        let sub = str_to_wide("\\");
        let mut ptr: *const u8 = null();
        let mut len = 0u32;
        if VerQueryValueW(buf.as_ptr(), sub.as_ptr(), &mut ptr, &mut len) == 0
            || ptr.is_null()
            || (len as usize) < std::mem::size_of::<VsFixedFileInfo>()
        {
            return Err(io::Error::other("Отсутствует VS_FIXEDFILEINFO"));
        }
        let info = &*(ptr as *const VsFixedFileInfo);
        let major = (info.dw_product_version_ms >> 16) & 0xffff;
        let minor = info.dw_product_version_ms & 0xffff;
        let build = (info.dw_product_version_ls >> 16) & 0xffff;
        let rev = info.dw_product_version_ls & 0xffff;
        if rev != 0 {
            Ok(format!("{major}.{minor}.{build}.{rev}"))
        } else {
            Ok(format!("{major}.{minor}.{build}"))
        }
    }
}

pub fn check_free_space(dir: &Path, required_bytes: u64) -> Result<(), String> {
    let mut probe = dir;
    while !probe.exists() {
        match probe.parent() {
            Some(parent) if parent != probe => probe = parent,
            _ => break,
        }
    }
    let w = to_wide(probe.as_os_str());
    let mut avail = 0u64;
    let mut total = 0u64;
    let mut free = 0u64;
    let ok = unsafe { GetDiskFreeSpaceExW(w.as_ptr(), &mut avail, &mut total, &mut free) };
    if ok != 0 && avail < required_bytes {
        return Err(format!(
            "Недостаточно свободного места на диске (требуется ~{} МБ, доступно {} МБ).",
            required_bytes / (1024 * 1024),
            avail / (1024 * 1024)
        ));
    }
    Ok(())
}

pub struct MutexGuard(HANDLE);

impl Drop for MutexGuard {
    fn drop(&mut self) {
        unsafe {
            if !self.0.is_null() {
                let _ = ReleaseMutex(self.0);
                CloseHandle(self.0);
            }
        }
    }
}

pub fn acquire_mutex_timeout(name: &str, timeout_ms: u32) -> io::Result<MutexGuard> {
    let name_w = str_to_wide(name);
    unsafe {
        let handle = CreateMutexW(null(), 0, name_w.as_ptr());
        if handle.is_null() {
            return Err(io::Error::last_os_error());
        }
        let wait = WaitForSingleObject(handle, timeout_ms);
        if wait == WAIT_TIMEOUT {
            CloseHandle(handle);
            return Err(io::Error::other(
                "Другая проверка или установка Antigravity выполняется слишком долго. Повторите попытку.",
            ));
        }
        if wait != WAIT_OBJECT_0 && wait != WAIT_ABANDONED {
            CloseHandle(handle);
            return Err(io::Error::other("Не удалось захватить блокировку операции."));
        }
        Ok(MutexGuard(handle))
    }
}

pub struct TempDirGuard(PathBuf);

impl TempDirGuard {
    pub fn new(prefix: &str) -> io::Result<Self> {
        let base = env::temp_dir();
        for _ in 0..32 {
            let candidate = base.join(format!("{prefix}{}", next_unique_id()));
            match fs::create_dir(&candidate) {
                Ok(()) => return Ok(Self(candidate)),
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(e) => return Err(e),
            }
        }
        Err(io::Error::other("Не удалось создать временный каталог."))
    }

    pub fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn process_image_path(pid: u32) -> Option<PathBuf> {
    unsafe {
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if h.is_null() {
            return None;
        }
        let mut buf = vec![0u16; 32768];
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(h, 0, buf.as_mut_ptr(), &mut len);
        CloseHandle(h);
        if ok == 0 || len == 0 {
            return None;
        }
        Some(PathBuf::from(OsString::from_wide(&buf[..len as usize])))
    }
}

fn dir_prefix_with_sep(dir: &Path) -> String {
    let s = strip_unc_prefix(dir);
    if s.ends_with('\\') {
        s
    } else {
        format!("{s}\\")
    }
}

fn path_has_dir_prefix(img: &Path, prefix_with_sep: &str) -> bool {
    let norm_img = strip_unc_prefix(img);
    let img_chars: Vec<u16> = norm_img.encode_utf16().collect();
    let pfx_chars: Vec<u16> = prefix_with_sep.encode_utf16().collect();
    if img_chars.len() <= pfx_chars.len() {
        return false;
    }
    unsafe {
        CompareStringOrdinal(
            img_chars.as_ptr(),
            pfx_chars.len() as i32,
            pfx_chars.as_ptr(),
            pfx_chars.len() as i32,
            1,
        ) == 2
    }
}

pub fn find_pids_in_dir(app_dir: &Path) -> Vec<u32> {
    let self_pid = unsafe { GetCurrentProcessId() };
    let raw_prefix = dir_prefix_with_sep(app_dir);
    let canon_dir = fs::canonicalize(app_dir).unwrap_or_else(|_| app_dir.to_path_buf());
    let canon_prefix = dir_prefix_with_sep(&canon_dir);
    let mut result = Vec::new();
    unsafe {
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snap == (-1isize as HANDLE) || snap.is_null() {
            return result;
        }
        let mut entry: PROCESSENTRY32W = std::mem::zeroed();
        entry.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
        if Process32FirstW(snap, &mut entry) != 0 {
            loop {
                if entry.th32ProcessID != 0 && entry.th32ProcessID != self_pid {
                    if let Some(img) = process_image_path(entry.th32ProcessID) {
                        let matched = path_has_dir_prefix(&img, &raw_prefix)
                            || path_has_dir_prefix(&img, &canon_prefix)
                            || fs::canonicalize(&img)
                                .ok()
                                .map(|c| path_has_dir_prefix(&c, &canon_prefix))
                                .unwrap_or(false);
                        if matched {
                            let fname = img
                                .file_name()
                                .map(|n| n.to_string_lossy().into_owned())
                                .unwrap_or_default();
                            if eq_ordinal_icase(&fname, "antigravity.exe")
                                || eq_ordinal_icase(&fname, "language_server.exe")
                            {
                                result.push(entry.th32ProcessID);
                            }
                        }
                    }
                }
                if Process32NextW(snap, &mut entry) == 0 {
                    break;
                }
            }
        }
        CloseHandle(snap);
    }
    result
}

pub fn is_running_in_dir(app_dir: &Path) -> bool {
    !find_pids_in_dir(app_dir).is_empty()
}

struct EnumCtx {
    pids: Vec<u32>,
}

unsafe extern "system" fn enum_close_cb(hwnd: HWND, lparam: LPARAM) -> i32 {
    unsafe {
        let ctx = &*(lparam as *const EnumCtx);
        let mut pid = 0u32;
        GetWindowThreadProcessId(hwnd, &mut pid);
        if ctx.pids.binary_search(&pid).is_ok() {
            PostMessageW(hwnd, WM_CLOSE, 0, 0);
        }
        1
    }
}

pub fn stop_processes_in_dir(app_dir: &Path) -> io::Result<()> {
    let mut pids = find_pids_in_dir(app_dir);
    if pids.is_empty() {
        return Ok(());
    }
    pids.sort_unstable();
    let ctx = EnumCtx { pids };
    unsafe {
        EnumWindows(Some(enum_close_cb), (&ctx as *const EnumCtx) as LPARAM);
    }
    let deadline = Instant::now() + Duration::from_millis(1200);
    while Instant::now() < deadline {
        if find_pids_in_dir(app_dir).is_empty() {
            return Ok(());
        }
        thread::sleep(Duration::from_millis(60));
    }
    for pid in find_pids_in_dir(app_dir) {
        unsafe {
            let h = OpenProcess(PROCESS_TERMINATE | PROCESS_SYNCHRONIZE, 0, pid);
            if h.is_null() {
                let err = io::Error::last_os_error();
                if err.raw_os_error() == Some(ERROR_ACCESS_DENIED as i32) {
                    return Err(io::Error::other(
                        "Нет прав закрыть запущенный процесс Antigravity (возможно, он запущен от имени администратора). Закройте его вручную.",
                    ));
                }
                continue;
            }
            let _ = TerminateProcess(h, 1);
            let _ = WaitForSingleObject(h, 1500);
            CloseHandle(h);
        }
    }
    let deadline2 = Instant::now() + Duration::from_millis(2000);
    while Instant::now() < deadline2 {
        if find_pids_in_dir(app_dir).is_empty() {
            return Ok(());
        }
        thread::sleep(Duration::from_millis(80));
    }
    if !find_pids_in_dir(app_dir).is_empty() {
        return Err(io::Error::other(
            "Не удалось закрыть запущенные процессы Antigravity. Закройте Antigravity вручную и повторите.",
        ));
    }
    Ok(())
}

/// Decompress XPRESS_HUFF buffer using Windows 8+ `ntdll.dll!RtlDecompressBufferEx`.
pub fn xpress_huff_decompress(compressed: &[u8], expected_len: usize) -> io::Result<Vec<u8>> {
    const FORMAT_AND_ENGINE: u16 = 0x0104; // COMPRESSION_FORMAT_XPRESS_HUFF | COMPRESSION_ENGINE_MAXIMUM
    if expected_len == 0 {
        return Ok(Vec::new());
    }
    let mut ws_buf_sz = 0u32;
    let mut ws_frag_sz = 0u32;
    let ws_status = unsafe {
        RtlGetCompressionWorkSpaceSize(FORMAT_AND_ENGINE, &mut ws_buf_sz, &mut ws_frag_sz)
    };
    if ws_status != 0 {
        return Err(io::Error::other("Ошибка инициализации распаковщика Windows."));
    }
    let mut workspace = vec![0u8; ws_frag_sz as usize];
    let mut out = vec![0u8; expected_len];
    let mut final_size = 0u32;
    let status = unsafe {
        RtlDecompressBufferEx(
            4, // COMPRESSION_FORMAT_XPRESS_HUFF
            out.as_mut_ptr(),
            out.len() as u32,
            compressed.as_ptr(),
            compressed.len() as u32,
            &mut final_size,
            workspace.as_mut_ptr(),
        )
    };
    if status != 0 || final_size as usize != expected_len {
        return Err(io::Error::other("Ошибка распаковки встроенного интерфейса."));
    }
    Ok(out)
}

pub fn is_elevated() -> bool {
    unsafe { IsUserAnAdmin() != 0 }
}

pub fn run_elevated_self(args: &[&str]) -> io::Result<i32> {
    let exe = env::current_exe()?;
    let exe_w = to_wide(exe.as_os_str());
    let verb_w = str_to_wide("runas");
    let joined = args
        .iter()
        .map(|a| quote_win_arg(a))
        .collect::<Vec<_>>()
        .join(" ");
    let args_w = str_to_wide(&joined);
    unsafe {
        let mut sei: SHELLEXECUTEINFOW = std::mem::zeroed();
        sei.cbSize = std::mem::size_of::<SHELLEXECUTEINFOW>() as u32;
        sei.fMask = SEE_MASK_NOCLOSEPROCESS;
        sei.lpVerb = verb_w.as_ptr();
        sei.lpFile = exe_w.as_ptr();
        sei.lpParameters = args_w.as_ptr();
        sei.nShow = SW_HIDE;
        if ShellExecuteExW(&mut sei) == 0 {
            let err = io::Error::last_os_error();
            if err.raw_os_error() == Some(ERROR_CANCELLED as i32) {
                return Err(io::Error::other(
                    "Операция отменена: для удаления старого перехвата IFEO требуются права администратора (UAC).",
                ));
            }
            if err.raw_os_error() == Some(ERROR_ACCESS_DENIED as i32) {
                return Err(io::Error::other("Отказано в правах администратора."));
            }
            return Err(err);
        }
        if sei.hProcess.is_null() {
            return Err(io::Error::other("Не удалось дождаться завершения задачи администратора."));
        }
        WaitForSingleObject(sei.hProcess, INFINITE);
        let mut code = STILL_ACTIVE as u32;
        let ok = GetExitCodeProcess(sei.hProcess, &mut code);
        CloseHandle(sei.hProcess);
        if ok == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(code as i32)
    }
}

pub fn schedule_delete_on_reboot(path: &Path) -> bool {
    let w = to_wide(path.as_os_str());
    unsafe { MoveFileExW(w.as_ptr(), null(), MOVEFILE_DELAY_UNTIL_REBOOT) != 0 }
}

/// Notify Explorer of a shortcut create/update/delete event (`SHCNF_PATHW`).
pub fn notify_shell_create(path: &Path) {
    const SHCNE_CREATE: i32 = 0x0000_0002;
    const SHCNF_PATHW: u32 = 0x0005;
    let w = str_to_wide(&strip_unc_prefix(path));
    unsafe { SHChangeNotify(SHCNE_CREATE, SHCNF_PATHW, w.as_ptr() as *const _, null()); }
}

pub fn notify_shell_delete(path: &Path) {
    const SHCNE_DELETE: i32 = 0x0000_0004;
    const SHCNF_PATHW: u32 = 0x0005;
    let w = str_to_wide(&strip_unc_prefix(path));
    unsafe { SHChangeNotify(SHCNE_DELETE, SHCNF_PATHW, w.as_ptr() as *const _, null()); }
}

pub fn notify_shell_item(path: &Path) {
    const SHCNE_UPDATEITEM: i32 = 0x0000_2000;
    const SHCNF_PATHW: u32 = 0x0005;
    let w = str_to_wide(&strip_unc_prefix(path));
    unsafe { SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW, w.as_ptr() as *const _, null()); }
}

/// Notify Explorer to invalidate icon/association caches (`SHCNE_ASSOCCHANGED | SHCNF_IDLIST`).
pub fn notify_shell_assoc_changed() {
    const SHCNE_ASSOCCHANGED: i32 = 0x0800_0000;
    const SHCNF_IDLIST: u32 = 0x0000;
    unsafe {
        SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, null(), null());
    }
}

/// Reconstruct `installer.ico` directly from the executable's own `.rsrc` section (zero duplicate bytes).
pub fn extract_self_icon_to(dst: &Path) -> io::Result<()> {
    unsafe {
        let rt_group_icon = 14usize as *const u16;
        let rt_icon = 3usize as *const u16;
        let hres = FindResourceW(null_mut(), 1usize as *const u16, rt_group_icon);
        if hres.is_null() {
            return Err(io::Error::other("Не найдена группа иконок в ресурсах EXE."));
        }
        let gsz = SizeofResource(null_mut(), hres) as usize;
        let hmem = LoadResource(null_mut(), hres);
        let gptr = if hmem.is_null() { null() } else { LockResource(hmem) };
        if gptr.is_null() || gsz < 6 {
            return Err(io::Error::other("Повреждена группа иконок."));
        }
        let gdata = std::slice::from_raw_parts(gptr, gsz);
        let count = u16::from_le_bytes([gdata[4], gdata[5]]) as usize;
        if gsz < 6 + count * 14 {
            return Err(io::Error::other("Некорректный заголовок иконок."));
        }
        let mut frames: Vec<(&[u8], &[u8])> = Vec::with_capacity(count);
        for i in 0..count {
            let entry = &gdata[6 + i * 14..6 + (i + 1) * 14];
            let icon_id = u16::from_le_bytes([entry[12], entry[13]]);
            let ir = FindResourceW(null_mut(), icon_id as usize as *const u16, rt_icon);
            if ir.is_null() {
                continue;
            }
            let isz = SizeofResource(null_mut(), ir) as usize;
            let imem = LoadResource(null_mut(), ir);
            let iptr = if imem.is_null() { null() } else { LockResource(imem) };
            if !iptr.is_null() && isz > 0 {
                frames.push((&entry[..12], std::slice::from_raw_parts(iptr, isz)));
            }
        }
        if frames.is_empty() {
            return Err(io::Error::other("Не найдены кадры иконок."));
        }
        let mut ico = Vec::with_capacity(6 + frames.len() * 16 + frames.iter().map(|(_, b)| b.len()).sum::<usize>());
        ico.extend_from_slice(&0u16.to_le_bytes());
        ico.extend_from_slice(&1u16.to_le_bytes());
        ico.extend_from_slice(&(frames.len() as u16).to_le_bytes());
        let mut offset = (6 + frames.len() * 16) as u32;
        for (hdr, img) in &frames {
            ico.extend_from_slice(hdr);
            ico.extend_from_slice(&offset.to_le_bytes());
            offset += img.len() as u32;
        }
        for (_, img) in frames {
            ico.extend_from_slice(img);
        }
        fs::write(dst, ico)
    }
}

pub fn show_error_box(title: &str, message: &str) {
    let title_w = str_to_wide(title);
    let msg_w = str_to_wide(message);
    unsafe {
        MessageBoxW(null_mut(), msg_w.as_ptr(), title_w.as_ptr(), MB_ICONERROR);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn forwarded_cmdline_preserves_quotes_backslashes_and_flags() {
        let raw = str_to_wide(
            r#""C:\ProgramData\Russki Auto.exe" --ifeo "C:\Users\Test User\Antigravity.exe" --dir="D:\My Folder\\" --flag="a\"b" ."#,
        );
        let tail = extract_forwarded_cmdline(&raw, "--ifeo").unwrap();
        let text = OsString::from_wide(&tail[..tail.len() - 1])
            .to_string_lossy()
            .into_owned();
        assert_eq!(
            text,
            r#""C:\Users\Test User\Antigravity.exe" --dir="D:\My Folder\\" --flag="a\"b" ."#
        );
        assert!(!is_electron_child(&tail));

        let quoted_flag = str_to_wide(r#"RusskiAuto.exe "--IFEO" "C:\App\Antigravity.exe" --ok"#);
        let qtail = extract_forwarded_cmdline(&quoted_flag, "--ifeo").unwrap();
        assert_eq!(
            OsString::from_wide(&qtail[..qtail.len() - 1]).to_string_lossy(),
            r#""C:\App\Antigravity.exe" --ok"#
        );
    }

    #[test]
    fn detects_electron_child_flags_even_without_argv0() {
        let raw = str_to_wide(
            r#""C:\Apps\Antigravity Russki\RusskiAuto.exe" --ifeo "C:\Apps\Antigravity\Antigravity.exe" --type=renderer --lang=ru"#,
        );
        let tail = extract_forwarded_cmdline(&raw, "--ifeo").unwrap();
        assert!(is_electron_child(&tail));

        let no_argv0 = str_to_wide(r#"--type=gpu-process --lang=ru"#);
        assert!(is_electron_child(&no_argv0));

        let escaped_quote = str_to_wide(r#""C:\Apps\Antigravity.exe" --note="hello \" --type=renderer""#);
        assert!(!is_electron_child(&escaped_quote));
    }

    #[test]
    fn strip_unc_and_quote_arg_edge_cases() {
        assert_eq!(strip_unc_prefix(Path::new(r"\\?\C:\")), r"C:\");
        assert_eq!(
            strip_unc_prefix(Path::new(r"\\?\UNC\server\share\App\")),
            r"\\server\share\App"
        );
        assert_eq!(quote_win_arg(r"C:\Dir With Spaces\"), r#""C:\Dir With Spaces\\""#);
        assert_eq!(quote_win_arg(r"C:\Plain\Path"), r"C:\Plain\Path");
    }

    #[test]
    fn eq_ordinal_icase_handles_cyrillic() {
        assert!(eq_ordinal_icase(r"C:\Программы\Antigravity", r"c:\программы\antigravity"));
        assert!(!eq_ordinal_icase(r"C:\Программы\A", r"C:\Программы\B"));
    }

    #[test]
    fn sha256_matches_known_vector() {
        assert_eq!(
            sha256_hex(b"abc").unwrap(),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }
}
