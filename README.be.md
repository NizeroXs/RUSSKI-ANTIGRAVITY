<div align="center">

<h2>🍎 Карыстаецеся macOS або 🐧 Linux?</h2>

<p>
  <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">
    <img src="https://img.shields.io/badge/%D0%A1%D0%BF%D0%B0%D0%BC%D0%BF%D0%B0%D0%B2%D0%B0%D1%86%D1%8C_%D0%B4%D0%BB%D1%8F_macOS-SourceForge-0071E3?style=for-the-badge&logo=apple&logoColor=white" alt="Open Antigravity Patcher by AvenCores (SourceForge)" height="38">
  </a>
</p>

<p><sub><strong>🍎 macOS (Open Antigravity Patcher by AvenCores):</strong> арыгінал на GitHub цяпер недаступны (404), спампаванне — на <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">SourceForge</a>.<br>Альтэрнатывы для Mac: <a href="https://github.com/RendeRR/antigravity-patcher">RendeRR</a> · <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher">QNIX-Dev</a> · <a href="https://github.com/pdnczone/open-antigravity-patcher">pdnczone</a> · <a href="https://github.com/cu-e/antigravity-region-fix">cu-e</a> · <a href="https://github.com/etosheartem/ag-repatch">ag-repatch</a></sub></p>

