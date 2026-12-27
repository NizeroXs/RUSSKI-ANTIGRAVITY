use memchr::memmem::Finder;
use std::env;
use std::fs::{self, File};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::os::windows::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::thread;
use std::time::Duration;

use windows_sys::Win32::Storage::FileSystem::{
    FILE_FLAG_SEQUENTIAL_SCAN, REPLACEFILE_IGNORE_MERGE_ERRORS, ReplaceFileW,
};

use crate::win;

pub const SOURCE_MARKER: &[u8] = b"ineligible";
pub const TARGET_MARKER: &[u8] = b"inexigible";
const SHARED_SUFFIX: &[u8] = b"igible";
const SCAN_CHUNK: usize = 4 * 1024 * 1024;
const CARRY_LEFT: usize = 4;
const CARRY_RIGHT: usize = 32;

#[derive(Default, Debug, PartialEq, Eq, Clone, Copy)]
pub struct Report {
    pub original: usize,
    pub changed: usize,
    pub reason: bool,
    pub tiers: bool,
    pub info: bool,
    pub app: bool,
    pub server: bool,
}

pub struct Finders {
    app: Finder<'static>,
    server: Finder<'static>,
    shared: Finder<'static>,
}

impl Default for Finders {
    fn default() -> Self {
        Self::new()
    }
}

impl Finders {
    pub fn new() -> Self {
        Self {
            app: Finder::new(b"antigravity"),
            server: Finder::new(b"language_server"),
            shared: Finder::new(SHARED_SUFFIX),
        }
    }
}

impl Report {
    pub fn status(&self) -> &'static str {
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

    /// Scan `data` for markers starting at offsets in `[start..limit)`.
    /// Single-pass over `b"igible"` cuts SIMD scan work in half vs searching both 10-byte words.
    pub fn inspect_range(&mut self, data: &[u8], start: usize, limit: usize, finders: &Finders) {
        if !self.app && finders.app.find(data).is_some() {
            self.app = true;
        }
        if !self.server && finders.server.find(data).is_some() {
            self.server = true;
        }
        let mut cursor = start + CARRY_LEFT;
        let end = limit.min(data.len());
        while cursor < end.saturating_add(CARRY_LEFT).min(data.len()) {
            let Some(rel) = finders.shared.find(&data[cursor..]) else {
                break;
            };
            let hit = cursor + rel;
            let marker_start = hit - CARRY_LEFT;
            if marker_start >= end {
                break;
            }
            let prefix = &data[marker_start..hit];
            let is_match = if prefix == b"inel" {
                self.original += 1;
                true
            } else if prefix == b"inex" {
                self.changed += 1;
                true
            } else {
                false
            };
            if is_match {
                let suffix = &data[hit + SHARED_SUFFIX.len()..];
                self.reason |= suffix.starts_with(b"_reason");
                self.tiers |= suffix.starts_with(b"_tiers");
                self.info |= suffix.starts_with(b",proto3,oneof");
            }
            cursor = hit + 1;
        }
    }

    pub fn describe_unknown(&self) -> String {
        let mut missing = Vec::new();
        if !self.app {
            missing.push("antigravity");
        }
        if !self.server {
            missing.push("language_server");
        }
        if !self.reason {
            missing.push("_reason");
        }
        if !self.tiers {
            missing.push("_tiers");
        }
        if !self.info {
            missing.push(",proto3,oneof");
        }
        if missing.is_empty() {
            "В файле не найдены ожидаемые маркеры региона.".to_owned()
        } else {
            format!(
                "Изменилась структура language_server.exe (не найдены поля: {}).",
                missing.join(", ")
            )
        }
    }
}

pub fn inspect_slice(data: &[u8]) -> Report {
    let finders = Finders::new();
    let mut report = Report::default();
    report.inspect_range(data, 0, data.len(), &finders);
    report
}

