<div align="center">

<h2>🍎 Using macOS or 🐧 Linux?</h2>

<p>
  <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">
    <img src="https://img.shields.io/badge/Download_for_macOS-SourceForge-0071E3?style=for-the-badge&logo=apple&logoColor=white" alt="Open Antigravity Patcher by AvenCores (SourceForge)" height="38">
  </a>
</p>

<p><sub><strong>🍎 macOS (Open Antigravity Patcher by AvenCores):</strong> the original GitHub page is currently unavailable (404); download on <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">SourceForge</a>.<br>Mac alternatives: <a href="https://github.com/RendeRR/antigravity-patcher">RendeRR</a> · <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher">QNIX-Dev</a> · <a href="https://github.com/pdnczone/open-antigravity-patcher">pdnczone</a> · <a href="https://github.com/cu-e/antigravity-region-fix">cu-e</a> · <a href="https://github.com/etosheartem/ag-repatch">ag-repatch</a></sub></p>

<p><sub><strong>🐧 Linux (the simplest patchers to bypass the regional restriction):</strong><br>
• <a href="https://github.com/dalroot/antigravity-cleaner"><strong>dalroot/antigravity-cleaner</strong></a> — ready-to-use binary with no dependencies, or one-command install (<code>curl -fsSL https://raw.githubusercontent.com/dalroot/antigravity-cleaner/main/install.sh | bash</code>)<br>
• <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher"><strong>QNIX-Dev/eligibility-antigravity-patcher</strong></a> — simple Python script with no third-party libraries (automatically finds Antigravity on your system)<br>
• <a href="https://github.com/RendeRR/antigravity-patcher"><strong>RendeRR/antigravity-patcher</strong></a> — single Python script (<code>python3 antigravity_patcher.py patch</code>)</sub></p>

</div>

<sub><em>The listed macOS and Linux projects are independent third-party developments.</em></sub>

<hr>

# Antigravity Russian translation and regional patch

[Русский](README.md) · [English](README.en.md) · [Беларуская](README.be.md) · [简体中文](README.zh-CN.md) · [فارسی](README.fa.md) · [العربية](README.ar.md) · [Español](README.es.md) · [한국어](README.ko.md) · [မြန်မာ](README.my.md) · [پښتو](README.ps.md)

This kit targets **Antigravity App 2.40.0** on **Windows 10 and 11 (x64)**. Install the regional patch alone (`Patch`) or with the Russian interface translation (`Patch-RU`). The installer features a refractive **iOS 27 Liquid Glass** UI over an OLED planet backdrop, automatically detects the Antigravity path (or lets you pick it manually), and supports repeat installs, variant switching (`Patch` ↔ `Patch-RU`), and rollback. Only Windows x64 Antigravity builds are included.

> **For users in unsupported countries:** a working VPN is usually required. Google's official Antigravity list does not include Russia, Belarus, mainland China, Iran, Syria, Afghanistan, North Korea, Myanmar, or Cuba. Google checks both account country and location. Successful account operation and model responses depend on Google's checks. [Google's list](https://antigravity.google/docs/faq).

## Sponsor

🌐 VPN for Gemini, NotebookLM and Antigravity. According to the sponsor, the service offers allowlists and many servers; compatibility with Antigravity has not been independently checked.

- [Open the Telegram bot](https://t.me/Geodema_bot?start=p_aa8d022b)
- [Open the VPN website](https://magnit.help/paa8d022b)

## Which file to download

Two archives are included for version 2.40.0 in **Assets**. Check your computer architecture under Settings → System → About → System type:

| System | Regional patch only | Patch and Russian language |
| --- | --- | --- |
| Windows 11 / 10 (x86-64 / AMD64) | `Antigravity-Patch-2.40.0-Windows-x64.zip` | `Antigravity-Patch-RU-2.40.0-Windows-x64.zip` |

No additional dependencies are required—everything needed is bundled in the archive.

## Installation

1. Open the [releases page](https://github.com/NizeroXs/antigravity-ru-patcher/releases/latest).
2. Download the **patch-only** archive (`Patch`) or the **patch with Russian translation** archive (`Patch-RU`).
3. Close Antigravity.
4. **Fully extract the ZIP archive** into a separate folder (right-click the ZIP → **Extract All**; do not run files directly from inside the archive).
5. Open the extracted folder and launch **УСТАНОВИТЬ.vbs**. The installer automatically locates Antigravity; if it is not found, a menu appears prompting you to select the folder manually (or click **Выбрать…**). Then click **Установить**.
6. Once the success message appears, start Antigravity.

Google does not list Russia or Belarus as supported countries. VPN and this patch are not an official access method, and access to models depends on Google's account and service checks. [Antigravity FAQ](https://antigravity.google/docs/faq).

## Restore the original files

Close Antigravity, launch **УСТАНОВИТЬ.vbs** again from the extracted folder, and click **Восстановить**. Full backups of the original files created during installation are used for rollback.

## Compatibility and verification

- **Windows x64:** verified on an isolated copy (auto-detection, Liquid Glass UI, install, repeat install, variant switch, rollback, and read-only rejection).
- Model names (`Claude`, `Opus`, `Sonnet`, `Gemini`) stay in their original form; reasoning levels in the picker and selected-model label are translated as **«Высокий»** and **«Экстра»**. The Russian term for Orchestrator is **«Оркестратор»**. Third-party sites, plugins, and server messages may stay untranslated.
- Account access and model responses depend on Google checks and are **not guaranteed**.

## Traces of older patches

The installer (`installer/Conflicts.ps1`, accessible via the **«Старые моды…»** button) can detect known AG Unlocker / DNS-patch traces: scheduled tasks, marked NRPT DNS rules, `AG_LS_PROXY`, a marked `hosts` block, and `AGUnlocker\ag_dns.exe`. It lists detected items, creates automatic backups, and removes selected entries only after explicit confirmation; VPN clients and unverified files or network settings are never removed.

## How it works

In version 2.40.0, the regional patch replaces **30 occurrences** of `ineligible` (not a single byte across the binary) in the local `language_server.exe` with an equal-length string. Some occurrences are related to quotas and plans, so possible side effects are not fully known. The installer verifies the version, original hash, and patched output, keeping the original file for rollback.

In the translation build (`Patch-RU`), the localizer adds a dictionary and translation engine to the installed application's `app.asar` (including translation of dialogs, quotas, and model group quota tooltips/hints). The original is preserved for restoration. Your project and conversation data are not modified.

## Credits and upstream projects

The Russian localization uses the engine and dictionaries from [antigravity-i18n](https://github.com/wadewu-ml/antigravity-i18n/tree/44ff735), [antigravity-ru](https://github.com/SPIDIKSY/antigravity-ru/tree/ea31985), and [antigravity-features-v2](https://github.com/WiseYaroslav28/antigravity-features-v2/tree/0af86c9). [Antigravity Chinese Localization](https://github.com/antigravity-cn-community/Antigravity-Chinese-Localization/tree/e66b515) was used as a source of string lists and localization ideas. Drafts for some additional strings were generated locally using an [Argos Translate](https://github.com/argosopentech/argospm-index) model and refined with editorial edits.

Upstream license texts are stored in `localization/upstream`.
