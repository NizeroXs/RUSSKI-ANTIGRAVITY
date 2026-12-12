<div align="center">

<h2>🍎 macOS 또는 🐧 Linux를 사용 중이신가요?</h2>

<p>
  <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">
    <img src="https://img.shields.io/badge/Download_for_macOS-SourceForge-0071E3?style=for-the-badge&logo=apple&logoColor=white" alt="Open Antigravity Patcher by AvenCores (SourceForge)" height="38">
  </a>
</p>

<p><sub><strong>🍎 macOS (Open Antigravity Patcher by AvenCores):</strong> 원본 GitHub 페이지는 현재 접속할 수 없으며(404), <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">SourceForge</a>에서 다운로드할 수 있습니다.<br>Mac용 대안: <a href="https://github.com/RendeRR/antigravity-patcher">RendeRR</a> · <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher">QNIX-Dev</a> · <a href="https://github.com/pdnczone/open-antigravity-patcher">pdnczone</a> · <a href="https://github.com/cu-e/antigravity-region-fix">cu-e</a> · <a href="https://github.com/etosheartem/ag-repatch">ag-repatch</a></sub></p>

<p><sub><strong>🐧 Linux (지역 제한 우회를 위한 가장 간단한 패처):</strong><br>
• <a href="https://github.com/dalroot/antigravity-cleaner"><strong>dalroot/antigravity-cleaner</strong></a> — 종속성 없는 사전 빌드 바이너리 또는 한 줄 명령어로 설치 (<code>curl -fsSL https://raw.githubusercontent.com/dalroot/antigravity-cleaner/main/install.sh | bash</code>)<br>
• <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher"><strong>QNIX-Dev/eligibility-antigravity-patcher</strong></a> — 서드파티 라이브러리 없는 간단한 Python 스크립트 (시스템에서 Antigravity를 자동으로 찾음)<br>
• <a href="https://github.com/RendeRR/antigravity-patcher"><strong>RendeRR/antigravity-patcher</strong></a> — 단일 Python 스크립트 (<code>python3 antigravity_patcher.py patch</code>)</sub></p>

</div>

<sub><em>안내된 macOS 및 Linux 프로젝트는 독립적인 제3자 개발 프로젝트입니다.</em></sub>

<hr>

# Antigravity 지역 패치 및 러시아어 번역

[Русский](README.md) · [English](README.en.md) · [Беларуская](README.be.md) · [简体中文](README.zh-CN.md) · [فارسی](README.fa.md) · [العربية](README.ar.md) · [Español](README.es.md) · [한국어](README.ko.md) · [မြန်မာ](README.my.md) · [پښتو](README.ps.md)

이 패키지는 **Windows 10 및 Windows 11 (x64)**용 **Antigravity App 2.40.0**을 지원합니다. 지역 패치만 설치(`Patch`)하거나 러시아어 UI 번역과 함께 설치(`Patch-RU`)할 수 있습니다. 설치 프로그램은 선명한 **iOS 27 Liquid Glass** 스타일과 OLED 행성 배경을 적용했으며, 시작 시 Antigravity 경로를 자동으로 감지하고(찾지 못하면 폴더를 수동 선택하는 메뉴를 표시함) 재설치, 버전 전환(`Patch` ↔ `Patch-RU`) 및 전체 롤백을 지원합니다.

> **지원되지 않는 국가의 사용자 안내:** 일반적으로 작동하는 VPN이 필요합니다. Google 공식 Antigravity 지원 목록에는 러시아, 벨라루스, 중국 본토, 이란, 시리아, 아프가니스탄, 북한, 미얀마, 쿠바가 포함되어 있지 않습니다(홍콩, 마카오, 대만은 별도 표기). Google은 계정 국가와 위치를 모두 확인하며, 계정 작동 및 모델 응답 여부는 Google의 확인에 달려 있습니다. [Google 지원 목록](https://antigravity.google/docs/faq).

## 후원

🌐 Gemini, NotebookLM 및 Antigravity용 VPN입니다. 이 서비스는 허용 목록(allowlist), 다수의 서버, 그리고 Epic Games Store 지역 변경 지원을 제공합니다. Antigravity 및 위 서비스들과의 작동이 검증되었으며 정상 작동을 보장합니다.

- [Telegram 봇 열기](https://t.me/Geodema_bot?start=p_aa8d022b)
- [VPN 웹사이트 열기](https://magnit.help/paa8d022b)

## 다운로드 파일 선택

각 릴리스의 **Assets** 섹션에는 **Windows 10 / 11**용 아카이브 4개가 제공됩니다:

| 시스템 | 지역 패치만 | 패치 및 러시아어 번역 |
| --- | --- | --- |
| Windows 11 / 10 (x86-64 / AMD64) | `Antigravity-Patch-2.40.0-Windows-x64.zip` | `Antigravity-Patch-RU-2.40.0-Windows-x64.zip` |

추가 종속성은 필요하지 않으며 필요한 모든 항목이 아카이브에 포함되어 있습니다.

## 설치 방법

1. [릴리스 페이지](https://github.com/NizeroXs/antigravity-ru-patcher/releases/latest)를 엽니다.
2. **지역 패치만**(`Patch`) 또는 **패치와 러시아어 번역**(`Patch-RU`) 아카이브를 다운로드합니다.
3. Antigravity를 종료합니다.
4. **ZIP 압축 파일을 별도 폴더에 완전히 압축 해제**합니다(ZIP 우클릭 → **모두 추출**).
5. 압축 해제 폴더에서 **УСТАНОВИТЬ.vbs**를 실행합니다. 시작 시 Antigravity 폴더를 자동으로 찾으며, 찾지 못한 경우 수동 선택 메뉴가 표시됩니다(또는 **Выбрать…** 버튼 사용). 이후 **Установить**를 누릅니다.
6. 성공 메시지가 표시되면 Antigravity를 실행합니다.

Google은 러시아, 벨라루스, 북한 등을 지원 국가로 분류하지 않습니다. VPN과 패치는 공식 접근 방식이 아니며 모델 접근은 Google의 계정 및 서비스 확인에 따라 결정됩니다. [Antigravity 공식 FAQ](https://antigravity.google/docs/faq).

## 원본 복원

Antigravity를 종료한 뒤 압축 해제한 폴더에서 **УСТАНОВИТЬ.vbs**를 다시 실행하고 **Восстановить**를 누릅니다. 설치 시 생성된 원본 파일의 전체 백업으로 복원됩니다.

## 호환성 및 검증 현황

- 모델 이름(`Claude`, `Opus`, `Sonnet`, `Gemini`)은 영어로 유지되며 러시아어 UI에서는 **«Оркестратор»**를 사용합니다. 계정 로그인 및 모델 액세스 성공은 보장되지 않습니다.
- 내장된 [`installer/Conflicts.ps1`](installer/Conflicts.ps1) 도구(**«Старые моды…»** 버튼)는 알려진 구형 AG Unlocker / NRPT DNS 규칙 / `AG_LS_PROXY` / 표시된 `hosts` 블록 흔적을 탐지하며 명시적 확인과 자동 백업 후에만 제거합니다(VPN 및 확인되지 않은 시스템 설정은 건드리지 않습니다).
- 2.40.0 버전에서 지역 패치는 `language_server.exe` 내 **30개**의 `ineligible` 문자열을 동일 길이 문자열로 대체합니다(단일 바이트 패치가 아니며, 일부는 할당량/요금제와 관련되어 부작용이 완전히 규명되지 않았습니다). `Patch-RU`는 `app.asar`에 번역 엔진과 사전을 추가합니다. 외부 사이트, 서드파티 플러그인 및 서버 메시지는 영어로 남을 수 있습니다.

## 출처

번역에 사용한 프로젝트와 저작자, 라이선스는 [러시아어 문서](README.md#благодарности-и-исходные-проекты)를 참고하세요. 원본 라이선스는 `localization/upstream`에 있습니다.