pub fn scan(mut stream: impl Read) -> io::Result<Report> {
    let finders = Finders::new();
    let mut buffer = vec![0u8; SCAN_CHUNK + CARRY_LEFT + CARRY_RIGHT];
    let mut filled = 0usize;
    let mut is_first = true;
    let mut result = Report::default();
    loop {
        let n = stream.read(&mut buffer[filled..])?;
        let size = filled + n;
        let start = if is_first { 0 } else { CARRY_LEFT };
        if n == 0 {
            if size > start {
                result.inspect_range(&buffer[..size], start, size, &finders);
            }
            return Ok(result);
        }
        let limit = size.saturating_sub(CARRY_RIGHT);
        if limit > start {
            result.inspect_range(&buffer[..size], start, limit, &finders);
            let keep_from = limit.saturating_sub(CARRY_LEFT);
            buffer.copy_within(keep_from..size, 0);
            filled = size - keep_from;
            is_first = false;
        } else {
            filled = size;
        }
    }
}

fn validate_pe_slice(header: &[u8], total_len: u64) -> bool {
    if total_len < 256 || header.len() < 256 || &header[..2] != b"MZ" {
        return false;
    }
    let pe = u32::from_le_bytes(header[60..64].try_into().unwrap()) as usize;
    let Some(opt_hdr_end) = pe.checked_add(24) else {
        return false;
    };
    if opt_hdr_end > header.len() || &header[pe..pe + 4] != b"PE\0\0" {
        return false;
    }
    let machine = u16::from_le_bytes(header[pe + 4..pe + 6].try_into().unwrap());
    if machine != 0x8664 && machine != 0xAA64 {
        return false;
    }
    let sections = u16::from_le_bytes(header[pe + 6..pe + 8].try_into().unwrap()) as usize;
    let opt_size = u16::from_le_bytes(header[pe + 20..pe + 22].try_into().unwrap()) as usize;
    if sections == 0 || opt_size < 112 {
        return false;
    }
    let Some(table) = 24usize.checked_add(opt_size) else {
        return false;
    };
    let Some(table_end) = pe
        .checked_add(table)
        .and_then(|t| sections.checked_mul(40).and_then(|s| t.checked_add(s)))
    else {
        return false;
    };
    if table_end as u64 > total_len || table_end > header.len() {
        return false;
    }
    if &header[pe + 24..pe + 26] != b"\x0b\x02" {
        return false;
    }
    if opt_size >= 152 {
        let num_dirs = u32::from_le_bytes(header[pe + 132..pe + 136].try_into().unwrap());
        if num_dirs > 4 {
            let cert_off = u32::from_le_bytes(header[pe + 168..pe + 172].try_into().unwrap()) as u64;
            let cert_sz = u32::from_le_bytes(header[pe + 172..pe + 176].try_into().unwrap()) as u64;
            if let Some(cert_end) = cert_off.checked_add(cert_sz) {
                if cert_end > total_len {
                    return false;
                }
            } else {
                return false;
            }
        }
    }
    for i in 0..sections {
        let sec = pe + table + i * 40;
        let raw_sz = u32::from_le_bytes(header[sec + 16..sec + 20].try_into().unwrap()) as u64;
        if raw_sz == 0 {
            continue;
        }
        let raw_ptr = u32::from_le_bytes(header[sec + 20..sec + 24].try_into().unwrap()) as u64;
        let Some(raw_end) = raw_ptr.checked_add(raw_sz) else {
            return false;
        };
        if raw_end > total_len {
            return false;
        }
    }
    true
}

fn validate_pe_header(file: &mut File, len: u64) -> io::Result<bool> {
    if len < 256 {
        return Ok(false);
    }
    let init_len = len.min(4096) as usize;
    let mut header = vec![0u8; init_len];
    file.read_exact(&mut header)?;
    if &header[..2] != b"MZ" {
        return Ok(false);
    }
    let pe = u32::from_le_bytes(header[60..64].try_into().unwrap()) as usize;
    if pe.checked_add(24).map(|e| e <= header.len()).unwrap_or(false) {
        let opt_size = u16::from_le_bytes(header[pe + 20..pe + 22].try_into().unwrap()) as usize;
        let sections = u16::from_le_bytes(header[pe + 6..pe + 8].try_into().unwrap()) as usize;
        if let Some(table_end) = pe
            .checked_add(24usize.saturating_add(opt_size))
            .and_then(|t| sections.checked_mul(40).and_then(|s| t.checked_add(s)))
        {
            if table_end as u64 <= len && table_end > header.len() && table_end <= 1024 * 1024 {
                header.resize(table_end, 0);
                file.read_exact(&mut header[init_len..table_end])?;
            }
        }
    }
    if !validate_pe_slice(&header, len) {
        return Ok(false);
    }
    file.seek(SeekFrom::Start(0))?;
    Ok(true)
}

