<div align="center">

<h1>Russki Antigravity</h1>

<p><strong>Единый автономный автопатчер региона на Rust для Antigravity (Windows 10/11 x64)</strong></p>

<p>
  <a href="https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest">
    <img src="https://img.shields.io/badge/Скачать-Russki_Antigravity_v3.1.0-0A84FF?style=for-the-badge&logo=github&logoColor=white" alt="Download Russki Antigravity">
  </a>
  <img src="https://img.shields.io/badge/Rust-499_KB_EXE_%7C_230_KB_7z-orange?style=for-the-badge&logo=rust&logoColor=white" alt="Rust EXE size">
  <img src="https://img.shields.io/badge/Фоновая_нагрузка-0%25_CPU_%2F_0_MB_RAM-30D158?style=for-the-badge" alt="Zero background">
  <img src="https://img.shields.io/badge/Windows-10%20%2F%2011%20x64-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="Windows 10/11 x64">
</p>

<p>
  <a href="README.md">Русский</a> ·
  <a href="README.en.md">English</a>
</p>

</div>

![Интерфейс Russki Antigravity](assets/preview.png)

Один раз установил и забыл: единый локальный файл на Rust (`~499 КБ`, архив `~230 КБ`, **без папки `Data`**), без фоновых процессов, без привязки к версии Antigravity, без SHA-256 и без интернета. Официальная русская локализация Antigravity (`app.asar`) полностью сохраняется.

