'use strict';

const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {readAsar, repack, hash} = require('./asar.cjs');
const {patchVisibleLiterals} = require('./native.cjs');

const marker = '/* ANTIGRAVITY-LOCAL-RU */';
const {localizationVersion} = require('./supported.json');
const nativeFiles = /^dist\/(?:main|tray|ipcHandlers|loadingOverlay|provisionSplash|customWindowControls|deviceChooser|cablev2|webauthn|webviewPopupSecurity|permissionGuide|ideInstall\/wizardHtml|computer\/desktopTrayController|computerActuator\/scriptMediator|remote\/(?:disconnectedPage|sshErrorText|sshPrompts|sshPromptPreload))\.js$/;
const readJson = name => JSON.parse(fs.readFileSync(path.join(__dirname, name), 'utf8'));

function replaceAnchor(source, needle, replacement, expected = 1) {
    if (source.split(needle).length - 1 !== expected) throw new Error(`Unexpected anchor count: ${needle}`);
    return source.split(needle).join(replacement);
}

function atomicWrite(target, bytes) {
    const temp = `${target}.${process.pid}.new`;
    const fd = fs.openSync(temp, 'wx');
    try {
        try {
            fs.writeFileSync(fd, bytes);
            fs.fsyncSync(fd);
        } finally {
            fs.closeSync(fd);
        }
        fs.renameSync(temp, target);
    } finally {
        if (fs.existsSync(temp)) fs.unlinkSync(temp);
    }
}