fn open_shared_read_retry(path: &Path) -> io::Result<File> {
    let mut last_err = None;
    for attempt in 0..24u32 {
        match File::options()
            .read(true)
            .share_mode(1) // FILE_SHARE_READ
            .custom_flags(FILE_FLAG_SEQUENTIAL_SCAN)
            .open(path)
        {
            Ok(f) => return Ok(f),
            Err(err)
                if matches!(err.raw_os_error(), Some(32) | Some(5)) && attempt < 23 =>
            {
                last_err = Some(err);
                let sleep_ms = if attempt < 8 { 80 } else { 250 };
                thread::sleep(Duration::from_millis(sleep_ms));
            }
            Err(err) => return Err(err),
        }
    }
    Err(last_err.unwrap_or_else(|| io::Error::other("Файл занят другим процессом.")))
}

pub fn inspect_file(path: &Path) -> io::Result<Report> {
    let mut file = File::options()
        .read(true)
        .share_mode(1)
        .custom_flags(FILE_FLAG_SEQUENTIAL_SCAN)
        .open(path)?;
    let len = file.metadata()?.len();
    if !validate_pe_header(&mut file, len)? {
        return Ok(Report::default());
    }
    scan(file)
}

pub fn inspect_file_retry(path: &Path) -> io::Result<Report> {
    let mut file = open_shared_read_retry(path)?;
    let len = file.metadata()?.len();
    if !validate_pe_header(&mut file, len)? {
        return Ok(Report::default());
    }
    scan(file)
}

fn read_all_shared_retry(path: &Path) -> io::Result<Vec<u8>> {
    let mut file = open_shared_read_retry(path)?;
    let len = file.metadata()?.len() as usize;
    let mut buf = Vec::with_capacity(len);
    file.read_to_end(&mut buf)?;
    Ok(buf)
}

pub fn validate_app_dir(app_dir: &Path) -> Result<(PathBuf, PathBuf), String> {
    let exe = app_dir.join("Antigravity.exe");
    let server = app_dir.join(r"resources\bin\language_server.exe");
    let asar = app_dir.join(r"resources\app.asar");
    if !exe.is_file() || !server.is_file() || !asar.is_file() {
        return Err("В выбранной папке не найдены файлы Antigravity (Antigravity.exe, language_server.exe, app.asar).".to_owned());
    }
    Ok((exe, server))
}

pub fn app_version(app_dir: &Path) -> String {
    win::read_product_version(&app_dir.join("Antigravity.exe"))
        .unwrap_or_else(|_| "unknown".to_owned())
}

/// Place patcher files right next to the Antigravity folder (e.g. `Antigravity` -> `Antigravity Russki`),
/// so an Antigravity full-folder update cannot wipe our launcher or backups.
pub fn patcher_dir(app_dir: &Path) -> PathBuf {
    let clean_str = win::strip_unc_prefix(
        &fs::canonicalize(app_dir).unwrap_or_else(|_| app_dir.to_path_buf()),
    );
    let clean = Path::new(&clean_str);
    if let (Some(parent), Some(name)) = (clean.parent(), clean.file_name()) {
        return parent.join(format!("{} Russki", name.to_string_lossy()));
    }
    clean.join("RusskiAuto")
}

pub fn backup_dir_for(app_dir: &Path, version: &str) -> PathBuf {
    patcher_dir(app_dir).join("backups").join(version)
}