> **Для пользователей из неподдерживаемых стран:** обычно требуется работающий VPN. Google учитывает страну аккаунта и местоположение; успешная работа аккаунта и ответов моделей зависит от проверок Google и не гарантируется. [Справка Antigravity](https://antigravity.google/docs/faq).

## 🌐 Рекомендованный VPN для Antigravity

VPN для Gemini, NotebookLM и Antigravity. По заявлению рекламодателя, сервис предлагает белые списки и множество серверов. Совместимость с Antigravity отдельно не проверялась.

- [Открыть Telegram-бота](https://t.me/Geodema_bot?start=p_aa8d022b)
- [Открыть сайт VPN](https://magnit.help/paa8d022b)

## ✨ Что нового и как это работает

- **Безопасный запуск без IFEO и без фоновой нагрузки:** в v3.0.0 системный перехват `HKLM\...\Image File Execution Options\Antigravity.exe` ломал песочницу Chromium (`exitCode=57`, `SBOX_ERROR_CANNOT_WRITE_VARIABLE_VALUE`). Теперь IFEO **полностью удалён из установки** — при установке **подменяются существующие ярлыки Antigravity (или добавляется новый `Russki Antigravity` с фирменной иконкой) в меню «Пуск» и на рабочем столе** (включая OneDrive-рабочий стол и подпапки меню «Пуск»). Протокол `antigravity://`, панель задач и сам `Antigravity.exe` не трогаются. В фоне ничего не висит.
- **Честные границы:** прямой запуск «сырого» `Antigravity.exe`, закреплённый ярлык панели задач, `antigravity://` и перезапуск после автообновления обходят обёртку безопасно (без поломок песочницы Chromium); автопатч срабатывает при запуске через ярлыки меню «Пуск» или рабочего стола.
- **Все файлы рядом с Antigravity (`Antigravity Russki`):** при установке создаётся соседняя папка **`<Имя папки> Russki`** (например, `Antigravity Russki` рядом с `Antigravity`), куда кладутся `RusskiAuto.exe`, `backups\<версия>\language_server.original` и `cache\`. Даже если установщик Antigravity полностью пересоздаст папку `Antigravity`, патчер и резервные копии останутся целы.
- **Без привязки к версии и без SHA-256:** однопроходный Rust-сканер (`memchr::memmem` по общему суффиксу `igible`, буфер 4 МБ, `FILE_FLAG_SEQUENTIAL_SCAN`) проверяет структуру PE64/ARM64 и характерные поля (`antigravity`, `language_server`, `_reason`, `_tiers`, `,proto3,oneof`) в `resources\bin\language_server.exe`. Реальный замер сканирования 244.2 МБ файла — **~66 мс** (~3.7 ГБ/с).
- **Бесшумный автопатч при обновлениях:**
  - Если патч уже стоит — `Antigravity.exe` запускается сразу, а `RusskiAuto.exe` незаметно выгружается.
  - Если после обновления Antigravity патч слетел — программа сама закрывает старые процессы приложения, сохраняет проверенный оригинал в `Antigravity Russki\backups\<версия>\`, заменяет `ineligible` → `inexigible`, проверяет результат **в памяти**, атомарно подменяет файл через `ReplaceFileW` и запускает уже пропатченный Antigravity.
- **Официальная русская локализация сохраняется:** `resources\app.asar` вообще не изменяется.
- **Наглядное меню ошибок Liquid Glass:** если в будущей версии Antigravity изменится структура `language_server.exe`, файл окажется частично изменён или возникнет ошибка прав/доступа, откроется окно **iOS 27 Liquid Glass** с точной причиной и кнопкой **`GitHub ↗`** для проверки обновлений.
- **Минимальный вес без потери качества:** вся логика перенесена в нативный Rust (без `sha2`/`tempfile` — используются встроенные `bcrypt.dll` и `ntdll.dll`), встроенный UI сжат через `XPRESS_HUFF` (`142 КБ → 31 КБ`), иконка извлекается напрямую из `.rsrc` без дублирования, архив сжат `7-Zip LZMA` (`64 MB` словарь, `fb=273`).

## ⚡ Установка

1. Скачайте **`RUSSKI-ANTIGRAVITY-Auto-Windows-x64.7z`** со [страницы последнего релиза](https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest).
2. Распакуйте единственный файл **`Russki Antigravity.exe`** и запустите его.
   - Программа сама найдёт Antigravity. Если поиск не удался, укажите папку в появившемся окне.
   - Кнопка **«Старые патчи»** ищет компоненты прежних патчеров, включая их DNS-правила, задания, службы, прокси и помеченный блок hosts. Отметьте нужные элементы и подтвердите удаление. Резервные копии хранятся в %LOCALAPPDATA%\Antigravity-RU-Patcher\conflicts-backup.
3. Нажмите **«Установить автозапуск»** (права администратора для обычной установки не требуются; UAC запрашивается только если нужно удалить старый перехват IFEO от v3.0.0).
4. Всё — запускайте Antigravity через ярлык **`Russki Antigravity`** на рабочем столе (с фирменной иконкой) или обновлённый ярлык в меню «Пуск» / на рабочем столе. Если ранее стояла версия v3.0.0 со старым перехватом IFEO, нажмите **«Исправить запуск»** — перехват удалится с сохранением `.reg`-копии, патча, русского языка и чатов.

## ↩️ Восстановление и удаление

Запустите **`Russki Antigravity.exe`** (или `Antigravity Russki\RusskiAuto.exe`) и нажмите **«Восстановить»**, затем выберите режим:
- **«Только запуск»** — удаляет старый перехват IFEO (с копией `.reg`) и возвращает оригинальные ярлыки и `antigravity://`, сохраняя патч, `app.asar`, резервные копии и чаты.
- **«Файлы + запуск»** — дополнительно восстанавливает оригинальный `language_server.exe` из резервной копии (официальная локализация в `app.asar` и пользовательские данные не изменяются) и очищает папку `Antigravity Russki`.

## 🛠️ Сборка из исходников

Требуются Rust (MSVC), Windows SDK (`rc.exe`) и `7-Zip`:

```powershell
cd auto
cargo test --locked
cargo build --release --locked --bins
```

Готовый единый бинарник появится в `auto/target/release/russki-auto.exe`. Подробнее — в [auto/README.md](auto/README.md).

## 🍎 macOS и 🐧 Linux (сторонние проекты)

- **macOS:** [Open Antigravity Patcher (SourceForge)](https://sourceforge.net/projects/open-antigravity-patcher/files/) · [RendeRR](https://github.com/RendeRR/antigravity-patcher) · [QNIX-Dev](https://github.com/QNIX-Dev/eligibility-antigravity-patcher)
- **Linux:** [dalroot/antigravity-cleaner](https://github.com/dalroot/antigravity-cleaner) · [QNIX-Dev](https://github.com/QNIX-Dev/eligibility-antigravity-patcher) · [RendeRR](https://github.com/RendeRR/antigravity-patcher)

<sub><em>Проекты для macOS и Linux являются независимыми сторонними разработками.</em></sub>

## 📄 Лицензии и оговорки

- Патч изменяет локальный файл `language_server.exe` (нарушает цифровую подпись Google у этого файла; часть вхождений `ineligible` встречается и в проверках квот/тарифов). Доступ к сервисам зависит от проверок Google.
- Оптические шейдеры **iOS 27 Liquid Glass** и сторонние компоненты указаны в [NOTICE.md](NOTICE.md) и [LICENSE](LICENSE).