function build(bytes) {
    const archive = readAsar(bytes);
    const get = name => {
        const file = archive.packed.get(name);
        if (!file) throw new Error(`Missing packed file: ${name}`);
        return file.data.toString('utf8');
    };
    const base = readJson('ru-base.json');
    const reviewed = readJson('ru-reviewed.json');
    const dictionary = new Map(Object.entries({...readJson('ru-supplement.json'), ...base.text, ...reviewed}));
    const translate = value => dictionary.get(value) ?? value;
    const text = Object.fromEntries(dictionary);
    const {dialogs, menu, $schema, allowSourceEqual, ...locale} = base;
    locale.text = text;
    locale.valueMaps.localTimeUnit = {ms:'мс',s:'с',m:'мин',h:'ч',d:'дн.',w:'нед.',mo:'мес.',y:'г.'};
    locale.valueMaps.localPermission = {Default:'По умолчанию',Auto:'Авто',Turbo:'Турбо','Request Review':'С подтверждением'};
    locale.valueMaps.localLimitType = {'weekly limit':'недельного лимита','5-hour limit':'5-часового лимита','daily limit':'дневного лимита'};
    locale.valueMaps.localLimitAccusative = {'weekly limit':'недельный лимит','5-hour limit':'5-часовой лимит','daily limit':'дневной лимит'};
    locale.valueMaps.contextUnit240 = {k:'тыс.',m:'млн',b:'млрд'};
    locale.valueMaps.englishMonthGenitive240 = {
        jan:'янв.',january:'января',feb:'февр.',february:'февраля',mar:'мар.',march:'марта',
        apr:'апр.',april:'апреля',may:'мая',jun:'июн.',june:'июня',jul:'июл.',july:'июля',
        aug:'авг.',august:'августа',sep:'сент.',sept:'сент.',september:'сентября',oct:'окт.',october:'октября',
        nov:'нояб.',november:'ноября',dec:'дек.',december:'декабря',
    };
    locale.valueRules = {
        ...locale.valueRules,
        contextCount240: [
            {pattern:'^(\\d+)\\.(\\d+)$', template:'{1},{2}'},
        ],
        localCompactWindow: [
            {pattern:'^(\\d+)h$', flags:'i', template:'{1}-часовой'},
            {pattern:'^(\\d+)d$', flags:'i', template:'{1}-дневный'},
            {pattern:'^(\\d+)m$', flags:'i', template:'{1}-минутный'},
            {pattern:'^(\\d+)s$', flags:'i', template:'{1}-секундный'},
        ],
        quotaModelNames: [
            {pattern:'\\bOrchestrator\\b', flags:'g', template:'Оркестратор'},
            {pattern:'\\(Thinking\\)', flags:'gi', template:'(с рассуждениями)'},
            {pattern:'\\(Extra[- ]High\\)', flags:'gi', template:'(Экстра)'},
            {pattern:'\\(Max(?:imum)?\\)', flags:'gi', template:'(Максимальный)'},
            {pattern:'\\(High\\)', flags:'gi', template:'(Высокий)'},
            {pattern:'\\(Medium\\)', flags:'gi', template:'(Средний)'},
            {pattern:'\\(Low\\)', flags:'gi', template:'(Низкий)'},
            {pattern:'\\(Minimal\\)', flags:'gi', template:'(Минимальный)'},
        ],
    };
    locale.patterns.unshift(
        {id:'homeGreeting235', pattern:"^Good to see you, (.+?)[.!] What[’']s next\\?$", template:'Рады вас видеть, {1}. Чем займёмся?'},
        {id:'homeBuild235', pattern:'^Hey (.+?), what should we build today\\?$', template:'Привет, {1}! Что сегодня создадим?'},
        {id:'homeResume235', pattern:'^Welcome back, (.+?)\\. Where should we pick up\\?$', template:'С возвращением, {1}! С чего продолжим?'},
        {id:'compactTime235', pattern:'^(\\d+(?:\\.\\d+)?)(ms|s|m|h|d|w|mo|y)$', template:'{1} {2}', replace:{2:'localTimeUnit'}},
        {id:'relativeTime235', pattern:'^(\\d+(?:\\.\\d+)?)(ms|s|m|h|d|w|mo|y) ago$', template:'{1} {2} назад', replace:{2:'localTimeUnit'}},
        {id:'workDuration235', pattern:'^Worked for (\\d+(?:\\.\\d+)?)(ms|s|m|h|d|w|mo|y)$', template:'Время работы: {1} {2}', replace:{2:'localTimeUnit'}},
        {id:'chatTurn235', pattern:'^Turn (\\d+) of (\\d+)$', template:'Ход {1} из {2}'},
        {id:'permissionSelector235', pattern:'^Agent permissions preset selector, current: (Default|Auto|Turbo|Request Review)$', template:'Выбор профиля разрешений агента. Текущий: {1}', replace:{1:'localPermission'}},
        {id:'modelsGroupDynamic237', pattern:'^Models (?:within|in) this group(?:\\s*[:：]\\s*|\\s+)(.+)$', flags:'i', template:'Модели в этой группе: {1}', replace:{1:'quotaModelNames'}},
        {id:'sharedWithQuota237', pattern:'^Shared with:\\s*(.+)$', flags:'i', template:'Общая квота с: {1}', replace:{1:'quotaModelNames'}},
        {id:'weeklyLimitResets237', pattern:'^Weekly limit,\\s*resets in (.+)$', flags:'i', template:'Недельный лимит, сброс через {1}', replace:{1:'compactDuration'}},
        {id:'dailyLimitResets237', pattern:'^Daily limit,\\s*resets in (.+)$', flags:'i', template:'Дневной лимит, сброс через {1}', replace:{1:'compactDuration'}},
        {id:'windowLimitResets237', pattern:'^(\\d+[smhd]) limit,\\s*resets in (.+)$', flags:'i', template:'{1} лимит, сброс через {2}', replace:{1:'localCompactWindow', 2:'compactDuration'}},
        {id:'windowLimitOnly237', pattern:'^(\\d+[smhd]) limit$', flags:'i', template:'{1} лимит', replace:{1:'localCompactWindow'}},
        {id:'groupResetsIn237', pattern:'^(.+?),\\s*resets in ((?:\\d+[dhm]\\s*)+|<1m)$', flags:'i', template:'{1}, сброс через {2}', replace:{1:'quotaModelNames', 2:'compactDuration'}},
        {id:'quotaRefreshFlex237', pattern:'^You have used some of your (weekly limit|5-hour limit|daily limit)[,.]\\s*it will fully refresh in (.+?)\\.?$', flags:'i', template:'Вы использовали часть {1}; он полностью восстановится через {2}.', replace:{1:'localLimitType', 2:'timeParts'}},
        {id:'quotaHitShort237', pattern:'^You have hit your (weekly limit|5-hour limit|daily limit)[,.]\\s*it refreshes in (.+?)\\.?$', flags:'i', template:'Вы исчерпали {1}. Он обновится через {2}.', replace:{1:'localLimitAccusative', 2:'timeParts'}},
        {id:'noQuotaUsed237', pattern:'^No quota used\\.\\s*Limit refreshes (\\d+) hours? after your first prompt\\.?$', flags:'i', template:'Квота не израсходована. Лимит обновится через {1} ч после первого запроса.'},
        {id:'modelRetryFull237', pattern:'^Model unavailable, retrying in (\\d+)s \\(attempt (\\d+)/(\\d+)\\)$', flags:'i', template:'Модель недоступна, повторная попытка через {1} с (попытка {2} из {3})'},
        {id:'modelRetryTime237', pattern:'^Model unavailable, retrying in (\\d+)s$', flags:'i', template:'Модель недоступна, повторная попытка через {1} с'},
        {id:'modelRetryAttempt237', pattern:'^Model unavailable, retrying \\(attempt (\\d+)/(\\d+)\\)$', flags:'i', template:'Модель недоступна, повторная попытка (попытка {1} из {2})'},
        {id:'xHoursFixed237', pattern:'^(\\d+) hours?$', flags:'i', templates:{one:'{1} час', few:'{1} часа', many:'{1} часов', other:'{1} часов'}},
        {id:'xDaysFixed237', pattern:'^(\\d+) days?$', flags:'i', templates:{one:'{1} день', few:'{1} дня', many:'{1} дней', other:'{1} дней'}},
        {id:'xWeeksFixed237', pattern:'^(\\d+) weeks?$', flags:'i', templates:{one:'{1} неделя', few:'{1} недели', many:'{1} недель', other:'{1} недель'}},
        {id:'outOfQuotaResets240', pattern:'^Out of quota\\s*[·•]\\s*resets in (.+)$', flags:'i', template:'Квота исчерпана · сброс через {1}', replace:{1:'compactDuration'}},
        {id:'remainingCount240', pattern:'^(\\d+) left$', flags:'i', template:'Осталось: {1}'},
        {id:'contextUsedPercent240', pattern:'^(\\d+(?:[.,]\\d+)?)%\\s*used$', flags:'i', template:'Использовано {1}%', replace:{1:'contextCount240'}},
        {id:'contextPercentLeft240', pattern:'^(\\d+(?:[.,]\\d+)?)%\\s*left$', flags:'i', template:'Осталось {1}%', replace:{1:'contextCount240'}},
        {id:'contextTokens240', pattern:'^(\\d+(?:[.,]\\d+)?)([KMB])\\s+of\\s+(\\d+(?:[.,]\\d+)?)([KMB])\\s+tokens$', flags:'i', template:'Использовано {1} {2} из {3} {4} токенов', replace:{1:'contextCount240',2:'contextUnit240',3:'contextCount240',4:'contextUnit240'}},
        {id:'updatedDateDayMonth240', pattern:'^Updated\\s+(\\d{1,2})\\s+(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)(.*)$', flags:'i', template:'Обновлено {1} {2}{3}', replace:{2:'englishMonthGenitive240'}},
        {id:'updatedDateMonthDay240', pattern:'^Updated\\s+(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\\s+(\\d{1,2})(.*)$', flags:'i', template:'Обновлено {2} {1}{3}', replace:{1:'englishMonthGenitive240'}},
        {id:'updatedDate240', pattern:'^Updated\\s+(.+)$', flags:'i', template:'Обновлено {1}'},
        {id:'deleteProjectConversations240', pattern:'^Permanently delete (.+?) including ([\\d,\\u00A0\\u202F ]+) active conversations?\\.?$', flags:'i', pluralGroup:2, templates:{one:'Удалить проект «{1}» навсегда вместе с {2} активным диалогом.',few:'Удалить проект «{1}» навсегда вместе с {2} активными диалогами.',many:'Удалить проект «{1}» навсегда вместе с {2} активными диалогами.',other:'Удалить проект «{1}» навсегда вместе с {2} активными диалогами.'}},
        {id:'imagePreviewNumber240', pattern:'^Open image preview (\\d+) of (\\d+)$', flags:'i', template:'Открыть просмотр изображения {1} из {2}'},
        {id:'videoPreviewNumber240', pattern:'^Open video preview (\\d+) of (\\d+)$', flags:'i', template:'Открыть просмотр видео {1} из {2}'}
    );

    let engine = fs.readFileSync(path.join(__dirname,'upstream/engine.jsfrag'), 'utf8');
    engine = replaceAnchor(engine, 'LOCALE_DATA_PLACEHOLDER', JSON.stringify(locale));
    engine = replaceAnchor(engine, 'const agContentSelector = [', `const agContentSelector = [
    '[data-testid="user-message-content"]', '[data-testid="agent-response"]',
    '[data-bubble-side="agent"] :is(p,li,blockquote,pre,code,h1,h2,h3,h4,h5,h6,td,th)',
    '[data-print-root]', '.notebook-markdown-cell', '.msg-body',`);
    locale.inlineMessages.unshift({
        id:'geminiApiKeyHelper240',
        selector:'div:has(>a),p:has(>a),span:has(>a)',
        source:'Add {1} to use Gemini models at API pricing for chats on this computer.',
        template:'Добавьте {1}, чтобы использовать модели Gemini в диалогах на этом компьютере по тарифам API.',
        slots:[{selector:'a',text:'your Google AI Studio key'}],
    });
    engine = replaceAnchor(engine, 'function translateString(value) {', `function agContextualFreeCapacityLabel(value, element) {
    if (typeof value !== 'string') return null;
    const original = value.trim();
    if (!/^(?:Free|Free capacity)$/i.test(original)) return null;
    let node = element?.nodeType === 1 ? element : element?.parentElement;
    for (let depth = 0; node && depth < 10; depth++, node = node.parentElement) {
        const text = String(node.innerText || node.textContent || '').replace(/\\s+/g, ' ').trim();
        if (text.length > 1800) break;
        const isContextWindow = /(?:context window|контекстное окно)/i.test(text);
        const hasUsageBreakdown = /(?:instructions and tools|conversation|tokens?|инструкции и инструменты|диалог|токен)/i.test(text);
        if (isContextWindow && hasUsageBreakdown) return /^Free capacity$/i.test(original) ? 'Свободный объём' : 'Свободно';
    }
    return null;
}

function agModelBadgeLabel(value, element) {
    if (typeof value !== 'string') return null;
    const badge = /^new(?:\\s*(ⓘ))?$/i.exec(value.trim());
    if (!badge || !element?.closest('.bg-secondary.rounded-full') ||
        !element.closest('[data-testid="model-selector-panel"]')) return null;
    return badge[1] ? 'Выбрать ⓘ' : 'Выбрать';
}

const agEffortLabels = {
    minimal: 'Минимальный', low: 'Низкий', medium: 'Средний', high: 'Высокий',
    extra: 'Экстра', 'extra high': 'Экстра', xhigh: 'Экстра', max: 'Максимальный',
    maximum: 'Максимальный',
};
const agEffortContexts = [
    '[data-testid="model-selector-trigger"]',
    '[data-testid="model-selector-row-label-text"]',
    '[data-testid="model-selector-orchestrator-model"]',
    '[data-testid="orchestrator-picker-row"]',
    '[data-testid="orchestrator-picker-effort"]',
    '[data-testid="model-selector-effort-option"]',
    '[id^="orchestrator-picker-value-"]',
    '[aria-label^="Select model, current:"]',
    '[aria-label^="Model:"]',
].join(',');
const agEffortControlSelector = 'button,[role="button"],[role="option"],[role="menuitem"],[role="menuitemradio"],[role="combobox"],[aria-haspopup],[tabindex="0"]';
const agModelControlNames = /\\b(?:Gemini|Claude|GPT|Grok|DeepSeek|Llama|Qwen|Orchestrator)\\b/i;
const agEffortLabelPattern = /(^|[\\s(])(extra(?:[ -]+high)?|xhigh|maximum|max|minimal|medium|high|low)(?:[ \\t]+thinking)?(?=\\)?(?:[ \\t]*(?:·|,|$)))/i;

function agContextualModelLabel(value, element) {
    const badge = agModelBadgeLabel(value, element);
    if (badge) return badge;
    if (typeof value !== 'string') return null;
    const original = value.trim();
    const customModelName = Boolean(element?.closest('[data-testid="model-selector-custom-item"]'));
    const knownContext = customModelName ? null : element?.closest(agEffortContexts);
    const control = customModelName ? null : element?.closest(agEffortControlSelector);
    const controlText = String(control?.innerText || control?.textContent || '').replace(/\\s+/g, ' ').trim();
    const modelSelector = element?.closest('[data-testid^="model-selector-"]:not([data-testid="model-selector-custom-item"])');
    const selectorText = String(modelSelector?.innerText || modelSelector?.textContent || '').replace(/\\s+/g, ' ').trim();
    const isModelContext = Boolean(knownContext) || Boolean(control && agModelControlNames.test(controlText) &&
        (agEffortLabelPattern.test(original) || agEffortLabelPattern.test(controlText)));
    const modelSelectorContext = Boolean(modelSelector && agModelControlNames.test(selectorText) &&
        (agEffortLabelPattern.test(original) || agEffortLabelPattern.test(selectorText)));
    if (!isModelContext && !modelSelectorContext) return null;
    if (agLookup(original) && !agEffortLabelPattern.test(original) && !/^(?:Select model, current:|Model:)\\s*/i.test(original) &&
        !/^Orchestrator$/i.test(original)) return null;
    const localized = original.replace(
        /(^|[\\s(])(extra(?:[ -]+high)?|xhigh|maximum|max|minimal|medium|high|low)(?:[ \\t]+thinking)?(?=\\)?(?:[ \\t]*(?:·|,|$)))/gi,
        (whole, prefix, level) => prefix + (agEffortLabels[level.toLowerCase().replace(/[ -]+/g, ' ')] ?? level),
    ).replace(/^(Select model, current:\\s*|Model:\\s*)?Orchestrator(?=\\s*(?:·|$|\\())/i, '$1Оркестратор');
    if (localized === original) return null;
    return localized.replace(/^Select model, current: /i, 'Выбрать модель, текущая: ')
        .replace(/^Model: /i, 'Модель: ');
}

function translateString(value, element) {
    const capacity = agContextualFreeCapacityLabel(value, element);
    if (capacity) return agSpliceLiteral(value, value.trim(), capacity);
    const localized = agContextualModelLabel(value, element);
    if (localized) return agSpliceLiteral(value, value.trim(), localized);`);
    engine = replaceAnchor(engine, '    if (!trimmed || !hasTranslation(trimmed)) {', `    if (agContextualModelLabel(trimmed, parent)) return true;
    if (!trimmed || !(hasTranslation(agNormalizeInline(trimmed)) || agLookupMetadata(agNormalizeInline(trimmed), parent))) {`);
    engine = replaceAnchor(engine, 'translateString(current);', 'translateString(current, element);');
    engine = replaceAnchor(engine, '    const element = root;', `    const element = root;
    if (element.matches('[data-testid="model-selector-orchestrator-model"]')) {
        element.style.whiteSpace = 'normal';
        element.style.textOverflow = 'clip';
    }`);
    engine = replaceAnchor(engine, 'translateString(root.nodeValue);', 'translateString(root.nodeValue, root.parentElement);');
    engine = replaceAnchor(engine, 'translateString(node.nodeValue);', 'translateString(node.nodeValue, node.parentElement);');
    engine = replaceAnchor(engine, '    if (split && agText.has(split.core)) {', '    if (split && (agLookup(agNormalizeInline(split.core)) || agMatchPattern(agNormalizeInline(split.core)))) {');
    engine = replaceAnchor(engine, '        const translated = agText.get(split.core);', '        const splitCore = agNormalizeInline(split.core);\n        const translated = agLookup(splitCore) || (() => { const m = agMatchPattern(splitCore); return m ? agFormat(agSelectTemplate(m.rule, m.match), m.match, m.rule) : null; })();');
    engine = replaceAnchor(engine, '    return !isSentenceFragment(node);', `    if (parent.closest(agControlSelector) && /^Worked for \\d+(?:\\.\\d+)?(?:ms|s|m|h|d|w|mo|y)$/.test(trimmed)) return true;
    if (parent.closest('[role="tooltip"]') && (trimmed === 'Select Environment' || /^Models (?:within|in) this group:?$/i.test(trimmed))) return true;
    if (trimmed === 'From settings' && parent.closest('[data-testid="permissions-default-tag"]')) return true;
    return !isSentenceFragment(node);`);
    const core = `(() => {\n'use strict';\nif (globalThis.__antigravityLocalRu) return;\nglobalThis.__antigravityLocalRu = true;\n${engine}\n})();`;
    const changes = new Map();
    const put = (name, source) => {
        new vm.Script(source, {filename: name});
        changes.set(name, source);
    };
    const preload = get('dist/preload.js');
    if (/antigravity-i18n:begin|ANTIGRAVITY LOCALIZATION|__AGY_MODEL_PATCH_START__|ext-setting-injection/i.test(preload)) throw new Error('Preload includes another modification. Start from the matching original ASAR.');
    put('dist/preload.js', `${preload}\n${marker}\nif (process.isMainFrame !== false) {\n${core}\n}\n`);

    // The isolated translator receives no Electron or IPC objects. Only Antigravity plugin frames use this hook.
    const pluginHook = `
    hubContents.on('did-frame-finish-load', (_event, mainFrame, processId, routingId) => {
        if (mainFrame) return;
        const frame = electron_1.webFrameMain.fromId(processId, routingId);
        if (!frame || !/^plugin:\\/\\//i.test(frame.url)) return;
        void frame.executeJavaScript(${JSON.stringify(`if (location.protocol === 'plugin:') ${core}`)}).catch(() => {});
    });`;
    const hook = '    registerWindowWebContents(win, hubContents);';
    put('dist/utils.js', replaceAnchor(get('dist/utils.js'), hook, hook + pluginHook));

    let menuJs = get('dist/menu.js');
    const nativeMenu = {...menu, ...Object.fromEntries(Object.keys(menu).filter(k => Object.hasOwn(reviewed,k)).map(k => [k,reviewed[k]]))};
    for (const key of ['Workspace','New Window','Open workspaces','Application Menu','Check for Updates','Open with','View']) {
        if (dictionary.has(key)) nativeMenu[key] = translate(key);
    }
    const menuFragment = `
const localMenuLabels = new Map(Object.entries(${JSON.stringify(nativeMenu)}));
function translateLocalMenu(menu) {
    for (const item of menu.items) {
        if (item.id !== 'check-for-updates' && localMenuLabels.has(item.label)) item.label = localMenuLabels.get(item.label);
        if (item.submenu) translateLocalMenu(item.submenu);
    }
}
function localMenuLabelMatches(label, original) {
    return label === original || label === localMenuLabels.get(original);
}
`;
    menuJs = replaceAnchor(menuJs, "item.label === 'View'", "localMenuLabelMatches(item.label, 'View')");
    menuJs = replaceAnchor(menuJs, 'item.label === submenuLabel', 'localMenuLabelMatches(item.label, submenuLabel)');
    menuJs = replaceAnchor(menuJs, '    electron_1.Menu.setApplicationMenu(menu);', '    translateLocalMenu(menu);\n    electron_1.Menu.setApplicationMenu(menu);', 2);
    put('dist/menu.js', menuJs + menuFragment);

    for (const [name, original] of archive.packed) {
        if (!nativeFiles.test(name)) continue;
        const moduleName = path.basename(name, '.js');
        const result = patchVisibleLiterals(original.data.toString('utf8'), moduleName, translate);
        let source = result.source;
        if (moduleName === 'main') {
            const anchor = 'const electron_1 = require("electron");';
            source = replaceAnchor(source, anchor, `${anchor}\nif (!electron_1.app.commandLine.hasSwitch('lang')) electron_1.app.commandLine.appendSwitch('lang', 'ru');`);
            source = replaceAnchor(source, 'label: `Open ${electron_1.app.getName()}`', 'label: `Открыть ${electron_1.app.getName()}`');
        }
        if (moduleName === 'tray') {
            const helperStart = source.indexOf('function formatRunningAgentsLabel(count) {');
            const helperEnd = source.indexOf('\n/**\n * Creates a system tray icon', helperStart);
            if (helperStart < 0 || helperEnd < 0 || source.indexOf('function formatRunningAgentsLabel(count) {', helperStart + 1) >= 0) {
                throw new Error('Native tray label helper changed');
            }
            const helper = source.slice(helperStart, helperEnd).trimEnd();
            if (!helper.endsWith('\n}')) throw new Error('Native tray label helper boundary changed');
            const russianHelper = [
                'function formatRunningAgentsLabel(count) {',
                "    if (count <= 0) return 'Нет активных агентов';",
                "    const forms = {one:'активный агент',few:'активных агента',many:'активных агентов',other:'активных агентов'};",
                "    return `${count} ${forms[new Intl.PluralRules('ru').select(count)]}`;",
                '}',
            ].join('\n');
            source = source.slice(0, helperStart) + russianHelper + source.slice(helperEnd);
        }
        if (moduleName === 'ipcHandlers') {
            const labels = Object.fromEntries([...dictionary].filter(([key]) => /^[A-Z]/.test(key) && key.length <= 95));
            const anchor = 'function buildContextMenuTemplate(items, onSelect) {';
            source = replaceAnchor(source, anchor, `const localContextLabels = new Map(Object.entries(${JSON.stringify(labels)}));\n${anchor}`);
            source = replaceAnchor(source, "label: item.label ?? '',", "label: localContextLabels.get(item.label) ?? item.label ?? '',", 2);
        }
        if (source !== original.data.toString('utf8')) put(name, source);
    }
    return {image:repack(archive, changes), keyCount:dictionary.size, files:[...changes.keys()]};
}