fn legacy_backup_candidates(app_dir: &Path, version: &str) -> Vec<PathBuf> {
    let mut out = Vec::new();
    // 1. Previous in-folder layout (<app_dir>\RusskiAuto\backups\<version>)
    out.push(
        app_dir
            .join("RusskiAuto")
            .join("backups")
            .join(version)
            .join("language_server.original"),
    );
    // 2. Classic Install.ps1 backups (%LOCALAPPDATA%\Antigravity-RU-Patcher\backups\<version>)
    let Some(local) = env::var_os("LOCALAPPDATA").map(PathBuf::from) else {
        return out;
    };
    let root = local.join("Antigravity-RU-Patcher").join("backups").join(version);
    let default_dir = local.join(r"Programs\Antigravity");
    let resolved_app = win::strip_unc_prefix(
        &fs::canonicalize(app_dir).unwrap_or_else(|_| app_dir.to_path_buf()),
    );
    let resolved_def = win::strip_unc_prefix(
        &fs::canonicalize(&default_dir).unwrap_or(default_dir),
    );
    if win::eq_ordinal_icase(&resolved_app, &resolved_def) {
        out.push(root.join("language_server.original"));
    } else if let Some(hex) = win::sha256_hex(resolved_app.to_lowercase().as_bytes()) {
        out.push(
            root.join(format!("custom-{}", &hex[..12]))
                .join("language_server.original"),
        );
    }
    out.push(
        local
            .join(r"Programs\Antigravity-Patches\backups")
            .join(version)
            .join("language_server.exe.original"),
    );
    out
}

pub fn patch_buffer_in_place(data: &mut [u8]) -> usize {
    let finder = Finder::new(SOURCE_MARKER);
    let offsets: Vec<usize> = finder.find_iter(data).collect();
    for &pos in &offsets {
        data[pos..pos + TARGET_MARKER.len()].copy_from_slice(TARGET_MARKER);
    }
    offsets.len()
}

struct TempFileGuard {
    path: PathBuf,
    armed: bool,
}

impl TempFileGuard {
    fn new(path: PathBuf) -> Self {
        Self { path, armed: true }
    }
    fn disarm(&mut self) {
        self.armed = false;
    }
}

impl Drop for TempFileGuard {
    fn drop(&mut self) {
        if self.armed {
            let _ = fs::remove_file(&self.path);
        }
    }
}

/// Write `src_bytes` atomically via `ReplaceFileW` (never leaves `dst` missing, preserves ACLs, fsyncs).
/// Disarms the rollback guard if recovery rename fails so the sole backup is never deleted.
fn write_file_atomic(src_bytes: &[u8], dst: &Path) -> io::Result<()> {
    let parent = dst
        .parent()
        .ok_or_else(|| io::Error::other("Неверный путь файла"))?;
    let id = win::next_unique_id();
    let staged = parent.join(format!(".russki-stage-{id}.tmp"));
    let rollback = parent.join(format!(".russki-rb-{id}.tmp"));
    let _stage_guard = TempFileGuard::new(staged.clone());
    let mut rb_guard = TempFileGuard::new(rollback.clone());

    {
        let mut f = File::create(&staged)?;
        f.write_all(src_bytes)?;
        f.flush()?;
        f.sync_all()?;
    }

    if let Err(err) = replace_with_retry(&staged, dst, &rollback) {
        if !dst.exists() && rollback.is_file() && fs::rename(&rollback, dst).is_err() {
            rb_guard.disarm();
        }
        return Err(err);
    }
    Ok(())
}

fn validate_backup_bytes(path: &Path, bytes: &[u8]) -> Result<Report, String> {
    if !validate_pe_slice(bytes, bytes.len() as u64) {
        return Err(format!("Резервная копия {} имеет повреждённый заголовок PE.", path.display()));
    }
    let report = inspect_slice(bytes);
    if report.status() != "original" {
        return Err(format!(
            "Резервная копия {} повреждена или уже изменена (статус: {}).",
            path.display(),
            report.status()
        ));
    }
    Ok(report)
}

