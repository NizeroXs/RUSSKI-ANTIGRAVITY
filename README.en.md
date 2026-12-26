<div align="center">

<h1>Russki Antigravity</h1>

<p><strong>Standalone Rust auto-patcher for Antigravity region checks (Windows 10/11 x64)</strong></p>

<p>
  <a href="https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest">
    <img src="https://img.shields.io/badge/Download-Russki_Antigravity_v3.0.0-0A84FF?style=for-the-badge&logo=github&logoColor=white" alt="Download Russki Antigravity">
  </a>
  <img src="https://img.shields.io/badge/Rust-376_KB_EXE_%7C_174_KB_7z-orange?style=for-the-badge&logo=rust&logoColor=white" alt="Rust EXE size">
  <img src="https://img.shields.io/badge/Background-0%25_CPU_%2F_0_MB_RAM-30D158?style=for-the-badge" alt="Zero background">
  <img src="https://img.shields.io/badge/Windows-10%20%2F%2011%20x64-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="Windows 10/11 x64">
</p>

<p>
  <a href="README.md">Русский</a> ·
  <a href="README.en.md">English</a>
</p>

</div>

![Russki Antigravity UI](assets/preview.png)

Install once and forget: a single standalone Rust executable (`~376 KB`, archive `~174 KB`, **no `Data` folder**), zero background processes, no version/SHA-256 lock, and no network dependency. Official Antigravity localization (`app.asar`) is left untouched.

## How it works

- **Zero background usage, no extra shortcuts:** registers a scoped **Windows Image File Execution Options (IFEO)** hook (`UseFilter = 1` + `FilterFullPath` targeting only your `Antigravity.exe`). Intercepts launches from Desktop, Start Menu, taskbar, terminal, `antigravity://`, and auto-updater restarts while instantly bypassing Electron child processes (`--type=...`, `ELECTRON_RUN_AS_NODE`).
- **Stored right next to Antigravity:** places `RusskiAuto.exe`, `backups\<version>\language_server.original`, and `cache\` in the sibling folder **`<FolderName> Russki`** (e.g., `Antigravity Russki` next to `Antigravity`), protecting them even if an updater wipes the `Antigravity` folder.
- **Version-independent content scan (~66 ms on 244.2 MB):** single-pass `memchr::memmem` scanner validates the PE64/ARM64 header and required markers (`antigravity`, `language_server`, `_reason`, `_tiers`, `,proto3,oneof`). Silently patches `ineligible` → `inexigible` in memory, verifies the result before writing, and swaps atomically via `ReplaceFileW`.
- **Silent on success, clear on failure:** opens the **iOS 27 Liquid Glass** window only when there is an error or unrecognized file structure, showing the exact cause and a **`GitHub ↗`** button to check for updates.
- **Maximally optimized:** uses native Windows `bcrypt.dll` (SHA-256) and `ntdll.dll` (`XPRESS_HUFF`) instead of extra crates, extracts window icons straight from `.rsrc`, and ships as a `7-Zip LZMA` archive (`174 KB`).

## Install / Restore

1. Download **`RUSSKI-ANTIGRAVITY-Auto-Windows-x64.7z`** from the [latest release](https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest), extract `Russki Antigravity.exe`, and launch it.
2. Click **«Установить и включить автопатч»** and approve the one-time UAC prompt.
3. To uninstall and restore the original `language_server.exe` (keeping `app.asar` untouched), run the app and click **«Восстановить»**.

## Build

```powershell
cd auto
cargo test --locked
cargo build --release --locked --bins
```

See [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md). Patching `language_server.exe` modifies a signed binary and access to Google services still depends on Google account checks and network/VPN conditions.