<p><sub><strong>🐧 Linux (самыя простыя патчары для абыходу рэгіёна):</strong><br>
• <a href="https://github.com/dalroot/antigravity-cleaner"><strong>dalroot/antigravity-cleaner</strong></a> — гатовы бінарнік без залежнасцей або ўсталяванне адной камандай (<code>curl -fsSL https://raw.githubusercontent.com/dalroot/antigravity-cleaner/main/install.sh | bash</code>)<br>
• <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher"><strong>QNIX-Dev/eligibility-antigravity-patcher</strong></a> — просты скрыпт на Python без іншых бібліятэк (сам знаходзіць Antigravity у сістэме)<br>
• <a href="https://github.com/RendeRR/antigravity-patcher"><strong>RendeRR/antigravity-patcher</strong></a> — адзін Python-скрыпт (<code>python3 antigravity_patcher.py patch</code>)</sub></p>

</div>

<sub><em>Пазначаныя праекты для macOS і Linux з'яўляюцца незалежнымі іншымі распрацоўкамі.</em></sub>

<hr>

# Патч рэгіёна і русіфікатар Antigravity

[Русский](README.md) · [English](README.en.md) · [Беларуская](README.be.md) · [简体中文](README.zh-CN.md) · [فارسی](README.fa.md) · [العربية](README.ar.md) · [Español](README.es.md) · [한국어](README.ko.md) · [မြန်မာ](README.my.md) · [پښتو](README.ps.md)

Камплект для **Antigravity App 2.40.0** на **Windows 10 і Windows 11 (x64)**. Можна ўсталяваць толькі рэгіянальны патч (`Patch`) або патч разам з рускім перакладам інтэрфейсу (`Patch-RU`). Усталёўшчык аформлены ў стылі **iOS 27 Liquid Glass** на OLED-фоне з планетай, аўтаматычна вызначае шлях да Antigravity пры запуску (а калі не знаходзіць — прапануе выбраць папку ўручную) і падтрымлівае паўторнае ўсталяванне, змену варыянта (`Patch` ↔ `Patch-RU`) і поўны адкат.

> **Для карыстальнікаў з непадтрымоўваных краін:** звычайна патрабуецца працоўны VPN. У афіцыйным спісе Antigravity адсутнічаюць Беларусь, Расія, мацерыковы Кітай, Іран, Сірыя, Афганістан, КНДР, М'янма і Куба. Google улічвае краіну ўліковага запісу і месцазнаходжанне. Паспяховая праца ўліковага запісу і адказы мадэляў залежаць ад праверкі Google. [Спіс Google](https://antigravity.google/docs/faq).

## Спонсар

🌐 VPN для Gemini, NotebookLM і Antigravity. Сэрвіс прапануе белыя спісы, мноства сервераў і падтрымку змены рэгіёна Epic Games Store. Працаздольнасць сэрвісу з Antigravity і вышэйзгаданымі сэрвісамі праверана і гарантавана працуе.

- [Адкрыць Telegram-бота](https://t.me/Geodema_bot?start=p_aa8d022b)
- [Адкрыць сайт VPN](https://magnit.help/paa8d022b)

## Які файл спампаваць

У раздзеле **Assets** кожнага рэлізу даступныя чатыры архівы для **Windows 10 / 11**:

| Сістэма | Толькі рэгіянальны патч | Патч і руская мова |
| --- | --- | --- |
| Windows 11 / 10 (x86-64 / AMD64) | `Antigravity-Patch-2.40.0-Windows-x64.zip` | `Antigravity-Patch-RU-2.40.0-Windows-x64.zip` |

Дадатковыя залежнасці не патрэбныя — усё неабходнае ўжо ў архіве.

## Усталяванне

1. Адкрыйце [старонку рэлізаў](https://github.com/NizeroXs/antigravity-ru-patcher/releases/latest).
2. Спампуйце архіў **толькі з патчам** (`Patch`) або **патч з русіфікатарам** (`Patch-RU`).
3. Закрыйце Antigravity.
4. **Цалкам распакуйце ZIP-архіў** у асобную папку (правая кнопка па ZIP → **«Выняць усё»**).
5. Запусціце **УСТАНОВИТЬ.vbs** з распакаванай папкі. Шлях да Antigravity вызначыцца аўтаматычна (калі ён не знойдзены, з'явіцца меню з прапановай выбраць папку ўручную; таксама даступна кнопка **«Выбрать…»**). Націсніце **«Установить»**.
6. Пасля паведамлення пра поспех запусціце Antigravity.

Google не адносіць Беларусь і Расію да падтрымоўваных краін. VPN і патч не з'яўляюцца афіцыйным спосабам доступу, а доступ да мадэляў залежыць ад праверкі ўліковага запісу і сэрвісу Google. [Даведка Antigravity](https://antigravity.google/docs/faq).

## Вярнуць арыгінал

Закрыйце Antigravity, зноў запусціце **УСТАНОВИТЬ.vbs** з распакаванай папкі і націсніце **«Восстановить»**. Для адкату выкарыстоўваюцца поўныя рэзервовыя копіі зыходных файлаў.

## Сумяшчальнасць і праверка

- Назвы мадэляў (`Claude`, `Opus`, `Sonnet`, `Gemini`) не перакладаюцца; выкарыстоўваецца слова **«Оркестратор»**. Паспяховы доступ да ўліковага запісу і мадэляў **не гарантаваны**.
- Убудаваны сродак [`installer/Conflicts.ps1`](installer/Conflicts.ps1) (кнопка **«Старые моды…»**) знаходзіць вядомыя сляды старых патчаў (AG Unlocker / DNS NRPT / `AG_LS_PROXY` / блок `hosts`) і прапануе выдаліць іх толькі пасля яўнага пацвярджэння з аўтаматычным стварэннем рэзервовых копій; VPN і неправераныя сістэмныя налады не выдаляюцца.
- Патч замяняе **30 уваходжанняў** `ineligible` у `language_server.exe` на радок той жа даўжыні (не адзін байт; частка звязана з квотамі, магчымыя наступствы поўнасцю не вывучаны). Зборка `Patch-RU` дадае слоўнік і рухавік перакладу ў `app.asar`. Знешнія сайты, іншыя плагіны і паведамленні сервера могуць застацца на англійскай мове.

## Крыніцы

Пра пераклад, аўтараў і ліцэнзіі зыходных праектаў глядзіце [рускую старонку](README.md#благодарности-и-исходные-проекты). Тэксты ліцэнзій захоўваюцца ў `localization/upstream`.