fn write_and_verify_atomic(
    src_bytes: &[u8],
    dst: &Path,
    expected_status: &str,
) -> Result<Report, String> {
    let parent = dst
        .parent()
        .ok_or_else(|| "Неверный путь файла.".to_owned())?;
    let id = win::next_unique_id();
    let staged = parent.join(format!(".russki-stage-{id}.tmp"));
    let rollback = parent.join(format!(".russki-rb-{id}.tmp"));
    let _stage_guard = TempFileGuard::new(staged.clone());
    let mut rb_guard = TempFileGuard::new(rollback.clone());

    {
        let mut f = File::create(&staged)
            .map_err(|e| friendly_io_error("Не удалось создать временный файл", &e))?;
        f.write_all(src_bytes)
            .map_err(|e| friendly_io_error("Не удалось записать временный файл", &e))?;
        f.flush()
            .map_err(|e| friendly_io_error("Не удалось сбросить буфер временного файла", &e))?;
        f.sync_all()
            .map_err(|e| friendly_io_error("Не удалось синхронизировать временный файл", &e))?;
    }

    let replaced = match replace_with_retry(&staged, dst, &rollback) {
        Ok(r) => r,
        Err(err) => {
            if !dst.exists() && rollback.is_file() && fs::rename(&rollback, dst).is_err() {
                rb_guard.disarm();
                return Err(format!(
                    "{} Исходный файл сохранён как {} — переименуйте его обратно вручную.",
                    friendly_io_error("Не удалось заменить language_server.exe", &err),
                    rollback.display()
                ));
            }
            return Err(friendly_io_error("Не удалось заменить language_server.exe", &err));
        }
    };

    match inspect_file_retry(dst) {
        Ok(verified) if verified.status() == expected_status => Ok(verified),
        other => {
            let rb_status = if replaced && rollback.is_file() {
                if replace_with_retry(&rollback, dst, &staged).is_ok() {
                    "Выполнен откат к предыдущему файлу."
                } else if !dst.exists() && rollback.is_file() {
                    if fs::rename(&rollback, dst).is_ok() {
                        "Выполнен откат к предыдущему файлу."
                    } else {
                        rb_guard.disarm();
                        "Внимание: откат не завершился; копия осталась рядом как .russki-rb-*.tmp."
                    }
                } else {
                    rb_guard.disarm();
                    "Внимание: не удалось откатить файл автоматически; копия сохранена как .russki-rb-*.tmp."
                }
            } else {
                "Проверьте файл и резервную копию."
            };
            let detail = match other {
                Ok(r) => format!(
                    "статус: {}, оригинал: {}, изменено: {}",
                    r.status(),
                    r.original,
                    r.changed
                ),
                Err(e) => e.to_string(),
            };
            Err(format!(
                "Файл не прошёл проверку после записи ({detail}). {rb_status}"
            ))
        }
    }
}

fn replace_with_retry(staged: &Path, dst: &Path, rollback: &Path) -> io::Result<bool> {
    let mut last_err = None;
    for attempt in 0..16u32 {
        let existed = dst.exists();
        let res = if existed {
            let dst_w = win::to_wide(dst.as_os_str());
            let staged_w = win::to_wide(staged.as_os_str());
            let rb_w = win::to_wide(rollback.as_os_str());
            let ok = unsafe {
                ReplaceFileW(
                    dst_w.as_ptr(),
                    staged_w.as_ptr(),
                    rb_w.as_ptr(),
                    REPLACEFILE_IGNORE_MERGE_ERRORS,
                    std::ptr::null(),
                    std::ptr::null(),
                )
            };
            if ok != 0 {
                Ok(true)
            } else {
                Err(io::Error::last_os_error())
            }
        } else {
            fs::rename(staged, dst).map(|()| false)
        };
        match res {
            Ok(replaced) => return Ok(replaced),
            Err(err)
                if matches!(err.raw_os_error(), Some(32) | Some(5) | Some(1175)) && attempt < 15 =>
            {
                last_err = Some(err);
                thread::sleep(Duration::from_millis(if attempt < 6 { 100 } else { 250 }));
            }
            Err(err) => return Err(err),
        }
    }
    Err(last_err.unwrap_or_else(|| io::Error::other("Не удалось заменить файл.")))
}

