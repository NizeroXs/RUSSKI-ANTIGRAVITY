<div align="center">

<h1>Russki Antigravity</h1>

<p><strong>Standalone Rust auto-patcher for Antigravity region checks (Windows 10/11 x64)</strong></p>

<p>
  <a href="https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest">
    <img src="https://img.shields.io/badge/Download-Russki_Antigravity_v3.1.0-0A84FF?style=for-the-badge&logo=github&logoColor=white" alt="Download Russki Antigravity">
  </a>
  <img src="https://img.shields.io/badge/Rust-499_KB_EXE_%7C_230_KB_7z-orange?style=for-the-badge&logo=rust&logoColor=white" alt="Rust EXE size">
  <img src="https://img.shields.io/badge/Background-0%25_CPU_%2F_0_MB_RAM-30D158?style=for-the-badge" alt="Zero background">
  <img src="https://img.shields.io/badge/Windows-10%20%2F%2011%20x64-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="Windows 10/11 x64">
</p>

<p>
  <a href="README.md">Русский</a> ·
  <a href="README.en.md">English</a>
</p>

</div>

![Russki Antigravity UI](assets/preview.png)

Install once and forget: a single standalone Rust executable (`~499 KB`, archive `~230 KB`, **no `Data` folder**), zero background processes, no version/SHA-256 lock, and no network dependency. Official Antigravity localization (`app.asar`) is left untouched.

## How it works

- **Safe launch without IFEO or background processes:** v3.0.0's `HKLM\...\Image File Execution Options\Antigravity.exe` Debugger hook broke Chromium's sandbox (`exitCode=57`, `SBOX_ERROR_CANNOT_WRITE_VARIABLE_VALUE`). IFEO installation is **completely removed**. Only **Start Menu** (recursive, including subfolders) and **Desktop** (OneDrive-aware) shortcuts are handled: existing Antigravity shortcuts are wrapped, and a `Russki Antigravity` shortcut (with the Russki Antigravity icon) is added on Desktop (and in Start Menu if no Antigravity shortcut exists there). `antigravity://`, taskbar pins, and raw `Antigravity.exe` are left untouched. Every shortcut runs `RusskiAuto.exe --launch` (~112 ms) and launches the real `Antigravity.exe` directly via `CreateProcessW(..., dwCreationFlags = 0)`.
- **Stored right next to Antigravity:** places `RusskiAuto.exe`, `backups\<version>\language_server.original`, and `cache\` in the sibling folder **`<FolderName> Russki`** (e.g., `Antigravity Russki` next to `Antigravity`), protecting them even if an updater wipes the `Antigravity` folder.
- **Version-independent content scan (~66 ms on 244.2 MB):** single-pass `memchr::memmem` scanner validates the PE64/ARM64 header and required markers (`antigravity`, `language_server`, `_reason`, `_tiers`, `,proto3,oneof`). Silently patches `ineligible` → `inexigible` in memory, verifies the result before writing, and swaps atomically via `ReplaceFileW`.
- **Silent on success, clear on failure:** opens the **iOS 27 Liquid Glass** window only when there is an error or unrecognized file structure, showing the exact cause and a **`GitHub ↗`** button to check for updates.
- **Maximally optimized:** uses native Windows `bcrypt.dll` (SHA-256) and `ntdll.dll` (`XPRESS_HUFF`) instead of extra crates, extracts window icons straight from `.rsrc`, and ships as a `7-Zip LZMA` archive (`230 KB`).

## Install / Restore

1. Download **`RUSSKI-ANTIGRAVITY-Auto-Windows-x64.7z`** from the [latest release](https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest), extract `Russki Antigravity.exe`, and launch it.
2. Click **«Установить автозапуск»** (no UAC needed for normal install; UAC is only requested to remove a leftover v3.0.0 IFEO hook after saving a `.reg` backup).
3. If upgrading from v3.0.0 with a broken IFEO hook, click **«Исправить запуск»** to remove IFEO while keeping your patch, Russian localization, backups, and chats.
4. Click **«Восстановить»** to choose **«Только запуск»** (launch repair only) or **«Файлы + запуск»** (also restores `language_server.original`, leaving `app.asar` untouched).

## Build

```powershell
cd auto
cargo test --locked
cargo build --release --locked --bins
```

See [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md). Patching `language_server.exe` modifies a signed binary and access to Google services still depends on Google account checks and network/VPN conditions.
