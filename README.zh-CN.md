<div align="center">

<h2>🍎 正在使用 macOS 或 🐧 Linux？</h2>

<p>
  <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">
    <img src="https://img.shields.io/badge/Download_for_macOS-SourceForge-0071E3?style=for-the-badge&logo=apple&logoColor=white" alt="Open Antigravity Patcher by AvenCores (SourceForge)" height="38">
  </a>
</p>

<p><sub><strong>🍎 macOS (Open Antigravity Patcher by AvenCores)：</strong>原 GitHub 页面当前不可用（404），请前往 <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">SourceForge</a> 下载。<br>Mac 替代方案：<a href="https://github.com/RendeRR/antigravity-patcher">RendeRR</a> · <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher">QNIX-Dev</a> · <a href="https://github.com/pdnczone/open-antigravity-patcher">pdnczone</a> · <a href="https://github.com/cu-e/antigravity-region-fix">cu-e</a> · <a href="https://github.com/etosheartem/ag-repatch">ag-repatch</a></sub></p>

<p><sub><strong>🐧 Linux（最简单的地区限制绕过补丁工具）：</strong><br>
• <a href="https://github.com/dalroot/antigravity-cleaner"><strong>dalroot/antigravity-cleaner</strong></a> — 无需依赖的预编译二进制文件，或使用一行命令安装（<code>curl -fsSL https://raw.githubusercontent.com/dalroot/antigravity-cleaner/main/install.sh | bash</code>）<br>
• <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher"><strong>QNIX-Dev/eligibility-antigravity-patcher</strong></a> — 无需第三方库的简单 Python 脚本（自动查找系统中的 Antigravity）<br>
• <a href="https://github.com/RendeRR/antigravity-patcher"><strong>RendeRR/antigravity-patcher</strong></a> — 单个 Python 脚本（<code>python3 antigravity_patcher.py patch</code>）</sub></p>

</div>

<sub><em>上述 macOS 和 Linux 项目均为独立的第三方项目。</em></sub>

<hr>

# Antigravity 地区补丁和俄语界面翻译

[Русский](README.md) · [English](README.en.md) · [Беларуская](README.be.md) · [简体中文](README.zh-CN.md) · [فارسی](README.fa.md) · [العربية](README.ar.md) · [Español](README.es.md) · [한국어](README.ko.md) · [မြန်မာ](README.my.md) · [پښتو](README.ps.md)

本项目适用于 **Windows 10 和 Windows 11（x64）** 上的 **Antigravity App 2.40.0**。您可以单独安装地区补丁（`Patch`），也可以同时安装地区补丁与俄语界面翻译（`Patch-RU`）。安装程序采用高清透亮 **iOS 27 Liquid Glass** 界面与经典 OLED 星球背景，启动时会自动检测 Antigravity 安装路径（若未找到则会弹出提示菜单供您手动选择文件夹），支持重复安装、版本切换（`Patch` ↔ `Patch-RU`）和完整回滚。仅提供 Windows x64 安装包。

> **致未受支持地区的用户：** 通常需要可用的 VPN。Google 官方 Antigravity 支持列表目前不包含中国大陆、俄罗斯、白俄罗斯、伊朗、叙利亚、阿富汗、朝鲜、缅甸和古巴（香港、澳门和台湾在列表中单独列出）。Google 会检查账号归属国家/地区和当前位置，账号及模型响应是否可用取决于 Google 的审核。[Google 支持列表](https://antigravity.google/docs/faq)。

## 赞助商

🌐 面向 Gemini、NotebookLM 和 Antigravity 的 VPN。该服务提供白名单、多个服务器节点，并支持更改 Epic Games Store 地区。其与 Antigravity 及上述服务的兼容性已经过验证，保证可用。

- [打开 Telegram 机器人](https://t.me/Geodema_bot?start=p_aa8d022b)
- [打开 VPN 网站](https://magnit.help/paa8d022b)

## 下载文件说明

每个版本的 **Assets** 中提供以下四个 **Windows 10 / 11** 压缩包：

| 系统 | 仅地区补丁 | 补丁与俄语界面 |
| --- | --- | --- |
| Windows 11 / 10 (x86-64 / AMD64) | `Antigravity-Patch-2.40.0-Windows-x64.zip` | `Antigravity-Patch-RU-2.40.0-Windows-x64.zip` |

无需任何额外依赖，所需全部文件均已包含在压缩包内。

## 安装步骤

1. 打开 [发布页面](https://github.com/NizeroXs/antigravity-ru-patcher/releases/latest)。
2. 下载**仅地区补丁**（`Patch`）或**补丁与俄语翻译**（`Patch-RU`）压缩包。
3. 关闭 Antigravity。
4. **完整解压 ZIP 压缩包**到独立文件夹（右键 ZIP → **全部解压缩**，不要直接在压缩包内运行）。
5. 运行解压文件夹中的 **УСТАНОВИТЬ.vbs**。程序会在启动时自动查找 Antigravity 路径；若未找到，将显示提示菜单请您手动选择文件夹（或使用 **Выбрать…** 按钮），随后点击 **Установить**。
6. 提示成功后启动 Antigravity。

Google 并不支持中国大陆、俄罗斯和白俄罗斯等地区。VPN 和补丁均非官方访问方式，账号登录与模型访问完全取决于 Google 的账号及服务检查。[Antigravity 官方 FAQ](https://antigravity.google/docs/faq)。

## 恢复原文件

关闭 Antigravity，重新运行解压目录中的 **УСТАНОВИТЬ.vbs** 并点击 **Восстановить**。程序会使用安装时创建的完整备份恢复原文件。

## 兼容性与测试情况

- 模型名称（`Claude`、`Opus`、`Sonnet`、`Gemini`）保持英文，俄语界面统一使用 **«Оркестратор»**。不保证账号登录或模型访问一定成功。
- 内置旧补丁检测工具 [`installer/Conflicts.ps1`](installer/Conflicts.ps1)（**«Старые моды…»** 按钮）可识别已知旧版 AG Unlocker / NRPT DNS 规则 / `AG_LS_PROXY` / 标记的 `hosts` 块，仅在您明确确认后带备份移除；不会删除 VPN 或来源不明的系统配置。

## 工作原理

2.40.0 版本的地区补丁会替换本地 `language_server.exe` 中 **30 处** `ineligible` 为等长字符串（而非整个文件中的单个字节；其中部分与配额和套餐相关，潜在影响尚未完全明确），并在修改前保存备份。`Patch-RU` 会将词典和翻译引擎注入 `app.asar`（涵盖界面、对话框、配额及模型组配额提示），不修改您的项目或对话数据。外部网站、第三方插件和服务端消息可能仍显示英文。

## 致谢

俄语本地化使用了 [antigravity-i18n](https://github.com/wadewu-ml/antigravity-i18n/tree/44ff735)、[antigravity-ru](https://github.com/SPIDIKSY/antigravity-ru/tree/ea31985) 和 [antigravity-features-v2](https://github.com/WiseYaroslav28/antigravity-features-v2/tree/0af86c9) 的引擎与词典。[Antigravity Chinese Localization](https://github.com/antigravity-cn-community/Antigravity-Chinese-Localization/tree/e66b515) 提供了源字符串及本地化思路。部分补充文本最初使用 [Argos Translate](https://github.com/argosopentech/argospm-index) 在本地生成草稿，之后进行了编辑。上游许可证位于 `localization/upstream`。