pub fn friendly_io_error(action: &str, err: &io::Error) -> String {
    match err.raw_os_error() {
        Some(32) => format!(
            "{action}: файл language_server.exe занят другим процессом (код 32). Закройте Antigravity или дождитесь окончания обновления."
        ),
        Some(5) => format!(
            "{action}: нет прав на изменение файла (код 5). Проверьте права доступа к папке Antigravity."
        ),
        Some(code) => format!("{action}: ошибка Windows {code} ({err})."),
        None => format!("{action}: {err}"),
    }
}

pub struct EnsureOutcome {
    pub version: String,
    pub already_patched: bool,
    pub deferred_running: bool,
    pub replacements: usize,
}

/// Pure-Rust content check and patch (zero SHA-256 / catalog lock, preserves app.asar).
pub fn ensure_patched(app_dir: &Path) -> Result<EnsureOutcome, String> {
    ensure_patched_with_mode(app_dir, true)
}

/// Check and patch `language_server.exe`. When `allow_kill` is false and Antigravity is running,
/// leaves the active session untouched and returns `deferred_running = true`.
pub fn ensure_patched_with_mode(app_dir: &Path, allow_kill: bool) -> Result<EnsureOutcome, String> {
    let (_exe, server) = validate_app_dir(app_dir)?;
    let version = app_version(app_dir);
    let report = inspect_file_retry(&server)
        .map_err(|e| friendly_io_error("Не удалось прочитать language_server.exe", &e))?;

    match report.status() {
        "patched" => Ok(EnsureOutcome {
            version,
            already_patched: true,
            deferred_running: false,
            replacements: report.changed,
        }),
        "original" => {
            if !allow_kill && win::is_running_in_dir(app_dir) {
                return Ok(EnsureOutcome {
                    version,
                    already_patched: false,
                    deferred_running: true,
                    replacements: report.original,
                });
            }
            // Pre-flight checks BEFORE closing any running Antigravity session.
            let server_len = fs::metadata(&server)
                .map_err(|e| friendly_io_error("Не удалось получить размер language_server.exe", &e))?
                .len();
            let backup_dir = backup_dir_for(app_dir, &version);
            win::check_free_space(&server, server_len.saturating_mul(2))?;
            win::check_free_space(&backup_dir, server_len.saturating_add(16 * 1024 * 1024))?;
            fs::create_dir_all(&backup_dir)
                .map_err(|e| friendly_io_error("Не удалось создать папку резервных копий", &e))?;

            if allow_kill {
                win::stop_processes_in_dir(app_dir).map_err(|e| e.to_string())?;
            }
            let backup_file = backup_dir.join("language_server.original");

            let mut data = read_all_shared_retry(&server).map_err(|e| {
                friendly_io_error("Не удалось прочитать language_server.exe для патча", &e)
            })?;
            // Re-validate in case the file changed between inspect and read.
            let fresh_report = inspect_slice(&data);
            if fresh_report.status() == "patched" {
                return Ok(EnsureOutcome {
                    version,
                    already_patched: true,
                    deferred_running: false,
                    replacements: fresh_report.changed,
                });
            }
            if fresh_report.status() != "original" {
                return Err(format!(
                    "Файл language_server.exe изменился во время проверки (статус: {}, оригинал: {}, изменено: {}).",
                    fresh_report.status(),
                    fresh_report.original,
                    fresh_report.changed
                ));
            }

            // Refresh backup when missing, corrupt, or streaming SHA-256 differs from current original binary.
            let cur_sha = win::sha256_hex(&data);
            let need_backup = match (
                inspect_file(&backup_file),
                win::sha256_file_stream(&backup_file),
                &cur_sha,
            ) {
                (Ok(b), Some(bak_sha), Some(src_sha)) if b.status() == "original" => {
                    bak_sha != *src_sha || b.original != fresh_report.original
                }
                (Ok(b), None, _) if b.status() == "original" => {
                    let b_len = fs::metadata(&backup_file).map(|m| m.len()).unwrap_or(0);
                    b_len != data.len() as u64 || b.original != fresh_report.original
                }
                _ => true,
            };
            if need_backup {
                write_file_atomic(&data, &backup_file).map_err(|e| {
                    friendly_io_error(
                        "Не удалось сохранить резервную копию language_server.original",
                        &e,
                    )
                })?;
            }

            let count = patch_buffer_in_place(&mut data);
            if count == 0 || count != fresh_report.original {
                return Err(format!(
                    "Количество замен изменилось во время патча (ожидалось {}, выполнено {}).",
                    fresh_report.original, count
                ));
            }
            let mem_verified = inspect_slice(&data);
            if mem_verified.status() != "patched" || mem_verified.changed != count {
                return Err(format!(
                    "Файл не прошёл проверку перед записью (статус: {}, оригинал: {}, изменено: {}).",
                    mem_verified.status(),
                    mem_verified.original,
                    mem_verified.changed
                ));
            }
            let verified = write_and_verify_atomic(&data, &server, "patched")?;

            Ok(EnsureOutcome {
                version,
                already_patched: false,
                deferred_running: false,
                replacements: verified.changed,
            })
        }
        "mixed" => Err(format!(
            "Обнаружен частичный патч language_server.exe (исходных — {}, изменённых — {}). Восстановите оригинальный файл или переустановите Antigravity.",
            report.original, report.changed
        )),
        _ => Err(report.describe_unknown()),
    }
}

