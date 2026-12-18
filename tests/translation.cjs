// Run with Node.js against the localized preview built for this release.
// Example: node tests/translation.cjs path/to/app.asar.preview
const fs=require('node:fs');
const vm=require('node:vm');
const assert=require('node:assert/strict');
const {createHash}=require('node:crypto');
const {readAsar}=require('../localization/asar.cjs');
const manifest=require('../release-manifest.json');
const bytes=fs.readFileSync(process.argv[2]);
assert.equal(createHash('sha256').update(bytes).digest('hex'),manifest.app_asar_russian_sha256);
function engine(asar) {
  const preload=asar.packed.get('dist/preload.js').data.toString();
  const part=preload.slice(preload.indexOf('/* antigravity-i18n:begin */'),preload.indexOf('/* antigravity-i18n:end */'));
  return vm.runInNewContext(part+'\nglobalThis.test={translateString,agPatternCache}; test;', {document:{readyState:'loading',addEventListener(){}},performance});
}
const archive=readAsar(bytes);
const browser=archive.packed.get('dist/webviewBrowser.js').data.toString();
assert.match(browser,/buttons: \['Разрешить', 'Заблокировать'\],\s*defaultId: 1,\s*cancelId: 1,\s*noLink: true,\s*title: 'Доступ к буферу обмена'/);
assert.ok(browser.includes('Сайт ${origin} запрашивает доступ на чтение буфера обмена.'));
const now=engine(archive);
const cases=[
  ['<1m','<1 мин'],
  ["Pair a new device", "Привязать новое устройство"],
  ["Settings → Permissions", "Настройки → Разрешения"],
  ["Remote Control settings", "Настройки удалённого управления"],
  ["Using computer · Chrome · Thinking (7s)…", "Управление компьютером · Chrome · Обдумываю (7 с)…"],
  ["Updated 4 plugins", "Обновлено плагинов: 4"],
  ["Header 3 name", "Имя заголовка 3"],
  ["Connected 5 min ago", "Подключено 5 мин назад"],
  ["Allow for 2 hours", "Разрешить на 2 ч"],
  ["Creating worktree", "Создание рабочего дерева Git"],
  ["Native audio dictation", "Диктовка с передачей аудио"],
  ['Refresh plan and quota','Обновить тариф и квоту'],
  ['Refresh models','Обновить список моделей'],
  ['Your models and quota now reflect your new plan.','Список моделей и квота обновлены по новому тарифу.'],
  ['You are now on Google AI Ultra','Ваш новый тариф — Google AI Ultra'],
  [' Add to Chat/Quote ',' Добавить в чат как цитату '],
  ['Enter a URL (e.g. http://localhost:8080)','Введите URL-адрес (например, http://localhost:8080).'],
  ['Workspace Browser','Браузер рабочей области'],
  ['Partner API blocked by organization policy','Политика организации блокирует «Partner API»'],
  ['Blocked by organization policy','Заблокировано политикой организации'],
  ['Imported 15 items into Antigravity.','Импортировано в Antigravity: 15.'],
  ['Plugins environment: Linux (Offline)','Окружение плагинов: Linux (нет подключения)'],
  ['Plugins environment: Windows','Окружение плагинов: Windows'],
  ['The folder "Test" exceeds the 5 file upload limit.','В папке «Test» больше файлов, чем можно загрузить. Лимит: 5.'],
  ['Show 1 more subagent','Показать ещё 1 субагента'],
  ['Show 12 more subagents','Показать ещё 12 субагентов'],
  ['Commit 2 file changes','Сохранить изменения в коммите (2)'],
  ['Orchestrator','Оркестратор'],
  ['Обновить тариф и квоту','Обновить тариф и квоту'],
  ['"demo.bin" exceeds the 10 MB file size limit','Размер файла «demo.bin» превышает лимит в 10 МБ'],
  ['"demo.bin" is corrupted or not a valid file','Файл «demo.bin» повреждён или имеет неверный формат'],
  ['"file.txt" must be a valid UTF-8 text file','Файл «file.txt» должен быть текстовым файлом в кодировке UTF-8'],
  ['Unable to read "file.txt"','Не удалось прочитать файл «file.txt»'],
  ['The folder "Test" exceeds the 10 MB upload limit.','Размер папки «Test» превышает лимит загрузки (10 MB).'],
  ['This file exceeds the 20 MB upload limit.','Размер файла превышает лимит загрузки (20 MB).'],
  ['Suggested plugin: Demo','Рекомендуемый плагин: Demo'],
  ['No plugin found for Demo.','Плагин для «Demo» не найден.'],
  ['Plugins · Demo','Плагины · Demo'],
  ['A personal skill named Demo already exists. Replace it with the selected folder?','Личный навык «Demo» уже существует. Заменить его содержимым выбранной папки?'],
  ['Task completed in Editor','Задача выполнена в приложении «Editor»'],
  ['Editor is no longer open','Приложение «Editor» уже закрыто'],
];
const reviewed=require('../localization/ru-reviewed.json');
for (const key of [
  "A bash script run in your cloud environment after cloning repositories.",
  "Arguments",
  "Failed to delete plugin.",
  "Kept in the cloud with your account",
  "Migrate your stuff?",
  "Plugin removal is not available.",
  "Queued messages updated before reorder completed",
  "Table",
  "Try Knowledge Work",
  "Use @drive",
  "by Organization"
]) cases.push([key,reviewed[key]]);
for (const [input,expected] of cases) {
    assert.equal(now.translateString(input),expected,input);
    assert.equal(now.translateString(input),expected,'cached '+input);
}
const longLine='Suggested plugin: '+'x'.repeat(600);
assert.equal(now.translateString(longLine),'Рекомендуемый плагин: '+'x'.repeat(600));
assert.equal(now.agPatternCache.has(longLine),false);
console.log(cases.length+' translation cases passed, including repeated lookups. Long lines bypass the cache.');
