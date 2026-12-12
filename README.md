<div align="center">

<h2>🍎 Используете macOS или 🐧 Linux?</h2>

<p>
  <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">
    <img src="https://img.shields.io/badge/%D0%A1%D0%BA%D0%B0%D1%87%D0%B0%D1%82%D1%8C_%D0%B4%D0%BB%D1%8F_macOS-SourceForge-0071E3?style=for-the-badge&logo=apple&logoColor=white" alt="Open Antigravity Patcher by AvenCores (SourceForge)" height="38">
  </a>
</p>

<p><sub><strong>🍎 macOS (Open Antigravity Patcher by AvenCores):</strong> оригинал на GitHub сейчас недоступен (404), скачивание — на <a href="https://sourceforge.net/projects/open-antigravity-patcher/files/">SourceForge</a>.<br>Альтернативы для Mac: <a href="https://github.com/RendeRR/antigravity-patcher">RendeRR</a> · <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher">QNIX-Dev</a> · <a href="https://github.com/pdnczone/open-antigravity-patcher">pdnczone</a> · <a href="https://github.com/cu-e/antigravity-region-fix">cu-e</a> · <a href="https://github.com/etosheartem/ag-repatch">ag-repatch</a></sub></p>

<p><sub><strong>🐧 Linux (самые простые патчеры для обхода региона):</strong><br>
• <a href="https://github.com/dalroot/antigravity-cleaner"><strong>dalroot/antigravity-cleaner</strong></a> — готовый бинарник без зависимостей или установка одной командой (<code>curl -fsSL https://raw.githubusercontent.com/dalroot/antigravity-cleaner/main/install.sh | bash</code>)<br>
• <a href="https://github.com/QNIX-Dev/eligibility-antigravity-patcher"><strong>QNIX-Dev/eligibility-antigravity-patcher</strong></a> — простой скрипт на Python без сторонних библиотек (сам находит Antigravity в системе)<br>
• <a href="https://github.com/RendeRR/antigravity-patcher"><strong>RendeRR/antigravity-patcher</strong></a> — один Python-скрипт (<code>python3 antigravity_patcher.py patch</code>)</sub></p>

</div>

<sub><em>Указанные проекты для macOS и Linux являются независимыми сторонними разработками.</em></sub>

<hr>

# Русификатор и патч Antigravity

[Русский](README.md) · [English](README.en.md) · [Беларуская](README.be.md) · [简体中文](README.zh-CN.md) · [فارسی](README.fa.md) · [العربية](README.ar.md) · [Español](README.es.md) · [한국어](README.ko.md) · [မြန်မာ](README.my.md) · [پښتو](README.ps.md)

Комплект для **Antigravity App 2.40.0** на **Windows 10 и Windows 11 (x64)**. Можно установить региональный патч отдельно (`Patch`) или вместе с русским переводом интерфейса (`Patch-RU`). Установщик оформлен в стиле **iOS 27 Liquid Glass** на OLED-фоне с планетой, автоматически определяет путь к приложению при запуске (а если не находит — предлагает выбрать папку вручную), поддерживает повторную установку, смену варианта (`Patch` ↔ `Patch-RU`) и полный откат. Поддерживаются только сборки Antigravity для Windows x64.

> **Для пользователей из неподдерживаемых стран:** обычно требуется работающий VPN. В официальном списке Antigravity отсутствуют Россия, Беларусь, материковый Китай, Иран, Сирия, Афганистан, КНДР, Мьянма и Куба. Google учитывает страну аккаунта и местоположение. Успешная работа аккаунта и ответа моделей зависит от проверки Google. [Список Google](https://antigravity.google/docs/faq).

## Спонсор

🌐 VPN для Gemini, NotebookLM и Antigravity. По заявлению рекламодателя, сервис предлагает белые списки и множество серверов. Совместимость с Antigravity отдельно не проверялась.

- [Открыть Telegram-бота](https://t.me/Geodema_bot?start=p_aa8d022b)
- [Открыть сайт VPN](https://magnit.help/paa8d022b)

## Какой файл скачать

Для версии 2.40.0 подготовлены два архива в разделе **Assets**. Выберите архитектуру своего компьютера в «Параметры → Система → О системе → Тип системы»:

| Система | Только региональный патч | Патч и русский язык |
| --- | --- | --- |
| Windows 11 / 10 (x86-64 / AMD64) | `Antigravity-Patch-2.40.0-Windows-x64.zip` | `Antigravity-Patch-RU-2.40.0-Windows-x64.zip` |

Дополнительных зависимостей не требуется — всё необходимое уже включено в архив.

## Установка

1. Откройте [страницу релизов](https://github.com/NizeroXs/antigravity-ru-patcher/releases/latest).
2. Скачайте архив **только с патчем** (`Patch`) или **патч с русификатором** (`Patch-RU`).
3. Закройте Antigravity.
4. **Полностью распакуйте ZIP-архив** в отдельную папку (правой кнопкой на ZIP → **«Извлечь всё»**, не запускайте файлы прямо из архива).
5. Откройте распакованную папку и запустите **УСТАНОВИТЬ.vbs**. Установщик автоматически найдёт папку Antigravity; если папка не найдена, появится меню с предложением выбрать её вручную (либо используйте кнопку **«Выбрать…»**). Нажмите **«Установить»**.
6. После сообщения об успехе запустите Antigravity.

Google не относит Россию и Беларусь к поддерживаемым странам. VPN и патч не являются официальным способом доступа, а доступ к моделям зависит от проверки аккаунта и сервиса Google. [Справка Antigravity](https://antigravity.google/docs/faq).

## Вернуть оригинал

Закройте Antigravity, снова запустите **УСТАНОВИТЬ.vbs** из распакованной папки и нажмите **«Восстановить»**. Для отката используются полные резервные копии исходных файлов, созданные при установке.

## Совместимость и проверка

- На **Windows x64** на изолированной копии проверены: автоопределение пути, интерфейс Liquid Glass, установка обоих вариантов (`Patch` и `Patch-RU`), повторная установка, смена варианта, откат и отказ при отсутствии прав записи.
- В русификаторе для версии **2.40.0** вручную добавлены переводы новых надписей выбора моделей, квот, браузерных вкладок и удалённых сеансов, приглашений в проекты, синхронизации дополнений, архивных разделов и голосового ввода. Названия моделей (`Claude`, `Opus`, `Sonnet`, `Gemini`) остаются в оригинале; уровень рассуждений переводится и в списке, и в подписи выбранной модели («Высокий», «Экстра»). Для оркестратора используется термин **«Оркестратор»**. Тексты сторонних сайтов, дополнений и ответы сервера могут остаться без перевода.
- Успешный доступ к аккаунту и моделям зависит от проверок Google и **не гарантирован**.

## Остатки старых патчей

Установщик (`installer/Conflicts.ps1`, кнопка **«Старые моды…»** и автоматическая проверка при запуске `УСТАНОВИТЬ.vbs`) обнаруживает известные следы старых патчей AG Unlocker / AntigravityBypassRussia / agy-unlock: запущенный процесс и файлы `ag_dns.exe`, папки модов в `ProgramData` и `LocalAppData`, задания планировщика, службы, помеченные DNS-правила NRPT, переменную `AG_LS_PROXY` и отмеченный блок `hosts`. Перед удалением показывается список найденного, предлагается удаление, запрашивается явное подтверждение (и права администратора UAC при необходимости) и автоматически сохраняются резервные копии; VPN-клиенты и файлы/настройки с недоказанной принадлежностью никогда не удаляются.

## Как это работает

Региональный патч в версии 2.40.0 заменяет **30 вхождений** строки `ineligible` в локальном `language_server.exe` (не один байт во всём файле) на строку той же длины. Часть этих вхождений связана с квотами и тарифами, поэтому возможные последствия полностью не изучены. Установщик сверяет версию, исходную контрольную сумму и результат, а оригинальный файл сохраняет для отката.

В сборке с переводом (`Patch-RU`) локализатор добавляет словарь и движок перевода в `app.asar` установленной программы (включая перевод диалогов, квот и подсказок о группах моделей). Оригинал сохраняется для восстановления. Данные ваших проектов и диалогов при этом не редактируются.

## Благодарности и исходные проекты

В русификаторе использованы движок и словари проектов [antigravity-i18n](https://github.com/wadewu-ml/antigravity-i18n/tree/44ff735), [antigravity-ru](https://github.com/SPIDIKSY/antigravity-ru/tree/ea31985) и [antigravity-features-v2](https://github.com/WiseYaroslav28/antigravity-features-v2/tree/0af86c9). [Antigravity Chinese Localization](https://github.com/antigravity-cn-community/Antigravity-Chinese-Localization/tree/e66b515) использовался как источник списка строк и идей локализации. Черновики части дополнительных строк были созданы локально с помощью модели [Argos Translate](https://github.com/argosopentech/argospm-index) и дополнены редакторскими правками.

Тексты лицензий исходных проектов находятся в папке `localization/upstream`.