pub enum RestoreOutcome {
    Restored { version: String },
    AlreadyOriginal { version: String },
    SkippedNoBackup { version: String },
    SkippedUnknown { version: String, reason: String },
}

fn find_valid_backup(app_dir: &Path, version: &str) -> Result<Option<(PathBuf, Vec<u8>)>, String> {
    let mut candidates = vec![backup_dir_for(app_dir, version).join("language_server.original")];
    for cand in legacy_backup_candidates(app_dir, version) {
        if !candidates.contains(&cand) {
            candidates.push(cand);
        }
    }
    let mut saw_file = false;
    let mut last_err = None;
    for path in candidates {
        if !path.is_file() {
            continue;
        }
        saw_file = true;
        match read_all_shared_retry(&path) {
            Ok(bytes) => match validate_backup_bytes(&path, &bytes) {
                Ok(_) => return Ok(Some((path, bytes))),
                Err(err) => last_err = Some(err),
            },
            Err(err) => last_err = Some(friendly_io_error("Не удалось прочитать резервную копию", &err)),
        }
    }
    if saw_file {
        Err(last_err.unwrap_or_else(|| "Найденная резервная копия повреждена.".to_owned()))
    } else {
        Ok(None)
    }
}

/// Lightweight streaming check (no full-file RAM load) for whether restoring original files would modify disk.
pub fn restore_would_modify_binary(app_dir: &Path) -> Result<bool, String> {
    let (_exe, server) = validate_app_dir(app_dir)?;
    let version = app_version(app_dir);
    let report = inspect_file_retry(&server)
        .map_err(|e| friendly_io_error("Не удалось прочитать language_server.exe", &e))?;
    if !matches!(report.status(), "patched" | "mixed") {
        return Ok(false);
    }
    let mut candidates = vec![backup_dir_for(app_dir, &version).join("language_server.original")];
    for cand in legacy_backup_candidates(app_dir, &version) {
        if !candidates.contains(&cand) {
            candidates.push(cand);
        }
    }
    for path in candidates {
        if !path.is_file() {
            continue;
        }
        if let Ok(r) = inspect_file_retry(&path) {
            if r.status() == "original" {
                return Ok(true);
            }
        }
    }
    Ok(false)
}