function main() {
    const [action, installArg] = process.argv.slice(2);
    if (!['status','build','apply','restore'].includes(action)) throw new Error('Usage: node localize.cjs status|build|apply|restore [Antigravity directory]');
    const install = installArg ?? path.join(process.env.LOCALAPPDATA,'Programs','Antigravity');
    const archivePath = path.join(install,'resources','app.asar');
    const installed = fs.readFileSync(archivePath);
    const parsed = readAsar(installed);
    const appVersion = JSON.parse(parsed.packed.get('package.json').data).version;
    if (!/^\d+\.\d+\.\d+(?:[-+][a-z\d.-]+)?$/i.test(appVersion)) throw new Error('Invalid application version');
    const patched = parsed.packed.get('dist/preload.js').data.includes(marker);
    const versionDir = path.join(__dirname,'backups', appVersion);
    const backup = path.join(versionDir,'app.asar.original');
    const receipt = path.join(versionDir,'localization.json');
    console.log(JSON.stringify({appVersion, localizationVersion, localized:patched, installedSHA256:hash(installed), backup:fs.existsSync(backup)},null,2));
    if (action === 'status') return;
    if (action === 'restore' && !patched) return;
    if (action !== 'restore' && appVersion !== localizationVersion) throw new Error(`Localization needs review for ${appVersion}; last reviewed: ${localizationVersion}`);
    const original = patched ? fs.readFileSync(backup) : installed;
    if (patched && hash(original) !== JSON.parse(fs.readFileSync(receipt,'utf8')).originalSHA256) throw new Error('Backup does not match the recorded original');
    if (action === 'restore') {
        atomicWrite(archivePath, original);
        console.log('Original archive restored');
        return;
    }
    const result = build(original);
    fs.mkdirSync(versionDir,{recursive:true});
    const audit = {version:appVersion, originalSHA256:hash(original), localizedSHA256:hash(result.image), dictionaryKeys:result.keyCount, files:result.files};
    console.log(JSON.stringify(audit,null,2));
    if (action === 'build') {
        atomicWrite(path.join(versionDir,'app.asar.preview'),result.image);
        return;
    }
    if (fs.existsSync(backup)) {
        if (hash(fs.readFileSync(backup)) !== audit.originalSHA256) throw new Error('A different build already has a backup for this version');
    } else atomicWrite(backup,original);
    atomicWrite(receipt, Buffer.from(JSON.stringify(audit,null,2)+'\n'));
    if (hash(fs.readFileSync(archivePath)) !== hash(installed)) throw new Error('Installed archive changed while building');
    if (!installed.equals(result.image)) atomicWrite(archivePath,result.image);
    if (hash(fs.readFileSync(archivePath)) !== audit.localizedSHA256) throw new Error('Installed archive hash differs from build');
}

try { main(); }
catch (error) { console.error(error.message); process.exitCode = 1; }

