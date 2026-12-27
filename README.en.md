<div align="center">

<h1>Russki Antigravity</h1>

<p><strong>Standalone Rust auto-patcher for Antigravity region checks (Windows 10/11 x64)</strong></p>

<p>
  <a href="https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest">
    <img src="https://img.shields.io/badge/Download-Russki_Antigravity_v3.1.1-0A84FF?style=for-the-badge&logo=github&logoColor=white" alt="Download Russki Antigravity">
  </a>
  <img src="https://img.shields.io/badge/Rust-491_KiB_EXE_%7C_227_KiB_7z-orange?style=for-the-badge&logo=rust&logoColor=white" alt="Rust EXE size">
  <img src="https://img.shields.io/badge/Background-0%25_CPU_%2F_0_MB_RAM-30D158?style=for-the-badge" alt="Zero background">
  <img src="https://img.shields.io/badge/Windows-10%20%2F%2011%20x64-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="Windows 10/11 x64">
</p>

<p>
  <a href="README.md">Русский</a> ·
  <a href="README.en.md">English</a>
</p>

</div>

![Russki Antigravity UI](assets/preview.png)

**Automatic patch checks after Antigravity updates.** The launcher checks local files, reapplies the patch if needed and exits after starting the app. Official localization stays intact.

## How it works

- Start Antigravity from a configured desktop or Start menu shortcut. Direct launches, taskbar pins, links and restarts initiated by the updater can skip the check.
- If Antigravity is already open, the launcher leaves the session alone. Close it fully and reopen via a configured shortcut to apply a pending patch.
- The check works offline. A change to the file structure may require a new patcher. The patcher does not download new versions of itself. **«Обновить патчер»** installs the copy you opened.
- The **Antigravity Russki** folder sits next to the Antigravity folder and stores the launcher, backups and cache.

## Install / Restore

1. Download **`RUSSKI-ANTIGRAVITY-Auto-Windows-x64.7z`** from the [latest release](https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest), extract `Russki Antigravity.exe`, and launch it.
2. Click **«Установить патчер»** on first install or **«Обновить патчер»** to update (no UAC needed for normal install; UAC is only requested to remove a leftover v3.0.0 IFEO hook after saving a `.reg` backup).
3. If upgrading from v3.0.0 with a broken IFEO hook, click **«Исправить запуск»** to remove IFEO while keeping your patch, Russian localization, backups, and chats.
4. Click **«Восстановить»** to choose **«Только запуск»** (launch repair only) or **«Файлы + запуск»** (also restores `language_server.original`, leaving `app.asar` untouched).

## Build

```powershell
cd auto
cargo test --locked
cargo build --release --locked --bins
```

See [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md). Patching `language_server.exe` modifies a signed binary and access to Google services still depends on Google account checks and network/VPN conditions.