pub fn restore_original(app_dir: &Path) -> Result<RestoreOutcome, String> {
    let (_exe, server) = validate_app_dir(app_dir)?;
    let version = app_version(app_dir);
    let report = inspect_file_retry(&server)
        .map_err(|e| friendly_io_error("Не удалось прочитать language_server.exe", &e))?;

    match report.status() {
        "original" => Ok(RestoreOutcome::AlreadyOriginal { version }),
        "patched" | "mixed" => {
            let Some((_backup_path, orig_bytes)) = find_valid_backup(app_dir, &version)? else {
                return Ok(RestoreOutcome::SkippedNoBackup { version });
            };
            win::check_free_space(&server, orig_bytes.len() as u64 + 16 * 1024 * 1024)?;

            win::stop_processes_in_dir(app_dir).map_err(|e| e.to_string())?;
            write_and_verify_atomic(&orig_bytes, &server, "original")?;
            Ok(RestoreOutcome::Restored { version })
        }
        _ => Ok(RestoreOutcome::SkippedUnknown {
            version,
            reason: report.describe_unknown(),
        }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn build_fake_pe64(payload: &[u8]) -> Vec<u8> {
        let mut buf = vec![0u8; 4096];
        buf[0..2].copy_from_slice(b"MZ");
        let pe = 0x80usize;
        buf[60..64].copy_from_slice(&(pe as u32).to_le_bytes());
        buf[pe..pe + 4].copy_from_slice(b"PE\0\0");
        buf[pe + 4..pe + 6].copy_from_slice(&0x8664u16.to_le_bytes());
        buf[pe + 6..pe + 8].copy_from_slice(&1u16.to_le_bytes());
        buf[pe + 20..pe + 22].copy_from_slice(&240u16.to_le_bytes());
        buf[pe + 24..pe + 26].copy_from_slice(b"\x0b\x02");
        let sec = pe + 24 + 240;
        buf[sec + 16..sec + 20].copy_from_slice(&512u32.to_le_bytes());
        buf[sec + 20..sec + 24].copy_from_slice(&512u32.to_le_bytes());
        buf.extend_from_slice(payload);
        buf
    }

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
    fn count_once_across_chunk_boundaries() {
        for end in 0..64 {
            let mut input = vec![0; SCAN_CHUNK + end];
            input.extend_from_slice(b"inexigible,proto3,oneof");
            let r = scan(&input[..]).unwrap();
            assert!(r.info);
            assert_eq!(r.changed, 1);
        }
    }

    #[test]
    fn patch_and_restore_uses_sibling_russki_folder() {
        let tmp = tempfile::tempdir().unwrap();
        let app_dir = tmp.path().join("Antigravity");
        let bin_dir = app_dir.join(r"resources\bin");
        fs::create_dir_all(&bin_dir).unwrap();
        let sentinel_asar = b"OFFICIAL_RU_ASAR_DO_NOT_TOUCH";
        fs::write(app_dir.join("Antigravity.exe"), b"MZ_MOCK_EXE").unwrap();
        fs::write(app_dir.join(r"resources\app.asar"), sentinel_asar).unwrap();

        let original_pe = build_fake_pe64(
            b"antigravity language_server ineligible_reason ineligible_tiers ineligible,proto3,oneof",
        );
        let server_path = bin_dir.join("language_server.exe");
        fs::write(&server_path, &original_pe).unwrap();

        let expected_sibling = tmp.path().join("Antigravity Russki");
        assert_eq!(patcher_dir(&app_dir), expected_sibling);

        let out1 = ensure_patched(&app_dir).unwrap();
        assert!(!out1.already_patched);
        assert_eq!(out1.replacements, 3);
        assert_eq!(inspect_file(&server_path).unwrap().status(), "patched");
        assert!(
            expected_sibling
                .join("backups")
                .join(&out1.version)
                .join("language_server.original")
                .is_file()
        );
        assert_eq!(fs::read(app_dir.join(r"resources\app.asar")).unwrap(), sentinel_asar);

        let out2 = ensure_patched(&app_dir).unwrap();
        assert!(out2.already_patched);

        match restore_original(&app_dir).unwrap() {
            RestoreOutcome::Restored { .. } => {}
            _ => panic!("expected Restored"),
        }
        assert_eq!(fs::read(&server_path).unwrap(), original_pe);
        assert_eq!(fs::read(app_dir.join(r"resources\app.asar")).unwrap(), sentinel_asar);
    }
}
