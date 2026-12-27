<div align="center">

<h1>Russki Antigravity</h1>

<p><strong>Автопатчер для Antigravity • Возвращает патч после обновлений при запуске через ярлык</strong></p>

<p>
  <a href="https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest">
    <img src="https://img.shields.io/badge/Скачать-Russki_Antigravity_v3.1.1-0A84FF?style=for-the-badge&logo=github&logoColor=white" alt="Download Russki Antigravity">
  </a>
  <img src="https://img.shields.io/badge/Rust-491_KiB_EXE_%7C_227_KiB_7z-orange?style=for-the-badge&logo=rust&logoColor=white" alt="Rust EXE size">
  <img src="https://img.shields.io/badge/После_запуска-без_фоновой_службы-30D158?style=for-the-badge" alt="Zero background">
  <img src="https://img.shields.io/badge/Windows-10%20%2F%2011%20x64-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="Windows 10/11 x64">
</p>

<p>
  <a href="README.md">Русский</a> ·
  <a href="README.en.md">English</a>
</p>

</div>

![Интерфейс Russki Antigravity](assets/preview.png)

**Обновили Antigravity? Откройте приложение через настроенный ярлык.** Патчер проверит файлы на компьютере, при необходимости повторно применит патч и запустит приложение. После успешного запуска проверка завершится. Официальный русский язык сохранится.

> **Для пользователей из неподдерживаемых стран:** обычно требуется работающий VPN. Google учитывает страну аккаунта и местоположение; успешная работа аккаунта и ответов моделей зависит от проверок Google и не гарантируется. [Справка Antigravity](https://antigravity.google/docs/faq).

## 🌐 Рекомендованный VPN для Antigravity

VPN для Gemini, NotebookLM и Antigravity. По заявлению рекламодателя, сервис предлагает белые списки и множество серверов. Совместимость с Antigravity отдельно не проверялась.

- [Открыть Telegram-бота](https://t.me/Geodema_bot?start=p_aa8d022b)
- [Открыть сайт VPN](https://magnit.help/paa8d022b)

## Как работает проверка

- Ярлыки на рабочем столе и в меню «Пуск» запускают локальную проверку. Папка патчера «Antigravity Russki» находится рядом с папкой Antigravity. Там же хранятся резервные копии и кэш.
- Если патч уже действует, файл остаётся без изменений. Если обновление вернуло оригинал, патчер сохраняет резервную копию и применяет патч.
- Открытая сессия продолжает работу. Чтобы применить отложенные изменения, полностью закройте Antigravity и запустите его через настроенный ярлык.
- При запуске напрямую, с панели задач, по ссылке или после автоматического перезапуска проверка может пропуститься. Постоянной фоновой службы нет.
- Патчер проверяет содержимое файлов. Если в будущей версии оно изменится, программа сообщит об ошибке. Может потребоваться обновление патчера.

## ⚡ Установка

1. Скачайте **`RUSSKI-ANTIGRAVITY-Auto-Windows-x64.7z`** со [страницы последнего релиза](https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest).
2. Распакуйте единственный файл **`Russki Antigravity.exe`** и запустите его.
   - Программа сама найдёт Antigravity. Если поиск не удался, укажите папку в появившемся окне.
   - Кнопка **«Старые патчи»** ищет компоненты прежних патчеров, включая их DNS-правила, задания, службы, прокси и помеченный блок hosts. Отметьте нужные элементы и подтвердите удаление. Резервные копии хранятся в %LOCALAPPDATA%\Antigravity-RU-Patcher\conflicts-backup.
3. При первой установке нажмите **«Установить патчер»**. Для обновления откройте EXE из нового архива и нажмите **«Обновить патчер»**. Кнопка устанавливает запущенную копию. Сама программа обновления из интернета не загружает.
4. Запускайте Antigravity через **Russki Antigravity** на рабочем столе или настроенный ярлык в меню «Пуск».

Если после версии 3.0.0 приложение сразу закрывается, нажмите **«Исправить запуск»**. Программа сохранит копию старой настройки запуска и удалит перехват. Для этого Windows запросит права администратора.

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
