'use strict';

if (process.versions && process.versions.electron) process.noAsar = true;

const fs = (() => {
    if (process.versions && process.versions.electron) {
        try { return require('original-fs'); } catch {}
    }
    return require('node:fs');
})();
const path = require('node:path');
const vm = require('node:vm');
const {readAsar, repack, hash} = require('./asar.cjs');
const {patchVisibleLiterals} = require('./native.cjs');

const marker = '/* ANTIGRAVITY-LOCAL-RU */';
const {localizationVersion} = require('./supported.json');
const nativeFiles = /^dist\/(?:main|tray|ipcHandlers|updater|loadingOverlay|provisionSplash|customWindowControls|deviceChooser|cablev2|webauthn|webviewPopupSecurity|wsl|ideInstall\/wizardHtml|computer\/(?:computerTray|desktopTrayController)|remote\/(?:disconnectedPage|sshErrorText|sshPrompts|sshPromptPreload|remoteManager|sshConfigHosts|sshArgs|sshConnection|sshBridge|signInCallback))\.js$/;
const readJson = name => JSON.parse(fs.readFileSync(path.join(__dirname, name), 'utf8'));

function replaceAnchor(source, needle, replacement, expected = 1) {
    if (source.split(needle).length - 1 !== expected) throw new Error(`Unexpected anchor count: ${needle}`);
    return source.split(needle).join(replacement);
}

function replaceAnchors(source, pairs) {
    let out = source;
    for (const [needle, replacement, expected = 1] of pairs) {
        out = replaceAnchor(out, needle, replacement, expected);
    }
    return out;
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
    const dictionary = new Map(Object.entries({...readJson('ru-supplement.json'), ...base.text}));
    for (const [k, v] of Object.entries(reviewed)) {
        dictionary.delete(k);
        dictionary.set(k, v);
    }
    // Let stepSummaryCompound242 render all Explored/Ran/Edited combinations uniformly without typos or mixed phrasing
    for (const k of [...dictionary.keys()]) {
        if (/^(?:explored|exploring|edited|editing)(?:,\s*|\s+(?:files?|artifacts?))|\bran commands?,/i.test(k)) {
            dictionary.delete(k);
        }
    }
    const translate = value => dictionary.get(value) ?? value;
    const text = Object.fromEntries(dictionary);
    const {dialogs, menu, $schema, allowSourceEqual, ...restBase} = base;
    const baseMetadataSources = Array.isArray(restBase.localReviewUi?.metadataSources)
        ? restBase.localReviewUi.metadataSources
        : [];
    const extraMetadataSources = Object.keys(reviewed).filter(k =>
        k.length >= 48 && (
            /\bskill\b|\/swarm\b|Unreal Engine|scheduled background automations|Antigravity conversations programmatically/i.test(k)
        )
    );
    const mergedMetadataSources = [...new Set([...baseMetadataSources, ...extraMetadataSources])];
    const locale = {
        ...restBase,
        localReviewUi: {
            ...(restBase.localReviewUi || {}),
            metadataSources: mergedMetadataSources,
        },
        text,
        punctuationSkipSuffixes: Array.isArray(restBase.punctuationSkipSuffixes) && restBase.punctuationSkipSuffixes.length
            ? [...restBase.punctuationSkipSuffixes]
            : ['.', '!', '?', '…', ':', '»', ')'],
        valueMaps: {
            ...(restBase.valueMaps || {}),
            localTimeUnit: {ms:'мс',s:'с',m:'мин',h:'ч',d:'дн.',w:'нед.',mo:'мес.',y:'г.'},
            localPermission: {Default:'По умолчанию',Auto:'Авто',Turbo:'Турбо','Request Review':'С подтверждением'},
            localStartState240: {Starting:'Запуск',Started:'Запущено'},
            pendingTail241: {' Sends after the current step.':' Будет отправлено после текущего шага.',' Waiting for agent to stop.':' Ожидание остановки агента.',' Agent is idle.':' Агент простаивает.',' Agent is idle. Use Send all or cancel.':' Агент простаивает. Нажмите «Отправить все» или отмените.',' Use Send all or cancel.':' Нажмите «Отправить все» или отмените.'},
            localLimitType: {'weekly limit':'недельного лимита','5-hour limit':'5-часового лимита','daily limit':'дневного лимита'},
            localLimitAccusative: {'weekly limit':'недельный лимит','5-hour limit':'5-часовой лимит','daily limit':'дневной лимит'},
            contextUnit240: {k:'К',m:'млн',b:'млрд'},
            noMatchNoun242: {
                settings:'Нет настроек',sites:'Нет сайтов',plugins:'Нет плагинов',
                customizations:'Нет настроек',automations:'Нет задач автоматизации',
                connectors:'Нет подключений',tools:'Нет инструментов',skills:'Нет навыков',
                rules:'Нет правил',workflows:'Нет сценариев',files:'Нет файлов',
                items:'Нет элементов',commands:'Нет команд',flags:'Нет флагов',
                hosts:'Нет хостов',models:'Нет моделей',conversations:'Нет диалогов',
                projects:'Нет проектов',workspaces:'Нет рабочих областей',results:'Нет результатов',
            },
            englishMonthGenitive240: {
                jan:'янв.',january:'января',feb:'февр.',february:'февраля',mar:'мар.',march:'марта',
                apr:'апр.',april:'апреля',may:'мая',jun:'июн.',june:'июня',jul:'июл.',july:'июля',
                aug:'авг.',august:'августа',sep:'сент.',sept:'сент.',september:'сентября',oct:'окт.',october:'октября',
                nov:'нояб.',november:'ноября',dec:'дек.',december:'декабря',
            },
        },
        valueRules: {
            ...(restBase.valueRules || {}),
            compactDuration: [
                {pattern:'(\\d+)ms', flags:'g', template:'{1} мс'},
                {pattern:'(\\d+)d', flags:'g', template:'{1} д'},
                {pattern:'(\\d+)h', flags:'g', template:'{1} ч'},
                {pattern:'(\\d+)m(?!s)', flags:'g', template:'{1} мин'},
                {pattern:'(\\d+)s', flags:'g', template:'{1} с'},
                {pattern:'<\\s*1m', flags:'gi', template:'менее 1 мин'},
            ],
            localPlanSuffix240: [
                {pattern:'\\bTrial\\b', flags:'gi', template:'Пробный'},
                {pattern:'\\bFree\\b', flags:'gi', template:'Бесплатный'},
            ],
            stepPlanParts240: [
                {pattern:'(\\d+)/(\\d+)\\s+steps?', flags:'gi', template:'{1}/{2} шагов'},
                {pattern:'(\\d+)\\s+failed', flags:'gi', template:'ошибок: {1}'},
                {pattern:'(\\d+)\\s+skipped', flags:'gi', template:'пропущено: {1}'},
                {pattern:'\\.\\s*Hide plan$', flags:'i', template:'. Скрыть план'},
                {pattern:'\\.\\s*Show plan$', flags:'i', template:'. Показать план'},
            ],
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
            quotaModelAndThis240: [
                {pattern:'^this model$', flags:'i', template:'этой моделью'},
                {pattern:'\\bOrchestrator\\b', flags:'g', template:'Оркестратор'},
                {pattern:'\\(Thinking\\)', flags:'gi', template:'(с рассуждениями)'},
                {pattern:'\\(Extra[- ]High\\)', flags:'gi', template:'(Экстра)'},
                {pattern:'\\(Max(?:imum)?\\)', flags:'gi', template:'(Максимальный)'},
                {pattern:'\\(High\\)', flags:'gi', template:'(Высокий)'},
                {pattern:'\\(Medium\\)', flags:'gi', template:'(Средний)'},
                {pattern:'\\(Low\\)', flags:'gi', template:'(Низкий)'},
                {pattern:'\\(Minimal\\)', flags:'gi', template:'(Минимальный)'},
            ],
            quotaTail240: [
                {pattern:'\\s*Your 5-hour usage limit has been reached\\.\\s*It will refresh on (.+?)\\.', flags:'i', template:' 5-часовой лимит использования исчерпан. Он обновится {1}.'},
                {pattern:'\\s*Your 5-hour usage limit has been reached\\.', flags:'i', template:' 5-часовой лимит использования исчерпан.'},
                {pattern:"\\s*Your plan's baseline quota will refresh on (.+?)\\.", flags:'i', template:' Базовая квота вашего тарифа обновится {1}.'},
                {pattern:'\\s*To continue using this model now, enable AI Credit overages\\.', flags:'i', template:' Чтобы продолжить использовать эту модель сейчас, включите доплату кредитами ИИ.'},
            ],
            stepCompoundParts242: [
                {pattern:'\\bExplored artifacts\\b', template:'Исследованы артефакты'},
                {pattern:'\\bExplored artifact\\b', template:'Исследован артефакт'},
                {pattern:'\\bExplored files\\b', template:'Исследованы файлы'},
                {pattern:'\\bExplored file\\b', template:'Исследован файл'},
                {pattern:'\\bExplored\\b', template:'Исследовано'},
                {pattern:'\\bExploring artifacts\\b', template:'Исследование артефактов'},
                {pattern:'\\bExploring artifact\\b', template:'Исследование артефакта'},
                {pattern:'\\bExploring files\\b', template:'Исследование файлов'},
                {pattern:'\\bExploring file\\b', template:'Исследование файла'},
                {pattern:'\\bExploring\\b', template:'Исследование'},
                {pattern:'\\bRan commands\\b', template:'Выполнены команды'},
                {pattern:'\\bRan command\\b', template:'Выполнена команда'},
                {pattern:'\\bran commands\\b', template:'выполнены команды'},
                {pattern:'\\bran command\\b', template:'выполнена команда'},
                {pattern:'\\bRunning commands\\b', template:'Выполнение команд'},
                {pattern:'\\bRunning command\\b', template:'Выполнение команды'},
                {pattern:'\\brunning commands\\b', template:'выполнение команд'},
                {pattern:'\\brunning command\\b', template:'выполнение команды'},
                {pattern:'\\bEdited artifacts\\b', template:'Изменены артефакты'},
                {pattern:'\\bEdited artifact\\b', template:'Изменён артефакт'},
                {pattern:'\\bEdited files\\b', template:'Изменены файлы'},
                {pattern:'\\bEdited file\\b', template:'Изменён файл'},
                {pattern:'\\bEdited\\b', template:'Изменено'},
                {pattern:'\\bedited artifacts\\b', template:'изменены артефакты'},
                {pattern:'\\bedited artifact\\b', template:'изменён артефакт'},
                {pattern:'\\bedited files\\b', template:'изменены файлы'},
                {pattern:'\\bedited file\\b', template:'изменён файл'},
                {pattern:'\\bedited\\b', template:'изменено'},
                {pattern:'\\bEditing artifacts\\b', template:'Изменение артефактов'},
                {pattern:'\\bEditing artifact\\b', template:'Изменение артефакта'},
                {pattern:'\\bEditing files\\b', template:'Изменение файлов'},
                {pattern:'\\bEditing file\\b', template:'Изменение файла'},
                {pattern:'\\bEditing\\b', template:'Изменение'},
                {pattern:'\\bediting artifacts\\b', template:'изменение артефактов'},
                {pattern:'\\bediting artifact\\b', template:'изменение артефакта'},
                {pattern:'\\bediting files\\b', template:'изменение файлов'},
                {pattern:'\\bediting file\\b', template:'изменение файла'},
                {pattern:'\\bediting\\b', template:'изменение'},
            ],
            agentRoleSuffix242: [
                {pattern:'\\(research\\)$', flags:'i', template:'(исследование)'},
                {pattern:'\\(self\\)$', flags:'i', template:'(локально)'},
                {pattern:'\\(worker\\)$', flags:'i', template:'(исполнитель)'},
                {pattern:'\\(subagent\\)$', flags:'i', template:'(субагент)'},
                {pattern:'\\(browser\\)$', flags:'i', template:'(браузер)'},
                {pattern:'\\(computer\\)$', flags:'i', template:'(компьютер)'},
                {pattern:'\\(coordinator\\)$', flags:'i', template:'(координатор)'},
                {pattern:'\\(explore\\)$', flags:'i', template:'(поиск по коду)'},
                {pattern:'\\(general\\)$', flags:'i', template:'(универсальный)'},
            ],
        },
        patterns: [
            {id:'yourPlanFixed240', pattern:'^Your plan:\\s*(.+)$', flags:'i', template:'Ваш тариф: {1}', replace:{1:'localPlanSuffix240'}},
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
            {id:'groupResetsIn237', pattern:'^(.+?),\\s*resets in ((?:\\d+[dhms]\\s*)+|<\\s*1m)$', flags:'i', template:'{1}, сброс через {2}', replace:{1:'quotaModelNames', 2:'compactDuration'}},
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
            {id:'contextWindowAria240', pattern:'^(\\d+(?:[.,]\\d+)?)%\\s+of\\s+the\\s+context\\s+window\\s+used$', flags:'i', template:'Использовано {1}% контекстного окна', replace:{1:'contextCount240'}},
            {id:'contextTokensBoth240', pattern:'^(\\d+(?:[.,]\\d+)?)([KMB])\\s+of\\s+(\\d+(?:[.,]\\d+)?)([KMB])\\s+tokens$', flags:'i', template:'{1} {2} из {3} {4} токенов', replace:{1:'contextCount240',2:'contextUnit240',3:'contextCount240',4:'contextUnit240'}},
            {id:'contextTokensLeftPlain240', pattern:'^(\\d+(?:[.,]\\d+)?)\\s+of\\s+(\\d+(?:[.,]\\d+)?)([KMB])\\s+tokens$', flags:'i', template:'{1} из {2} {3} токенов', replace:{1:'contextCount240',2:'contextCount240',3:'contextUnit240'}},
            {id:'contextTokensRightPlain240', pattern:'^(\\d+(?:[.,]\\d+)?)([KMB])\\s+of\\s+(\\d+(?:[.,]\\d+)?)\\s+tokens$', flags:'i', template:'{1} {2} из {3} токенов', replace:{1:'contextCount240',2:'contextUnit240',3:'contextCount240'}},
            {id:'contextTokensBothPlain240', pattern:'^(\\d+(?:[.,]\\d+)?)\\s+of\\s+(\\d+(?:[.,]\\d+)?)\\s+tokens$', flags:'i', template:'{1} из {2} токенов', replace:{1:'contextCount240',2:'contextCount240'}},
            {id:'updatedToday240', pattern:'^Updated\\s+today$', flags:'i', template:'Обновлено сегодня'},
            {id:'updatedYesterday240', pattern:'^Updated\\s+yesterday$', flags:'i', template:'Обновлено вчера'},
            {id:'updatedJustNow240', pattern:'^Updated\\s+just\\s+now$', flags:'i', template:'Обновлено только что'},
            {id:'updatedAgo240', pattern:'^Updated\\s+(\\d+(?:\\.\\d+)?)(ms|s|m|h|d|w|mo|y)\\s+ago$', flags:'i', template:'Обновлено {1} {2} назад', replace:{2:'localTimeUnit'}},
            {id:'updatedDateDayMonth240', pattern:'^Updated\\s+(\\d{1,2})\\s+(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)(.*)$', flags:'i', template:'Обновлено {1} {2}{3}', replace:{2:'englishMonthGenitive240'}},
            {id:'updatedDateMonthDay240', pattern:'^Updated\\s+(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\\s+(\\d{1,2})(.*)$', flags:'i', template:'Обновлено {2} {1}{3}', replace:{1:'englishMonthGenitive240'}},
            {id:'updatedDate240', pattern:'^Updated\\s+(.+)$', flags:'i', template:'Обновлено {1}'},
            {id:'deleteProjectConversations240', pattern:'^Permanently delete (.+?) including ([\\d,\\u00A0\\u202F ]+) active conversations?\\.?$', flags:'i', pluralGroup:2, templates:{one:'Удалить проект «{1}» навсегда вместе с {2} активным диалогом.',few:'Удалить проект «{1}» навсегда вместе с {2} активными диалогами.',many:'Удалить проект «{1}» навсегда вместе с {2} активными диалогами.',other:'Удалить проект «{1}» навсегда вместе с {2} активными диалогами.'}},
            {id:'imagePreviewNumber240', pattern:'^Open image preview (\\d+) of (\\d+)$', flags:'i', template:'Открыть просмотр изображения {1} из {2}'},
            {id:'videoPreviewNumber240', pattern:'^Open video preview (\\d+) of (\\d+)$', flags:'i', template:'Открыть просмотр видео {1} из {2}'},
            {id:'diffMoreLines240', pattern:'^\\+(\\d+)\\s+more\\s+lines?$', flags:'i', pluralGroup:1, templates:{one:'+ ещё {1} строка', few:'+ ещё {1} строки', many:'+ ещё {1} строк', other:'+ ещё {1} строк'}},
            {id:'ellipsisMoreLines240', pattern:'^\\.{3}\\s*(\\d+)\\s+lines?$', flags:'i', pluralGroup:1, templates:{one:'… ещё {1} строка', few:'… ещё {1} строки', many:'… ещё {1} строк', other:'… ещё {1} строк'}},
            {id:'diffLineStats240', pattern:'^(\\d+)\\s+lines added,\\s*(\\d+)\\s+lines removed$', flags:'i', template:'Добавлено строк: {1}, удалено: {2}'},
            {id:'filesChangedCount240', pattern:'^(\\d+)\\s+files?\\s+changed$', flags:'i', pluralGroup:1, templates:{one:'Изменён {1} файл', few:'Изменено {1} файла', many:'Изменено {1} файлов', other:'Изменено {1} файлов'}},
            {id:'tasksRunningCount240', pattern:'^(\\d+)\\s+tasks?\\s+running$', flags:'i', pluralGroup:1, templates:{one:'Выполняется {1} задача', few:'Выполняются {1} задачи', many:'Выполняется {1} задач', other:'Выполняется {1} задач'}},
            {id:'commentsCount240', pattern:'^(\\d+)\\s+comments?$', flags:'i', pluralGroup:1, templates:{one:'{1} комментарий', few:'{1} комментария', many:'{1} комментариев', other:'{1} комментариев'}},
            {id:'needingInput240', pattern:'^(\\d+)\\s+needing your input$', flags:'i', template:'Требуют вашего ответа: {1}'},
            {id:'accountsCount240', pattern:'^(\\d+)\\s+accounts?$', flags:'i', pluralGroup:1, templates:{one:'{1} аккаунт', few:'{1} аккаунта', many:'{1} аккаунтов', other:'{1} аккаунтов'}},
            {id:'usersCount240', pattern:'^(\\d+)\\s+users?$', flags:'i', pluralGroup:1, templates:{one:'{1} пользователь', few:'{1} пользователя', many:'{1} пользователей', other:'{1} пользователей'}},
            {id:'rowsOfRows240', pattern:'^([\\d,\\u00A0\\u202F ]+)\\s*/\\s*([\\d,\\u00A0\\u202F ]+)\\s+rows$', flags:'i', template:'{1} / {2} строк'},
            {id:'rowsCount240', pattern:'^(\\d+)\\s+rows?$', flags:'i', pluralGroup:1, templates:{one:'{1} строка', few:'{1} строки', many:'{1} строк', other:'{1} строк'}},
            {id:'hiddenHosts240', pattern:'^(\\d+)\\s+hidden hosts?$', flags:'i', pluralGroup:1, templates:{one:'{1} скрытый хост', few:'{1} скрытых хоста', many:'{1} скрытых хостов', other:'{1} скрытых хостов'}},
            {id:'stepsParens240', pattern:'^\\((\\d+)\\s+steps?\\)$', flags:'i', pluralGroup:1, templates:{one:'({1} шаг)', few:'({1} шага)', many:'({1} шагов)', other:'({1} шагов)'}},
            {id:'toolsDisabled240', pattern:'^(\\d+)\\s+tools?\\s+disabled$', flags:'i', pluralGroup:1, templates:{one:'Отключён {1} инструмент', few:'Отключены {1} инструмента', many:'Отключено {1} инструментов', other:'Отключено {1} инструментов'}},
            {id:'toolsEnabled240', pattern:'^(\\d+)\\s+tools?\\s+enabled$', flags:'i', pluralGroup:1, templates:{one:'Включён {1} инструмент', few:'Включены {1} инструмента', many:'Включено {1} инструментов', other:'Включено {1} инструментов'}},
            {id:'toolsCount240', pattern:'^(\\d+)\\s+tools?$', flags:'i', pluralGroup:1, templates:{one:'{1} инструмент', few:'{1} инструмента', many:'{1} инструментов', other:'{1} инструментов'}},
            {id:'blockedCount240', pattern:'^(\\d+)\\s+blocked$', flags:'i', template:'Заблокировано: {1}'},
            {id:'plusMoreShowAll240', pattern:'^\\+(\\d+)\\s+more\\s+\\(Show all\\)$', flags:'i', template:'+ ещё {1} (Показать все)'},
            {id:'dotPlusMore240', pattern:'^[·•]\\s*\\+(\\d+)\\s+more$', flags:'i', template:'· ещё +{1}'},
            {id:'andMoreCount240', pattern:'^and\\s+(\\d+)\\s+more$', flags:'i', template:'и ещё {1}'},
            {id:'showMoreRemaining240', pattern:'^Show\\s+(\\d+)\\s+more\\s+\\((\\d+)\\s+remaining\\)$', flags:'i', template:'Показать ещё {1} (осталось: {2})'},
            {id:'showMoreDots240', pattern:'^Show\\s+(\\d+)\\s+more\\.\\.\\.$', flags:'i', template:'Показать ещё {1}…'},
            {id:'showMoreCount240', pattern:'^Show\\s+(\\d+)\\s+more$', flags:'i', template:'Показать ещё {1}'},
            {id:'seeMoreCount240', pattern:'^See\\s+(\\d+)\\s+more$', flags:'i', template:'Показать ещё {1}'},
            {id:'showAllHidden240', pattern:'^Show all\\s+\\((\\d+)\\s+hidden\\)$', flags:'i', template:'Показать все (скрыто: {1})'},
            {id:'showMoreSubagents240', pattern:'^Show\\s+(\\d+)\\s+more\\s+subagents?$', flags:'i', template:'Показать ещё субагентов: {1}'},
            {id:'showingFirstRefs240', pattern:'^Showing first\\s+(\\d+)\\s+references$', flags:'i', template:'Показаны первые {1} упоминаний'},
            {id:'maxAttachments240', pattern:'^Maximum\\s+(\\d+)\\s+attachments reached$', flags:'i', template:'Достигнут лимит вложений: {1}'},
            {id:'voiceSpeed240', pattern:'^Voice Speed,\\s*([\\d.]+)x$', flags:'i', template:'Скорость речи: {1}x'},
            {id:'pushedCommits240', pattern:'^Pushed\\s+(\\d+)\\s+commits?\\s+to\\s+(.+?)\\.$', flags:'i', pluralGroup:1, templates:{one:'Отправлен {1} коммит в {2}.', few:'Отправлено {1} коммита в {2}.', many:'Отправлено {1} коммитов в {2}.', other:'Отправлено {1} коммитов в {2}.'}},
            {id:'permissionColon240', pattern:'^Permission:\\s*(.+)$', flags:'i', template:'Разрешение: {1}'},
            {id:'costSummaryColon240', pattern:'^Cost summary:\\s*(.+)$', flags:'i', template:'Сводка расходов: {1}'},
            {id:'acceptInvite240', pattern:'^Accept invitation to\\s+(.+)$', flags:'i', template:'Принять приглашение в {1}'},
            {id:'declineInvite240', pattern:'^Decline invitation to\\s+(.+)$', flags:'i', template:'Отклонить приглашение в {1}'},
            {id:'hideSidebar240', pattern:'^Hide\\s+(.+?)\\s+from sidebar$', flags:'i', template:'Скрыть «{1}» с боковой панели'},
            {id:'showSidebar240', pattern:'^Show\\s+(.+?)\\s+in sidebar$', flags:'i', template:'Показать «{1}» на боковой панели'},
            {id:'moreActionsFor240', pattern:'^More actions for\\s+(.+)$', flags:'i', template:'Дополнительные действия: {1}'},
            {id:'micBlockedAllow240', pattern:'^Microphone blocked\\.\\s*Allow in\\s+(.+?)\\.$', flags:'i', template:'Микрофон заблокирован. Разрешите доступ в {1}.'},
            {id:'pageFailedLoad240', pattern:'^Page\\s+(.+?)\\s+failed to load$', flags:'i', template:'Не удалось загрузить страницу {1}'},
            {id:'failedLoadPage240', pattern:'^Failed to load page\\s+(.+?):\\s*(.+)$', flags:'i', template:'Не удалось загрузить страницу {1}: {2}'},
            {id:'goToPage240', pattern:'^Go to page\\s+(.+)$', flags:'i', template:'Перейти на страницу {1}'},
            {id:'stepsDoneShort240', pattern:'^(\\d+)\\s+of\\s+(\\d+)\\s+steps done$', flags:'i', template:'Выполнено шагов: {1} из {2}'},
            {id:'planStepsDone240', pattern:'^Plan,\\s*(\\d+)\\s+of\\s+(\\d+)\\s+steps done$', flags:'i', template:'План: выполнено шагов {1} из {2}'},
            {id:'activeAndArchivedConversations240', pattern:'^([\\d,\\u00A0\\u202F ]+)\\s+active conversations?\\s+and\\s+([\\d,\\u00A0\\u202F ]+)\\s+archived conversations?$', flags:'i', template:'{1} активных и {2} архивных диалогов'},
            {id:'activeConversationsCount240', pattern:'^([\\d,\\u00A0\\u202F ]+)\\s+active conversations?$', flags:'i', pluralGroup:1, templates:{one:'{1} активный диалог', few:'{1} активных диалога', many:'{1} активных диалогов', other:'{1} активных диалогов'}},
            {id:'archivedConversationsCount240', pattern:'^([\\d,\\u00A0\\u202F ]+)\\s+archived conversations?$', flags:'i', pluralGroup:1, templates:{one:'{1} архивный диалог', few:'{1} архивных диалога', many:'{1} архивных диалогов', other:'{1} архивных диалогов'}},
            {id:'labelTokensCount240', pattern:'^(.+?):\\s*(\\d+(?:[.,]\\d+)?[KMB]?)\\s+tokens$', flags:'i', template:'{1}: {2} токенов'},
            {id:'parensTokensCount240', pattern:'^\\((\\d+(?:[.,]\\d+)?[KMB]?)\\s+tokens\\)$', flags:'i', template:'({1} токенов)'},
            {id:'expiresIn240', pattern:'^,\\s*expires\\s+(.+)$', flags:'i', template:', истекает {1}'},
            {id:'subagentsCount240', pattern:'^(\\d+)\\s+subagents?$', flags:'i', pluralGroup:1, templates:{one:'{1} субагент', few:'{1} субагента', many:'{1} субагентов', other:'{1} субагентов'}},
            {id:'startedSubagents240', pattern:'^(Starting|Started)\\s+(\\d+)\\s+subagents?$', flags:'i', pluralGroup:2, templates:{one:'{1} {2} субагент', few:'{1} {2} субагента', many:'{1} {2} субагентов', other:'{1} {2} субагентов'}, replace:{1:'localStartState240'}},
            {id:'stepPlanChip240', pattern:'^((?:\\d+\\/\\d+\\s+steps?(?:\\s*[·•]\\s*\\d+\\s+(?:failed|skipped))*)(?:\\.\\s*(?:Hide|Show) plan)?)$', flags:'i', template:'{1}', replace:{1:'stepPlanParts240'}},
            {id:'stepPlanFailedOnly240', pattern:'^(\\d+\\s+failed(?:\\s*[·•]\\s*\\d+\\s+skipped)?(?:\\.\\s*(?:Hide|Show) plan)?)$', flags:'i', template:'{1}', replace:{1:'stepPlanParts240'}},
            {id:'stepPlanSkippedOnly240', pattern:'^(\\d+\\s+skipped(?:\\.\\s*(?:Hide|Show) plan)?)$', flags:'i', template:'{1}', replace:{1:'stepPlanParts240'}},
            {id:'waitingCount240', pattern:'^(\\d+)\\s+waiting$', flags:'i', template:'Ожидают: {1}'},
            {id:'selectedCount240', pattern:'^(\\d+)\\s+selected$', flags:'i', template:'Выбрано: {1}'},
            {id:'resultsCount240', pattern:'^(\\d+)\\s+results?$', flags:'i', pluralGroup:1, templates:{one:'{1} результат', few:'{1} результата', many:'{1} результатов', other:'{1} результатов'}},
            {id:'projectsCount240', pattern:'^(\\d+)\\s+projects?$', flags:'i', pluralGroup:1, templates:{one:'{1} проект', few:'{1} проекта', many:'{1} проектов', other:'{1} проектов'}},
            {id:'aiCreditsMinModel240', pattern:'^You need at least ([\\d,\\u00A0\\u202F ]+) AI Credits to send messages\\. To continue using (.+?) now, purchase more AI Credits\\.(.*)$', flags:'i', pluralGroup:1, templates:{one:'Для отправки сообщений нужен минимум {1} кредит ИИ. Чтобы продолжить работу с {2} сейчас, купите дополнительные кредиты ИИ.{3}', few:'Для отправки сообщений нужно минимум {1} кредита ИИ. Чтобы продолжить работу с {2} сейчас, купите дополнительные кредиты ИИ.{3}', many:'Для отправки сообщений нужно минимум {1} кредитов ИИ. Чтобы продолжить работу с {2} сейчас, купите дополнительные кредиты ИИ.{3}', other:'Для отправки сообщений нужно минимум {1} кредитов ИИ. Чтобы продолжить работу с {2} сейчас, купите дополнительные кредиты ИИ.{3}'}, replace:{2:'quotaModelAndThis240', 3:'quotaTail240'}},
            {id:'aiCreditsMoreModel240', pattern:'^You need more AI Credits to send messages\\. To continue using (.+?) now, purchase more AI Credits\\.(.*)$', flags:'i', template:'Для отправки сообщений нужно больше кредитов ИИ. Чтобы продолжить работу с {1} сейчас, купите дополнительные кредиты ИИ.{2}', replace:{1:'quotaModelAndThis240', 2:'quotaTail240'}},
            {id:'quotaFiveHourRefresh240', pattern:'^Your 5-hour usage limit has been reached\\.\\s*It will refresh on (.+?)\\.(.*)$', flags:'i', template:'5-часовой лимит использования исчерпан. Он обновится {1}.{2}', replace:{2:'quotaTail240'}},
            {id:'quotaFiveHourOnly240', pattern:'^Your 5-hour usage limit has been reached\\.(.*)$', flags:'i', template:'5-часовой лимит использования исчерпан.{1}', replace:{1:'quotaTail240'}},
            {id:'quotaBaselineRefresh240', pattern:"^Your plan's baseline quota will refresh on (.+?)\\.(.*)$", flags:'i', template:'Базовая квота вашего тарифа обновится {1}.{2}', replace:{2:'quotaTail240'}},
            {id:'quotaResetModel240', pattern:'^Your quota for (.+?) will reset on (.+?)\\.\\s*Switch to another available model to continue\\.$', flags:'i', template:'Квота для {1} сбросится {2}. Переключитесь на другую доступную модель, чтобы продолжить.', replace:{1:'quotaModelAndThis240'}},
            {id:'quotaReachedModel240', pattern:'^Your quota for (.+?) has been reached\\.\\s*Switch to another available model to continue\\.$', flags:'i', template:'Квота для {1} исчерпана. Переключитесь на другую доступную модель, чтобы продолжить.', replace:{1:'quotaModelAndThis240'}},
            {id:'sortFilterConvs241', pattern:'^Sort and filter conversations \\((\\d+) active\\)$', flags:'i', template:'Сортировка и фильтры диалогов (активно: {1})'},
            {id:'rewindBefore241', pattern:'^Rewind to before (.+)$', flags:'i', template:'Откатить до: {1}'},
            {id:'sourceNumber241', pattern:'^Source (\\d+)$', flags:'i', template:'Источник {1}'},
            {id:'lineArrow241', pattern:'^Line (\\d+) (?:\\u2192|->) (\\d+)$', flags:'i', template:'Строка {1} → {2}'},
            {id:'openingHost241', pattern:'^Opening (.+)$', flags:'i', template:'Открытие {1}'},
            {id:'embedBlocked241', pattern:'^Blocked or slow to embed\\. Open it in (.+) instead\\.$', flags:'i', template:'Страница заблокирована или медленно встраивается. Откройте её в {1}.'},
            {id:'openInPlace241', pattern:'^Open in (.+)$', flags:'i', template:'Открыть в {1}'},
            {id:'configureAgentPerm241', pattern:'^Configure what the agent can do in local and (.+) conversations\\.$', flags:'i', template:'Настройте, что агент может делать в локальных диалогах и в диалогах: {1}.'},
            {id:'controlsPermFor241', pattern:'^Controls permissions for (.+) conversations\\.$', flags:'i', template:'Управляет разрешениями для диалогов: {1}.'},
            {id:'startedSubagentsLive241', pattern:'^(Starting|Started)\\s+(\\d+)\\s+subagents?,\\s*Watch live$', flags:'i', pluralGroup:2, templates:{one:'{1} {2} субагент, смотреть вживую', few:'{1} {2} субагента, смотреть вживую', many:'{1} {2} субагентов, смотреть вживую', other:'{1} {2} субагентов, смотреть вживую'}, replace:{1:'localStartState240'}},
            {id:'cancelSendingMsg241', pattern:'^Cancel sending message:\\s*(.+)$', flags:'i', template:'Отменить отправку сообщения: {1}'},
            {id:'agentRunsCurrent241', pattern:'^Where the agent runs, current:\\s*(.+)$', flags:'i', template:'Где работает агент, сейчас: {1}'},
            {id:'removeContextFrom241', pattern:'^Remove context from (.+)$', flags:'i', template:'Убрать контекст: {1}'},
            {id:'detachedAt241', pattern:'^Detached at (.+)$', flags:'i', template:'Отсоединено на {1}'},
            {id:'checkedOutIn241', pattern:'^Checked out in (.+)$', flags:'i', template:'Уже открыта в {1}'},
            {id:'modeColon241', pattern:'^Mode:\\s*(.+)$', flags:'i', template:'Режим: {1}'},
            {id:'changeModelCurrent241', pattern:'^Change (.+?) model, currently (.+)$', flags:'i', template:'Сменить модель ({1}), сейчас: {2}'},
            {id:'chooseModelFor241', pattern:'^Choose model for (.+)$', flags:'i', template:'Выбрать модель: {1}'},
            {id:'modelsFor241', pattern:'^Models for (.+)$', flags:'i', template:'Модели: {1}'},
            {id:'backToModes241', pattern:'^Back to modes, choose model for (.+)$', flags:'i', template:'Назад к режимам, выбрать модель: {1}'},
            {id:'thinkingEffortFor241', pattern:'^Thinking effort for (.+)$', flags:'i', template:'Уровень рассуждений: {1}'},
            {id:'resetsInShort241', pattern:'^Resets in (.+)$', flags:'i', template:'Сброс через {1}', replace:{1:'compactDuration'}},
            {id:'sendMessageKeys241', pattern:'^Send Message (.+)$', flags:'i', template:'Отправить сообщение {1}'},
            {id:'movedQueuedMsg241', pattern:'^Moved queued message to position (\\d+) of (\\d+)$', flags:'i', template:'Сообщение в очереди перемещено на позицию {1} из {2}'},
            {id:'reorderColon241', pattern:'^Reorder:\\s*(.+)$', flags:'i', template:'Изменить порядок: {1}'},
            {id:'couldNotOpenFolder241', pattern:'^Could not open folder:\\s*(.+)$', flags:'i', template:'Не удалось открыть папку: {1}'},
            {id:'moveConvToProject241', pattern:'^Move this conversation to "(.+)"\\?$', flags:'i', template:'Переместить этот диалог в «{1}»?'},
            {id:'topicColon241', pattern:'^Topic:\\s*(.+)$', flags:'i', template:'Тема: {1}'},
            {id:'failedLoadMcp241', pattern:'^Failed to load MCP servers:\\s*(.+)$', flags:'i', template:'Не удалось загрузить серверы MCP: {1}'},
            {id:'failedAddServer241', pattern:'^Failed to add server:\\s*(.*)$', flags:'i', template:'Не удалось добавить сервер: {1}'},
            {id:'failedStartSignIn241', pattern:'^Failed to start sign-in to (.+?):\\s*(.+)$', flags:'i', template:'Не удалось начать вход в {1}: {2}'},
            {id:'invitedBy241', pattern:'^Invited by @(.+)$', flags:'i', template:'Приглашает @{1}'},
            {id:'invitesCount241', pattern:'^(\\d+) invites?$', flags:'i', pluralGroup:1, templates:{one:'{1} приглашение', few:'{1} приглашения', many:'{1} приглашений', other:'{1} приглашений'}},
            {id:'projectInvitesCount241', pattern:'^(\\d+) project invitations?$', flags:'i', pluralGroup:1, templates:{one:'{1} приглашение в проект', few:'{1} приглашения в проекты', many:'{1} приглашений в проекты', other:'{1} приглашений в проекты'}},
            {id:'unmuteMicKey241', pattern:'^Unmute mic \\((.+)\\)$', flags:'i', template:'Включить микрофон ({1})'},
            {id:'muteMicKey241', pattern:'^Mute mic \\((.+)\\)$', flags:'i', template:'Выключить микрофон ({1})'},
            {id:'attachmentsCount241', pattern:'^(\\d+) attachments?$', flags:'i', pluralGroup:1, templates:{one:'{1} вложение', few:'{1} вложения', many:'{1} вложений', other:'{1} вложений'}},
            {id:'msgPendingCount241', pattern:'^Message pending\\. (\\d+) messages pending\\.( Sends after the current step\\.| Waiting for agent to stop\\.| Agent is idle\\. Use Send all or cancel\\.| Agent is idle\\.)?$', flags:'i', template:'Сообщений в ожидании: {1}.{2}', replace:{2:'pendingTail241'}},
            {id:'msgPendingOne241', pattern:'^Message pending\\.( Sends after the current step\\.| Waiting for agent to stop\\.| Agent is idle\\. Use Send all or cancel\\.| Agent is idle\\.)?$', flags:'i', template:'Сообщение ожидает отправки.{1}', replace:{1:'pendingTail241'}},
            {id:'pendingNotSent241', pattern:'^(\\d+) pending messages? not sent\\.( Use Send all or cancel\\.)?$', flags:'i', template:'Неотправленных сообщений в очереди: {1}.{2}', replace:{2:'pendingTail241'}},
            {id:'skillsNotUploadedReason241', pattern:'^(.+?)\\s+(\\d+) skills? (?:was|were) not uploaded\\.$', flags:'i', template:'{1} Не загружено навыков: {2}.'},
            {id:'skillsNotUploaded241', pattern:'^(\\d+) skills? (?:was|were) not uploaded\\.$', flags:'i', template:'Не загружено навыков: {1}.'},
            {id:'expiresLeft241', pattern:'^(.+?) [·•] Expires (.+?) \\((.+?) left\\)$', flags:'i', template:'{1} · Истекает {2} (осталось: {3})'},
            {id:'todayAt242', pattern:'^Today\\s+(.+)$', flags:'i', template:'Сегодня, {1}'},
            {id:'yesterdayAt242', pattern:'^Yesterday\\s+(.+)$', flags:'i', template:'Вчера, {1}'},
            {id:'thoughtFor242', pattern:'^Thought\\s+for\\s+((?:<\\s*)?\\d+(?:\\.\\d+)?\\s*(?:ms|[dhms])(?:\\s+\\d+(?:\\.\\d+)?\\s*(?:ms|[dhms]))*)$', flags:'i', template:'Размышлял: {1}', replace:{1:'compactDuration'}},
            {id:'thinkingFor242', pattern:'^Thinking\\s+for\\s+((?:<\\s*)?\\d+(?:\\.\\d+)?\\s*(?:ms|[dhms])(?:\\s+\\d+(?:\\.\\d+)?\\s*(?:ms|[dhms]))*)$', flags:'i', template:'Размышляет: {1}', replace:{1:'compactDuration'}},
            {id:'goToTurn242', pattern:'^Go to turn (\\d+) of (\\d+)$', flags:'i', template:'Перейти к ходу {1} из {2}'},
            {id:'turnColon242', pattern:'^Turn:\\s*(\\d+)/(\\d+)$', flags:'i', template:'Ход: {1}/{2}'},
            {id:'questionOf242', pattern:'^Question (\\d+) of (\\d+)$', flags:'i', template:'Вопрос {1} из {2}'},
            {id:'openImageOf242', pattern:'^Open image (\\d+) of (\\d+)$', flags:'i', template:'Открыть изображение {1} из {2}'},
            {id:'contextWindowAbout242', pattern:'^Context window about (.+)$', flags:'i', template:'Контекстное окно: около {1}'},
            {id:'pctFullCompacted242', pattern:'^(\\d+)%\\s+full,\\s+compacted since the last response$', flags:'i', template:'Заполнено на {1}%, сжато после последнего ответа'},
            {id:'pctFull242', pattern:'^(\\d+)%\\s+full$', flags:'i', template:'Заполнено на {1}%'},
            {id:'useBankedReset242', pattern:'^Use banked reset \\((.+) left\\)$', flags:'i', template:'Использовать накопленный сброс (осталось: {1})'},
            {id:'msgQueuedActions242', pattern:'^Message queued\\.\\s*(\\d+)\\s+messages? in queue\\.(.*)\\s*Actions available: Send Now, Edit, Delete\\.$', flags:'i', template:'Сообщение в очереди (всего в очереди: {1}).{2} Действия: «Отправить сейчас», «Изменить», «Удалить».'},
            {id:'latestComputerSteps242', pattern:'^Showing latest (\\d+) computer steps?$', flags:'i', template:'Показаны последние шаги на компьютере: {1}'},
            {id:'agentsWorkingQuietly242', pattern:'^(\\d+)\\s+agents?\\s+working quietly in the background\\. Anything that needs your input will show up here\\.$', flags:'i', pluralGroup:1, templates:{one:'{1} агент тихо работает в фоне. Всё, где понадобится ваш ответ, появится здесь.',few:'{1} агента тихо работают в фоне. Всё, где понадобится ваш ответ, появится здесь.',many:'{1} агентов тихо работают в фоне. Всё, где понадобится ваш ответ, появится здесь.',other:'{1} агентов тихо работают в фоне. Всё, где понадобится ваш ответ, появится здесь.'}},
            {id:'addedTeamAgents242', pattern:'^Added (\\d+) team agents to sidebar$', flags:'i', template:'На боковую панель добавлено агентов команды: {1}'},
            {id:'hiddenTeamAgents242', pattern:'^Hidden (\\d+) team agents from sidebar$', flags:'i', template:'С боковой панели скрыто агентов команды: {1}'},
            {id:'searchedFor242', pattern:'^Searched for "(.+)"$', flags:'i', template:'Поиск: «{1}»'},
            {id:'searchedFiles242', pattern:'^Searched for files:\\s*(.+)$', flags:'i', template:'Поиск файлов: {1}'},
            {id:'codeSearch242', pattern:'^Code search:\\s*"(.+)"$', flags:'i', template:'Поиск по коду: «{1}»'},
            {id:'internalSearch242', pattern:'^Internal search:\\s*"(.+)"$', flags:'i', template:'Внутренний поиск: «{1}»'},
            {id:'browserTask242', pattern:'^Browser task:\\s*"(.+)"$', flags:'i', template:'Задача браузера: «{1}»'},
            {id:'openedBrowser242', pattern:'^Opened browser:\\s*(.+)$', flags:'i', template:'Открыт браузер: {1}'},
            {id:'searchedWeb242', pattern:'^Searched web:\\s*"(.+)"$', flags:'i', template:'Поиск в сети: «{1}»'},
            {id:'invokedSubagent242', pattern:'^Invoked subagent:\\s*(.+)$', flags:'i', template:'Запущен субагент: {1}'},
            {id:'usedMcpTool242', pattern:'^Used MCP tool:\\s*(.+)$', flags:'i', template:'Использован инструмент MCP: {1}'},
            {id:'workflowConfirm242', pattern:'^Workflow confirmation \\((.+)\\)$', flags:'i', template:'Подтверждение процесса ({1})'},
            {id:'workflowAppAccess242', pattern:'^Workflow app access \\((.+)\\)$', flags:'i', template:'Доступ процесса к приложению ({1})'},
            {id:'noAutomationsMatch242', pattern:'^No automations match [“"](.+)[”"]$', flags:'i', template:'Нет задач автоматизации по запросу «{1}»'},
            {id:'deleteQuestion242', pattern:'^Delete (.+)\\?$', flags:'i', template:'Удалить {1}?'},
            {id:'stopQuestion242', pattern:'^Stop (.+)\\?$', flags:'i', template:'Остановить {1}?'},
            {id:'foldUnfoldCurr242', pattern:'^Fold/Unfold \\(currently (.+)\\)$', flags:'i', template:'Сложить / разложить (сейчас: {1})'},
            {id:'fingerNum242', pattern:'^Finger (\\d+)$', flags:'i', template:'Палец {1}'},
            {id:'deviceDisplayNum242', pattern:'^Device display (\\d+)$', flags:'i', template:'Экран устройства {1}'},
            {id:'virtualDeviceDeletedDesc242', pattern:'^The virtual device and its data \\((.+)\\) will be deleted\\. This cannot be undone\\.$', flags:'i', template:'Виртуальное устройство и его данные ({1}) будут удалены. Это действие нельзя отменить.'},
            {id:'serverIpNotFound242', pattern:"^(.+?)[’']s server IP address could not be found\\.$", flags:'i', template:'Не удалось найти IP-адрес сервера {1}.'},
            {id:'refusedToConnect242', pattern:'^(.+?) refused to connect\\.$', flags:'i', template:'{1} отклонил подключение.'},
            {id:'tookTooLong242', pattern:'^(.+?) took too long to respond\\.$', flags:'i', template:'Превышено время ожидания ответа от {1}.'},
            {id:'checkTypoBrowser242', pattern:'^Check if there is a typo in (.+?), or open the page in your external browser\\.$', flags:'i', template:'Проверьте правильность адреса {1} или откройте страницу во внешнем браузере.'},
            {id:'couldNotFindPage242', pattern:'^(.+?) could not find the requested page\\.$', flags:'i', template:'На {1} не удалось найти запрошенную страницу.'},
            {id:'unableHandleRequest242', pattern:'^(.+?) is currently unable to handle this request\\.$', flags:'i', template:'{1} сейчас не может обработать этот запрос.'},
            {id:'deleteAllData242', pattern:'^Delete all (.+) data$', flags:'i', template:'Удалить все данные {1}'},
            {id:'deleteAllDataDesc242', pattern:'^Permanently delete your (.+?) conversations, projects, scheduled tasks, connected plugins and settings\\. Data in the desktop app and your Google account are not affected\\.$', flags:'i', template:'Безвозвратно удалить ваши диалоги, проекты, задачи по расписанию, подключённые плагины и настройки {1}. Данные в настольном приложении и аккаунте Google не затрагиваются.'},
            {id:'whenToggledCredits242', pattern:"^When toggled on, (.+?) will use your AI credits to fulfill model requests once you're out of model quota\\.(.*)$", flags:'i', template:'Если включено, {1} будет использовать кредиты ИИ для запросов к моделям после исчерпания квоты.{2}'},
            {id:'alwaysAllow242', pattern:'^Always allow (.+)$', flags:'i', template:'Всегда разрешать: {1}'},
            {id:'neverAllow242', pattern:'^Never allow (.+)$', flags:'i', template:'Никогда не разрешать: {1}'},
            {id:'reviewPermsFor242', pattern:'^Review permissions for (.+)$', flags:'i', template:'Проверить разрешения для {1}'},
            {id:'publishToOrigin242', pattern:'^Publish (.+) to origin$', flags:'i', template:'Опубликовать {1} в origin'},
            {id:'everyNMinutes242', pattern:'^Every (\\d+) minutes(.*)$', flags:'i', template:'Каждые {1} мин{2}'},
            {id:'everyHourAt242', pattern:'^Every hour at :(\\d+)$', flags:'i', template:'Каждый час в :{1}'},
            {id:'everyNHours242', pattern:'^Every (\\d+) hours(.*)$', flags:'i', template:'Каждые {1} ч{2}'},
            {id:'unavailableParens242', pattern:'^(.+?) \\(unavailable\\)$', flags:'i', template:'{1} (недоступно)'},
            {id:'disabledParens242', pattern:'^(.+?) \\(Disabled\\)$', flags:'i', template:'{1} (отключено)'},
            {id:'disabledByAdmin242', pattern:'^(.+?) \\(disabled by admin\\)$', flags:'i', template:'{1} (отключено администратором)'},
            {id:'experimentalParens242', pattern:'^(.+?) \\(experimental\\)$', flags:'i', template:'{1} (экспериментально)'},
            {id:'defaultParens242', pattern:'^(.+?) \\(Default\\)$', flags:'i', template:'{1} (по умолчанию)'},
            {id:'allChangesSince242', pattern:'^All changes since (.+)$', flags:'i', template:'Все изменения с {1}'},
            {id:'messageFrom242', pattern:'^Message from (.+)$', flags:'i', template:'Сообщение от: {1}', replace:{1:'agentRoleSuffix242'}},
            {id:'errorFrom242', pattern:'^Error from (.+)$', flags:'i', template:'Ошибка от: {1}', replace:{1:'agentRoleSuffix242'}},
            {id:'stepSummaryCompound242', pattern:'^((?:(?:Explored|Exploring)(?: (?:files?|artifacts?))|(?:Ran|ran|Running|running) commands?|(?:Edited|edited|Editing|editing)(?: (?:files?|artifacts?))|(?:Explored|Exploring|Edited|edited|Editing|editing),\\s*(?:ran commands?|running commands?|edited(?: (?:files?|artifacts?))?|editing(?: (?:files?|artifacts?))?))(?:,\\s*(?:ran commands?|running commands?|edited(?: (?:files?|artifacts?))?|editing(?: (?:files?|artifacts?))?))*)$', template:'{1}', replace:{1:'stepCompoundParts242'}},
            {id:'detailsFor242', pattern:'^Details for (.+)$', flags:'i', template:'Подробности: {1}'},
            {id:'moreOptionsFor242', pattern:'^More options for (.+)$', flags:'i', template:'Дополнительные параметры: {1}'},
            {id:'noCookiesFor242', pattern:'^No cookies found for (.+) in Chrome\\.$', flags:'i', template:'Файлы cookie для {1} в Chrome не найдены.'},
            {id:'signInTo242', pattern:'^Sign in to (.+)$', flags:'i', template:'Войти в {1}'},
            {id:'reconnect242', pattern:'^Reconnect (.+)$', flags:'i', template:'Переподключить {1}'},
            {id:'disconnect242', pattern:'^Disconnect (.+)$', flags:'i', template:'Отключить {1}'},
            {id:'makeDefault242', pattern:'^Make default:\\s*(.+)$', flags:'i', template:'Сделать по умолчанию: {1}'},
            {id:'sshHost242', pattern:'^SSH:\\s*(.+)$', flags:'i', template:'SSH: {1}'},
            {id:'wslDistro242', pattern:'^WSL:\\s*(.+)$', flags:'i', template:'WSL: {1}'},
            {id:'projectColon242', pattern:'^Project:\\s*(.+)$', flags:'i', template:'Проект: {1}'},
            {id:'locationColon242', pattern:'^Location:\\s*(.+)$', flags:'i', template:'Расположение: {1}'},
            {id:'environmentColon242', pattern:'^Environment:\\s*(.+)$', flags:'i', template:'Среда: {1}'},
            {id:'agentsCountCap242', pattern:'^(\\d+) Agents$', template:'Агентов: {1}'},
            {id:'everyoneInChannel242', pattern:'^Everyone in #(.+)$', flags:'i', template:'Все в #{1}'},
            {id:'postNotFound242', pattern:'^Post #(.+) was not found$', flags:'i', template:'Запись #{1} не найдена'},
            {id:'loadingEarlierPosts242', pattern:'^Loading earlier posts… \\((\\d+) older\\)$', flags:'i', template:'Загрузка более ранних записей… (старше: {1})'},
            {id:'exportingProgress242', pattern:'^Exporting (\\d+)%$', flags:'i', template:'Экспорт: {1}%'},
            {id:'exportingThing242', pattern:'^Exporting (.+)…$', flags:'i', template:'Экспорт {1}…'},
            {id:'renderingThing242', pattern:'^Rendering (.+)…$', flags:'i', template:'Отрисовка {1}…'},
            {id:'deleteSideQuestion242', pattern:'^Delete side question:\\s*(.+)$', flags:'i', template:'Удалить уточняющий вопрос: {1}'},
            {id:'editSideQuestionTitle242', pattern:'^Edit side question title:\\s*(.+)$', flags:'i', template:'Изменить заголовок вопроса: {1}'},
            {id:'scrollToBottomUnread242', pattern:'^Scroll to Bottom \\((\\d+) unread\\)$', flags:'i', template:'Прокрутить вниз (непрочитанных: {1})'},
            {id:'subagentRunningState242', pattern:'^(\\d+)\\s+(?:subagent|subagents|subagents/tasks)\\s+running$', flags:'i', pluralGroup:1, templates:{one:'{1} субагент работает', few:'{1} субагента работают', many:'{1} субагентов работают', other:'{1} субагентов работают'}},
            {id:'subagentsBlocked242', pattern:'^(\\d+)\\s+subagents?\\s+blocked$', flags:'i', pluralGroup:1, templates:{one:'{1} субагент заблокирован', few:'{1} субагента заблокированы', many:'{1} субагентов заблокированы', other:'{1} субагентов заблокированы'}},
            {id:'waitingForTimers242', pattern:'^Waiting for (\\d+) timers?$', flags:'i', template:'Ожидание таймеров: {1}'},
            {id:'timeLeftCompound242', pattern:'^((?:<\\s*1m|(?:\\d+d(?:\\s+\\d+h)?(?:\\s+\\d+m)?|\\d+h(?:\\s+\\d+m)?(?:\\s+\\d+s)?|\\d+m(?:\\s+\\d+s)?|\\d+[smhd])))\\s+left$', flags:'i', template:'Осталось: {1}', replace:{1:'compactDuration'}},
            {id:'thinkingSecs242', pattern:'^Thinking \\((\\d+)s\\)…$', flags:'i', template:'Размышляет ({1} с)…'},
            {id:'usingBrowserThinking242', pattern:'^Using browser · Thinking \\((\\d+)s\\)…$', flags:'i', template:'Браузер · Размышляет ({1} с)…'},
            {id:'usingBrowserElapsed242', pattern:'^Using browser · (.+?) \\((\\d+)s\\)$', flags:'i', template:'Браузер · {1} ({2} с)'},
            {id:'usingBrowserOnly242', pattern:'^Using browser \\((\\d+)s\\)$', flags:'i', template:'Браузер ({1} с)'},
            {id:'stillThinkingSecs242', pattern:'^Still thinking, (\\d+) seconds$', flags:'i', template:'Всё ещё размышляет, {1} с'},
            {id:'workedForSplit242', pattern:'^Worked for (\\d+(?:\\.\\d+)?)(ms|s|m|h|d|w|mo|y) · (.+)$', flags:'i', template:'Время работы: {1} {2} · {3}', replace:{2:'localTimeUnit'}},
            {id:'quotaReached242', pattern:'^Your quota for (.+) has been reached\\.$', flags:'i', template:'Ваша квота для {1} исчерпана.'},
            {id:'quotaResetsAt242', pattern:'^Your quota for (.+) resets at (.+)\\.$', flags:'i', template:'Квота для {1} обновится в {2}.'},
            {id:'quotaResetsOn242', pattern:'^Your quota for (.+) resets on (.+)\\.$', flags:'i', template:'Квота для {1} обновится {2}.'},
            {id:'bankedResetsAvail242', pattern:'^(\\d+) banked resets? available$', flags:'i', pluralGroup:1, templates:{one:'Доступен {1} накопленный сброс', few:'Доступно {1} накопленных сброса', many:'Доступно {1} накопленных сбросов', other:'Доступно {1} накопленных сбросов'}},
            {id:'waitingOnYou242', pattern:'^(.+?) waiting on you$', flags:'i', template:'{1} ждёт вашего ответа'},
            {id:'hidePlanAria242', pattern:'^(.+?)\\. Hide plan$', flags:'i', template:'{1}. Скрыть план'},
            {id:'showPlanAria242', pattern:'^(.+?)\\. Show plan$', flags:'i', template:'{1}. Показать план'},
            {id:'agentsBusy242', pattern:'^(\\d+) agents are busy$', flags:'i', pluralGroup:1, templates:{one:'Занят {1} агент', few:'Занято {1} агента', many:'Занято {1} агентов', other:'Занято {1} агентов'}},
            {id:'newAgentsAvail242', pattern:'^(\\d+) new (?:team )?agents? available$', flags:'i', pluralGroup:1, templates:{one:'Доступен {1} новый агент', few:'Доступно {1} новых агента', many:'Доступно {1} новых агентов', other:'Доступно {1} новых агентов'}},
            {id:'customizationsFailed242', pattern:'^(\\d+) customizations? failed to load$', flags:'i', template:'Не удалось загрузить компонентов: {1}'},
            {id:'fileWithChanges242', pattern:'^(\\d+) Files? With Changes$', flags:'i', pluralGroup:1, templates:{one:'{1} файл с изменениями', few:'{1} файла с изменениями', many:'{1} файлов с изменениями', other:'{1} файлов с изменениями'}},
            {id:'clickToRetry242', pattern:'^(.+?)\\. Click to retry\\.$', flags:'i', template:'{1}. Нажмите, чтобы повторить.'},
            {id:'changesAfterRelaunch242', pattern:'^Changes take effect after relaunching (.+)\\.$', flags:'i', template:'Изменения вступят в силу после перезапуска {1}.'},
            {id:'openLiveTranscript242', pattern:'^Open (Live|Voice) transcript, (.+)$', flags:'i', template:'Открыть расшифровку ({1}): {2}'},
            {id:'pushedTo242', pattern:'^Pushed to (.+)\\.$', flags:'i', template:'Отправлено в {1}.'},
            {id:'publishedRefToOrigin242', pattern:'^Published (.+) to origin\\.$', flags:'i', template:'{1} опубликована в origin.'},
            {id:'credsExpireIn242', pattern:'^Credentials expire in (.+)\\. Refresh credentials to keep this automation running$', flags:'i', template:'Срок действия учётных данных истекает через {1}. Обновите их, чтобы автоматизация продолжила работать'},
            {id:'exceededRulesBudget242', pattern:'^(\\d+) rules? exceeded the rules budget and (?:was|were) demoted from full inline content to a file-path pointer\\.$', flags:'i', template:'Правил с превышением лимита: {1} — понижены до ссылки на файл.'},
            {id:'exceededCustomBudget242', pattern:'^(\\d+) items? in (.+?) exceeded the customization budget and (?:was|were) excluded from context\\.$', flags:'i', template:'Элементов с превышением лимита в {2}: {1} — исключены из контекста.'},
            {id:'allMcpExcluded242', pattern:'^All tools in this MCP server \\((.+) tokens\\) exceeded the customization budget and were excluded from context\\.$', flags:'i', template:'Все инструменты этого MCP-сервера ({1} токенов) превысили лимит настройки и исключены из контекста.'},
            {id:'noSettingsMatch242', pattern:'^No settings match\\s*[“"](.+)[”"]\\.?$', flags:'i', template:'Нет настроек по запросу «{1}»'},
            {id:'noSettingsMatchPlain242', pattern:'^No settings match\\s+([^“"].+)$', flags:'i', template:'Нет настроек по запросу «{1}»'},
            {id:'noSitesMatch242', pattern:'^No sites match\\s*[“"](.+)[”"]\\.?$', flags:'i', template:'Нет сайтов по запросу «{1}».'},
            {id:'noMessagesMatching242', pattern:'^No messages matching\\s*[“"](.+)[”"]\\.?$', flags:'i', template:'Нет сообщений по запросу «{1}»'},
            {id:'noMatchingGeneric242', pattern:'^No (settings|sites|plugins|customizations|automations|connectors|tools|skills|rules|workflows|files|items|commands|flags|hosts|models|conversations|projects|workspaces|results) match(?:ing)?\\s*[“"](.+)[”"]\\.?$', flags:'i', template:'{1} по запросу «{2}»', replace:{1:'noMatchNoun242'}},
            {id:'searchingLoadedMsgs242', pattern:'^Searching\\s+(\\d+)\\s+loaded\\s+messages?\\s*[—-]\\s*older history available$', flags:'i', template:'Поиск среди загруженных сообщений ({1}) — доступна более ранняя история'},
            {id:'foundSubagents242', pattern:'^Found\\s+(\\d+)\\s+subagents?$', flags:'i', pluralGroup:1, templates:{one:'Найдено {1} субагент', few:'Найдено {1} субагента', many:'Найдено {1} субагентов', other:'Найдено {1} субагентов'}},
            {id:'turnOfTurn242', pattern:'^(\\d+)\\s+of\\s+(\\d+)$', flags:'i', template:'{1} из {2}'},
            {id:'turnNumber242', pattern:'^Turn\\s+(\\d+)$', flags:'i', template:'Шаг {1}'},
            {id:'dotTurnsCount242', pattern:'^(.+?)\\s*[·•]\\s*(\\d+)\\s+turns?$', flags:'i', pluralGroup:2, templates:{one:'{1} · {2} шаг', few:'{1} · {2} шага', many:'{1} · {2} шагов', other:'{1} · {2} шагов'}},
            {id:'turnsCount242', pattern:'^(\\d+)\\s+turns?$', flags:'i', pluralGroup:1, templates:{one:'{1} шаг', few:'{1} шага', many:'{1} шагов', other:'{1} шагов'}},
            ...(restBase.patterns || []),
        ],
        inlineMessages: [
            {
                id:'geminiApiKeyHelperWrapped240',
                selector:'div:has(>a,>button,>[role="button"],>[role="link"]),p:has(>a,>button,>[role="button"],>[role="link"]),span:has(>a,>button,>[role="button"],>[role="link"])',
                source:'{1} to use Gemini models at API pricing for chats on this computer.',
                template:'{1}, чтобы использовать модели Gemini в диалогах на этом компьютере по тарифам API.',
                slots:[{selector:'a,button,[role="button"],[role="link"]',text:'Add your Google AI Studio key'}],
            },
            {
                id:'geminiApiKeyHelper240',
                selector:'div:has(>a,>button,>[role="button"],>[role="link"]),p:has(>a,>button,>[role="button"],>[role="link"]),span:has(>a,>button,>[role="button"],>[role="link"])',
                source:'Add {1} to use Gemini models at API pricing for chats on this computer.',
                template:'Добавьте {1}, чтобы использовать модели Gemini в диалогах на этом компьютере по тарифам API.',
                slots:[{selector:'a,button,[role="button"],[role="link"]',text:'your Google AI Studio key'}],
            },
            {
                id:'deleteProjectInlineWithCounts240',
                selector:'span:has(>strong),span:has(>b),p:has(>strong),p:has(>b)',
                source:'Permanently delete {1} including {2}.',
                template:'Удалить {1} навсегда, включая {2}.',
                slots:[{selector:'strong, b', translate:true}, {selector:'strong, b', translate:true}],
            },
            {
                id:'deleteProjectInlineNoCounts240',
                selector:'span:has(>strong),span:has(>b),p:has(>strong),p:has(>b)',
                source:'Permanently delete {1}.',
                template:'Удалить {1} навсегда.',
                slots:[{selector:'strong, b', translate:true}],
            },
            {
                id:'managedByAutomationProject240',
                selector:'span:has(>strong),span:has(>b),p:has(>strong),p:has(>b)',
                source:'This project is managed by the {1} automation and can only be deleted by deleting that automation.',
                template:'Этот проект управляется задачей автоматизации {1}, и удалить его можно только вместе с этой задачей.',
                slots:[{selector:'strong, b'}],
            },
            {
                id:'managedByAutomationWorkspace240',
                selector:'span:has(>strong),span:has(>b),p:has(>strong),p:has(>b)',
                source:'This workspace is managed by the {1} automation and can only be deleted by deleting that automation.',
                template:'Эта рабочая область управляется задачей автоматизации {1}, и удалить её можно только вместе с этой задачей.',
                slots:[{selector:'strong, b'}],
            },
            {
                id:'aiCreditsTooltipInline240',
                selector:'div:has(>a,>button,>[role="button"],>[role="link"]),p:has(>a,>button,>[role="button"],>[role="link"]),span:has(>a,>button,>[role="button"],>[role="link"])',
                source:"AI Credits are used when you've exceeded your model quota. Keep track of your current AI Credits in the {1}.",
                template:'Кредиты ИИ расходуются после исчерпания квоты модели. Следить за текущими кредитами ИИ можно во вкладке {1}.',
                slots:[{selector:'button,a,[role="button"],[role="link"]',text:'Models Tab'}],
            },
            ...(restBase.inlineMessages || []),
        ],
    };

    let engine = fs.readFileSync(path.join(__dirname,'upstream/engine.jsfrag'), 'utf8').replace(/\r\n/g, '\n');
    engine = replaceAnchor(engine, "    '.file-viewer-root',\n    '[data-testid=\"user-input-step\"]',\n", "    '.file-viewer-root',\n");
    engine = replaceAnchor(engine, `const agText = new Map(Object.entries(AG_LOCALE.text || {}));`, `const agText = new Map(Object.entries(AG_LOCALE.text || {}));
const agTextLower = new Map();
for (const [k, v] of agText) {
    if (k.length >= 5 && /\\s/.test(k)) {
        const lk = k.trim().replace(/\\s+/g, ' ').toLowerCase();
        agTextLower.set(lk, v);
    }
}`);
    engine = replaceAnchor(engine, `function agMatchPattern(trimmed) {
    for (const rule of agPatterns) {
        const match = trimmed.match(rule.regex);
        if (match) {
            return { rule, match };
        }
    }
    return null;
}`, `const agPatternCache = new Map();
function agMatchPattern(trimmed) {
    if (agPatternCache.has(trimmed)) return agPatternCache.get(trimmed);
    let res = null;
    for (const rule of agPatterns) {
        const match = trimmed.match(rule.regex);
        if (match) {
            res = { rule, match };
            break;
        }
    }
    if (agPatternCache.size >= 4096) agPatternCache.clear();
    agPatternCache.set(trimmed, res);
    return res;
}`);
    engine = replaceAnchor(engine, `function agLookup(trimmed) {\n    return agText.get(trimmed) || agText.get(trimmed.replace(/\\s+/g, ' '));\n}`, `function agLookup(trimmed) {
    const norm = trimmed.replace(/\\s+/g, ' ');
    return agText.get(trimmed) || agText.get(norm) || (norm.length >= 5 && /\\s/.test(norm) ? agTextLower.get(norm.toLowerCase()) : undefined);
}`);
    engine = replaceAnchor(engine, "const agAttributeNames = ['aria-label', 'title', 'placeholder', 'data-tooltip', 'alt'];", "const agAttributeNames = ['aria-label', 'title', 'placeholder', 'data-tooltip', 'alt', 'aria-valuetext', 'aria-roledescription'];");
    engine = replaceAnchor(engine, 'const agContentSelector = [', `const agContentSelector = [
    '[data-testid="user-message-content"]',
    '[data-testid="planner-response-text"]',
    '[data-testid="progress-update-response-text"]',
    '[data-testid="agent-message-bubble"]',
    '.code-block', '.code-line', '.line-content', '[data-line-number]',
    '[data-testid="vcs-commit-message"]', '[data-testid="markdown-frontmatter"]',
    '[data-testid="pdf-text-layer"]', '[data-testid="comment-card-text"]',
    '[data-print-root]', '.notebook-markdown-cell', '.msg-body',`);
    engine = replaceAnchor(engine, "    '.xterm',\n", `    '.xterm',
    '.google-symbols',
    '.material-symbols-outlined',
    '.material-symbols-rounded',
    '.material-symbols-sharp',
    '.material-icons',
    '.codicon',
`);
    engine = replaceAnchor(
        engine,
        "const agMetadataSelector = '[data-testid=\"customizations-marketplace\"], [data-testid=\"plugin-detail\"], [data-testid=\"menu-option-description\"], [data-testid=\"hover-card-description\"]';",
        "const agMetadataSelector = '[data-testid=\"customizations-marketplace\"], [data-testid=\"plugin-detail\"], [data-testid=\"menu-option-description\"], [data-testid=\"hover-card-description\"], [data-testid*=\"customization\"], [role=\"dialog\"]';"
    );
    engine = replaceAnchor(engine, `function agMatchSplitUiText(element) {
    const automationEmpty = element.matches('[data-testid="sidecar-list-empty"] p, p[data-testid="sidecar-list-empty"]');
    const accountPlan = element.matches('div.font-medium');
    if (!automationEmpty && !accountPlan) return null;
    const children = [...element.childNodes].filter(node => node.nodeType !== Node.COMMENT_NODE);
    if (children.length < 2 || children.some(node => node.nodeType !== Node.TEXT_NODE)) return null;
    const texts = children.map(node => ({ node, source: agSourceText(node) }));
    const source = agNormalizeInline(texts.map(entry => entry.source).join(''));
    if (automationEmpty ? !/^No automations(?: yet$| match )/i.test(source) : !/^Your plan[: ]/i.test(source)) return null;
    const output = translateString(source, element);
    if (output === source) return null;
    return { groups: [texts], slots: [], segments: [output] };
}`, `function agMatchSplitUiText(element) {
    const automationEmpty = element.matches('[data-testid="sidecar-list-empty"] p, p[data-testid="sidecar-list-empty"]');
    const accountPlan = element.matches('div.font-medium');
    const contextUsage = element.matches('[data-testid="context-usage-panel"] span');
    const genericSplit = !automationEmpty && !accountPlan && !contextUsage && element.matches('span, button, [role="option"], p, div');
    if (!automationEmpty && !accountPlan && !contextUsage && !genericSplit) return null;
    const children = [...element.childNodes].filter(node => node.nodeType !== Node.COMMENT_NODE);
    if (children.length < 2 || children.some(node => node.nodeType !== Node.TEXT_NODE)) return null;
    const texts = children.map(node => ({ node, source: agSourceText(node) }));
    const source = agNormalizeInline(texts.map(entry => entry.source).join(''));
    if (!source || source.length > 180) return null;
    if (automationEmpty) {
        if (!/^No automations(?: yet$| match )/i.test(source)) return null;
    } else if (accountPlan) {
        if (!/^Your plan[: ]/i.test(source)) return null;
    } else if (genericSplit) {
        if (!agLookup(source) && !agMatchPattern(source)) return null;
    }
    const output = translateString(source, element);
    if (output === source) return null;
    return { groups: [texts], slots: [], segments: [output] };
}`);
    engine = replaceAnchor(engine, 'agNormalizeInline(node.textContent) !== agNormalizeInline(translateString(spec.text))', 'agNormalizeInline(node.textContent) !== agNormalizeInline(translateString(spec.text, node))');
    engine = replaceAnchor(engine, `        if (slot.spec.text) {
            const translated = translateString(slot.spec.text);
            slot.texts.forEach((entry, index) => {
                agWriteText(entry.node, entry.source, index === 0 ? translated : '');
                texts.push(entry.node);
            });
        } else {
            agInlineLiteralSlots.add(slot.node);
        }`, `        if (slot.spec.text) {
            const translated = translateString(slot.spec.text, slot.node);
            slot.texts.forEach((entry, index) => {
                agWriteText(entry.node, entry.source, index === 0 ? translated : '');
                texts.push(entry.node);
            });
        } else if (slot.spec.translate && slot.texts.length) {
            const rawSlot = agNormalizeInline(slot.texts.map(entry => entry.source).join(''));
            const translated = translateString(rawSlot, slot.node);
            if (translated !== rawSlot) {
                slot.texts.forEach((entry, index) => {
                    agWriteText(entry.node, entry.source, index === 0 ? translated : '');
                    texts.push(entry.node);
                });
            } else {
                agInlineLiteralSlots.add(slot.node);
            }
        } else {
            agInlineLiteralSlots.add(slot.node);
        }`);
    engine = replaceAnchor(engine, `function isSentenceWithIndependentLink(before, after) {
    if (before.nodeType !== Node.TEXT_NODE || after.nodeType !== Node.ELEMENT_NODE || after.tagName !== 'A') {
        return false;
    }
    const sentence = (before.nodeValue || '').trim().replace(/\\s+/g, ' ');
    const label = (after.textContent || '').trim().replace(/\\s+/g, ' ');
    return agCompleteSentences.has(sentence) && Boolean(agLookup(label) || agTranslatedLabels.has(label));
}`, `function isSentenceWithIndependentLink(before, after) {
    if (before.nodeType !== Node.TEXT_NODE || after.nodeType !== Node.ELEMENT_NODE || !after.matches('a,button,[role="link"]')) {
        return false;
    }
    const sentence = (before.nodeValue || '').trim().replace(/\\s+/g, ' ');
    const label = (after.textContent || '').trim().replace(/\\s+/g, ' ');
    return (agCompleteSentences.has(sentence) || (/[.!?。！？]$/.test(sentence) && Boolean(agMatchPattern(sentence)))) &&
        Boolean(agLookup(label) || agTranslatedLabels.has(label));
}`);
    engine = replaceAnchor(engine, "if (sibling.matches('[aria-hidden=\"true\"], svg')) {", "if (sibling.matches('[aria-hidden=\"true\"], svg, .google-symbols, .material-symbols-outlined, .material-symbols-rounded, .material-symbols-sharp, .material-icons, .codicon')) {");
    engine = replaceAnchor(engine, `        if (hasInlineSiblingText(current, 'previousSibling') || hasInlineSiblingText(current, 'nextSibling')) {
            return true;
        }
        if ((display !== 'inline' && display !== 'contents') || parent.matches(agControlSelector)) {
            return false;
        }`, `        if ((display !== 'inline' && display !== 'contents') || parent.matches(agControlSelector) || parent.matches('a')) {
            return false;
        }
        if (hasInlineSiblingText(current, 'previousSibling') || hasInlineSiblingText(current, 'nextSibling')) {
            return true;
        }`);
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

function agContextualContextNumber(value, element) {
    if (typeof value !== 'string') return null;
    const dd = element?.closest?.('[data-testid="context-usage-panel"] dd');
    if (!dd) return null;
    const m = /^(\\d+(?:[.,]\\d+)?)([KMB])$/i.exec(value.trim());
    if (!m) return null;
    const num = m[1].replace('.', ',');
    const unit = agValueMaps.contextUnit240?.[m[2].toLowerCase()] ?? m[2];
    return num + ' ' + unit;
}

function agModelBadgeLabel(value, element) {
    if (typeof value !== 'string') return null;
    const badge = /^new(?:\\s*(ⓘ))?$/i.exec(value.trim());
    if (!badge || !element?.closest('.rounded-full') ||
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
const agStandaloneThinkingPattern = /\\(Thinking\\)/i;

function agContextualModelLabel(value, element) {
    const badge = agModelBadgeLabel(value, element);
    if (badge) return badge;
    if (typeof value !== 'string') return null;
    const original = value.trim();
    const customModelName = Boolean(element?.closest('[data-testid="model-selector-custom-item"]'));
    const knownContext = customModelName ? null : element?.closest(agEffortContexts);
    const control = customModelName ? null : element?.closest(agEffortControlSelector);
    const controlText = String(control?.innerText || control?.textContent || '').replace(/\\s+/g, ' ').trim();
    const modelSelector = element?.closest('[data-testid^="model-selector-"]:not([data-testid="model-selector-panel"]):not([data-testid="model-selector-custom-item"])');
    const selectorText = String(modelSelector?.innerText || modelSelector?.textContent || '').replace(/\\s+/g, ' ').trim();
    const isModelContext = Boolean(knownContext) || Boolean(control && agModelControlNames.test(controlText) &&
        (agEffortLabelPattern.test(original) || agStandaloneThinkingPattern.test(original) || agEffortLabelPattern.test(controlText)));
    const modelSelectorContext = Boolean(modelSelector && agModelControlNames.test(selectorText) &&
        (agEffortLabelPattern.test(original) || agStandaloneThinkingPattern.test(original) || agEffortLabelPattern.test(selectorText)));
    if (!isModelContext && !modelSelectorContext) return null;
    const hasModelPrefix = /^(?:Select model, current:|Model:)\\s*/i.test(original);
    if (agLookup(original) && !agEffortLabelPattern.test(original) && !agStandaloneThinkingPattern.test(original) && !hasModelPrefix &&
        !/^Orchestrator$/i.test(original)) return null;
    let localized = original.replace(
        /(^|[\\s(])(extra(?:[ -]+high)?|xhigh|maximum|max|minimal|medium|high|low)(?:[ \\t]+thinking)?(?=\\)?(?:[ \\t]*(?:·|,|$)))/gi,
        (whole, prefix, level) => prefix + (agEffortLabels[level.toLowerCase().replace(/[ -]+/g, ' ')] ?? level),
    ).replace(/\\(Thinking\\)/gi, '(с рассуждениями)')
     .replace(/^(Select model, current:\\s*|Model:\\s*)?Orchestrator(?=\\s*(?:·|$|\\())/i, '$1Оркестратор');
    localized = localized.replace(/^Select model, current: /i, 'Выбрать модель, текущая: ')
        .replace(/^Model: /i, 'Модель: ');
    return localized === original ? null : localized;
}

const agStepPillContextSelector = [
    '[data-testid="tool-group-collapsible"]',
    '[data-testid="ephemeral-tool-status"]',
    '[data-testid="live-status-row"]',
    '[data-testid="system-message-row"]',
    '[data-testid="browser-subagent-incoming-message-row"]',
    '[data-testid="computer-subagent-incoming-message-row"]',
    '[data-testid="subagent-group-collapsible"]',
    '[data-testid="worked-for-collapsible"]',
    '[data-testid="progress-updates-collapsible"]',
].join(',');
const agStepActionContextSelector = agStepPillContextSelector + ', [data-testid$="-step"] button, [data-step-index] button, [data-step-index] .truncate';

function agContextualStepPill(value, element) {
    if (typeof value !== 'string') return null;
    const trimmed = value.trim();
    if (!trimmed || trimmed.length > 260) return null;
    if (element?.closest?.('[data-testid="image-gen-delight-msg-tag"]') && /^image-generator$/i.test(trimmed)) {
        return 'генератор изображений';
    }
    if (!element?.closest?.(agStepActionContextSelector)) return null;
    const exactMap = {
        finished: 'завершено',
        Reading: 'Чтение',
        Read: 'Прочитано',
        Listing: 'Список',
        Listed: 'Получен список',
        Editing: 'Изменение',
        Edited: 'Изменено',
        Running: 'Выполнение',
        Ran: 'Выполнено',
        Searching: 'Поиск',
        Searched: 'Выполнен поиск',
        Exploring: 'Исследование',
        Explored: 'Исследовано',
        Finding: 'Поиск',
        Found: 'Найдено',
        Checking: 'Проверка',
        Checked: 'Проверено',
        Creating: 'Создание',
        Created: 'Создано',
        Deleting: 'Удаление',
        Deleted: 'Удалено',
        Updating: 'Обновление',
        Updated: 'Обновлено',
        Opening: 'Открытие',
        Opened: 'Открыто',
        Viewing: 'Просмотр',
        Viewed: 'Просмотрено',
        Calling: 'Вызов',
        Called: 'Вызвано',
        Invoking: 'Запуск',
        Invoked: 'Запущено',
    };
    if (Object.prototype.hasOwnProperty.call(exactMap, trimmed)) return exactMap[trimmed];
    if (agLookup(trimmed)) return null;
    let m;
    if ((m = /^Found\\s+(\\d+)\\s+subagents?$/i.exec(trimmed))) {
        const cat = agPluralSelector(Number(m[1]));
        const noun = cat === 'one' ? 'субагент' : (cat === 'few' ? 'субагента' : 'субагентов');
        return 'Найдено ' + m[1] + ' ' + noun;
    }
    if ((m = /^Found\\s+(\\d+\\s+.+)$/.exec(trimmed))) return 'Найдено ' + m[1];
    if ((m = /^Found\\s+(.+)$/.exec(trimmed))) return 'Найдено: ' + m[1];
    if ((m = /^Finding\\s+(.+)$/.exec(trimmed))) return 'Поиск: ' + m[1];
    if ((m = /^Reading\\s+(.+)$/.exec(trimmed))) return 'Чтение: ' + m[1];
    if ((m = /^Editing\\s+(.+)$/.exec(trimmed))) return 'Изменение: ' + m[1];
    if ((m = /^Listing\\s+(.+)$/.exec(trimmed))) return 'Список: ' + m[1];
    if ((m = /^Searching\\s+(.+)$/.exec(trimmed))) return 'Поиск: ' + m[1];
    if ((m = /^Running\\s+(.+)$/.exec(trimmed))) return 'Выполнение: ' + m[1];
    if ((m = /^(Messaging|Messaged|Rejected|Canceled|Interrupted)\\s+(.+)$/.exec(trimmed))) {
        const verbMap = {
            Messaging: 'Отправка сообщения: ',
            Messaged: 'Отправлено: ',
            Rejected: 'Отклонено: ',
            Canceled: 'Отменено: ',
            Interrupted: 'Прервано: ',
        };
        return (verbMap[m[1]] || '') + m[2];
    }
    if ((m = /^(.+?)\\s+finished$/i.exec(trimmed))) return m[1] + ' — завершено';
    return null;
}

const agScheduleWeekdayShort = {
    monday: 'Пн', 'понедельник': 'Пн',
    tuesday: 'Вт', 'вторник': 'Вт',
    wednesday: 'Ср', 'среда': 'Ср',
    thursday: 'Чт', 'четверг': 'Чт',
    friday: 'Пт', 'пятница': 'Пт',
    saturday: 'Сб', 'суббота': 'Сб',
    sunday: 'Вс', 'воскресенье': 'Вс',
};

function agContextualAutomationSchedule(value, element) {
    if (typeof value !== 'string') return null;
    const trimmed = value.trim();
    if (!trimmed) return null;
    if (!element?.closest?.('[data-testid="automation-schedule-editor"], [data-testid^="schedule-time"], [data-testid^="schedule-day-of-month"], [data-testid="schedule-custom"]')) {
        return null;
    }
    if (trimmed === 'on') return 'по';
    if (trimmed === 'on the') return 'числа';
    if (trimmed === 'at') return 'в';
    let m;
    if ((m = /^Keep:\\s*(.+)$/.exec(trimmed))) return 'Оставить: ' + m[1];
    if ((m = /^(\\d+)(?:st|nd|rd|th)$/i.exec(trimmed))) return m[1] + '-го';
    if ((m = /^(\\d{1,2}):(\\d{2})\\s*(AM|PM)$/i.exec(trimmed))) {
        let hh = Number(m[1]) % 12;
        if (m[3].toUpperCase() === 'PM') hh += 12;
        return String(hh).padStart(2, '0') + ':' + m[2];
    }
    if (/^[MTWFS]$/i.test(trimmed)) {
        const btn = element?.closest?.('button');
        const aria = String(btn?.getAttribute?.('aria-label') || '').trim().toLowerCase();
        if (agScheduleWeekdayShort[aria]) return agScheduleWeekdayShort[aria];
    }
    return null;
}

function agFormatAttachmentCount(nStr, kind) {
    const n = Number(nStr);
    const cat = Number.isFinite(n) ? agPluralSelector(n) : 'other';
    if (kind === 'image') return nStr + (cat === 'one' ? ' вложенное изображение' : (cat === 'few' ? ' вложенных изображения' : ' вложенных изображений'));
    if (kind === 'video') return nStr + (cat === 'one' ? ' видеовложение' : (cat === 'few' ? ' видеовложения' : ' видеовложений'));
    return nStr + (cat === 'one' ? ' аудиовложение' : (cat === 'few' ? ' аудиовложения' : ' аудиовложений'));
}

function agContextualNavigatorCard(value, element) {
    if (typeof value !== 'string') return null;
    const trimmed = value.trim();
    if (!trimmed || !element?.closest?.('[data-testid="conversation-navigator-card"], [data-testid="conversation-navigator-group-card"]')) {
        return null;
    }
    let changed = false;
    const replaced = trimmed.replace(/\\((\\d+)\\s+(image|video|audio)\\s+attachments?\\)/gi, (_, n, kind) => {
        changed = true;
        return '(' + agFormatAttachmentCount(n, kind.toLowerCase()) + ')';
    });
    if (changed) return replaced;
    const exact = /^(\\d+)\\s+(image|video|audio)\\s+attachments?$/i.exec(trimmed);
    if (exact) return agFormatAttachmentCount(exact[1], exact[2].toLowerCase());
    return null;
}

function translateString(value, element) {
    const capacity = agContextualFreeCapacityLabel(value, element);
    if (capacity) return agSpliceLiteral(value, value.trim(), capacity);
    const contextNum = agContextualContextNumber(value, element);
    if (contextNum) return agSpliceLiteral(value, value.trim(), contextNum);
    const sched = agContextualAutomationSchedule(value, element);
    if (sched) return agSpliceLiteral(value, value.trim(), sched);
    const navCard = agContextualNavigatorCard(value, element);
    if (navCard) return agSpliceLiteral(value, value.trim(), navCard);
    const stepPill = agContextualStepPill(value, element);
    if (stepPill) return agSpliceLiteral(value, value.trim(), stepPill);
    const localized = agContextualModelLabel(value, element);
    if (localized) return agSpliceLiteral(value, value.trim(), localized);`);
    engine = replaceAnchor(engine, '    if (!trimmed || !hasTranslation(trimmed)) {', `    if (agContextualFreeCapacityLabel(trimmed, parent) || agContextualContextNumber(trimmed, parent) || agContextualAutomationSchedule(trimmed, parent) || agContextualNavigatorCard(trimmed, parent) || agContextualModelLabel(trimmed, parent)) return true;
    if (!trimmed || !(agContextualStepPill(trimmed, parent) || hasTranslation(agNormalizeInline(trimmed)) || agLookupMetadata(agNormalizeInline(trimmed), parent))) {`);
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
    if (parent.matches('[data-testid="image-gen-delight-msg-tag"]') && /^image-generator$/i.test(trimmed)) return true;
    if (/^(?:Message|Error) from .*\\($/i.test(trimmed) && node.nextSibling?.nodeType === 1 && node.nextSibling.matches('[data-testid="image-gen-delight-msg-tag"]')) return true;
    if (/^(?:Reading|Read|Editing|Edited|Listing|Listed|Searching|Searched|Running|Ran|Exploring|Explored|Finding|Found|Checking|Checked|Creating|Created|Deleting|Deleted|Updating|Updated|Opening|Opened|Viewing|Viewed|Calling|Called|Invoking|Invoked)\\s*$/i.test(trimmed) && node.nextSibling?.nodeType === 1 && parent.closest(agStepActionContextSelector)) return true;
    return !isSentenceFragment(node);`);
    engine = replaceAnchor(engine, `                if (mutation.removedNodes.length) {\n                    agTranslateInlineAncestors(mutation.target);\n                }`, `                if (mutation.removedNodes.length) {\n                    agTranslateInlineAncestors(mutation.target);\n                    translateNode(mutation.target);\n                }`);
    // Replace LOCALE_DATA_PLACEHOLDER LAST so dictionary text can never collide with code anchors
    engine = replaceAnchor(engine, 'LOCALE_DATA_PLACEHOLDER', JSON.stringify(locale));

    const core = `(() => {\n'use strict';

if ('noAsar' in process) process.noAsar = true;\nif (globalThis.__antigravityLocalRu) return;\nglobalThis.__antigravityLocalRu = true;\n${engine}\n})();`;
    const changes = new Map();
    const put = (name, source) => {
        new vm.Script(source, {filename: name});
        changes.set(name, source);
    };
    const preload = get('dist/preload.js');
    if (/antigravity-i18n:begin|ANTIGRAVITY LOCALIZATION|__AGY_MODEL_PATCH_START__|ext-setting-injection/i.test(preload)) throw new Error('Preload includes another modification. Start from the matching original ASAR.');
    let patchedPreload = replaceAnchor(
        preload,
        `message: "Couldn't connect to the SSH host. See the app log.",`,
        `message: ${JSON.stringify(translate("Couldn't connect to the SSH host. See the app log."))},`,
    );
    put('dist/preload.js', `${patchedPreload}\n${marker}\nif (process.isMainFrame !== false) {\n${core}\n}\n`);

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
    for (const key of ['Workspace','New Window','Open workspaces','Application Menu','Check for Updates','Open with','View','Delete','Paste and Match Style']) {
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
            source = replaceAnchors(source, [
                [anchor, `${anchor}\nif (!electron_1.app.commandLine.hasSwitch('lang')) electron_1.app.commandLine.appendSwitch('lang', 'ru');`],
                ['label: `Open ${electron_1.app.getName()}`', 'label: `Открыть ${electron_1.app.getName()}`'],
                ['message: `The WSL distro "${WSL_DISTRO}" is no longer installed.`', 'message: `Дистрибутив WSL «${WSL_DISTRO}» больше не установлен.`'],
                ['const msg = `language_server binary not found at:\\n${languageServer_1.LS_BINARY}\\n\\nPlease build set a valid location.`;', 'const msg = `Исполняемый файл language_server не найден по пути:\\n${languageServer_1.LS_BINARY}\\n\\nУкажите корректное расположение.`;'],
                ['const msg = `Failed to install the server into WSL distro "${WSL_DISTRO}":\\n${err.message}`;', 'const msg = `Не удалось установить сервер в дистрибутив WSL «${WSL_DISTRO}»:\\n${err.message}`;'],
            ]);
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
        if (moduleName === 'updater') {
            source = replaceAnchors(source, [
                ['MenuUpdateStep["CheckForUpdates"] = "Check for Updates";', 'MenuUpdateStep["CheckForUpdates"] = "Проверить обновления";'],
                ['MenuUpdateStep["CheckingForUpdates"] = "Checking for Updates...";', 'MenuUpdateStep["CheckingForUpdates"] = "Проверка обновлений…";'],
                ['MenuUpdateStep["DownloadingUpdate"] = "Downloading Update...";', 'MenuUpdateStep["DownloadingUpdate"] = "Загрузка обновления…";'],
                ['MenuUpdateStep["RestartToUpdate"] = "Restart to Update";', 'MenuUpdateStep["RestartToUpdate"] = "Перезапустить для обновления";'],
            ]);
        }
        if (moduleName === 'customWindowControls') {
            source = replaceAnchor(source,
                `const WINDOW_CONTROL_LABELS = {\n    minimize: 'Minimize',\n    maximize: 'Maximize',\n    close: 'Close',\n};`,
                `const WINDOW_CONTROL_LABELS = {\n    minimize: ${JSON.stringify(translate('Minimize'))},\n    maximize: ${JSON.stringify(translate('Maximize'))},\n    close: ${JSON.stringify(translate('Close'))},\n};`,
            );
        }
        if (moduleName === 'desktopTrayController') {
            source = replaceAnchors(source, [
                [`const STATUS_TEXT = {\n    needs_confirmation: 'Needs confirmation',\n    needs_permission: 'Needs permission',\n    in_control: "You're in control",\n    working: 'Working',\n};`,
                 `const STATUS_TEXT = {\n    needs_confirmation: ${JSON.stringify(translate('Needs confirmation'))},\n    needs_permission: ${JSON.stringify(translate('Needs permission'))},\n    in_control: ${JSON.stringify(translate("You're in control"))},\n    working: ${JSON.stringify(translate('Working'))},\n};`],
                ["label: sanitizeTrayLabel(a.actor.label) || 'Agent',", `label: sanitizeTrayLabel(a.actor.label) || ${JSON.stringify(translate('Agent'))},`],
            ]);
        }
        if (moduleName === 'cablev2') {
            source = replaceAnchors(source, [
                ['<html lang="en">', '<html lang="ru">'],
                ["modal?.updateStatus('Connecting to your device…');", `modal?.updateStatus(${JSON.stringify(translate('Connecting to your device…'))});`],
                ["modal?.updateStatus('Verify on your device to continue…');", `modal?.updateStatus(${JSON.stringify(translate('Verify on your device to continue…'))});`],
            ]);
        }
        if (moduleName === 'deviceChooser') {
            source = replaceAnchors(source, [
                [`const KIND_NOUNS = {\n    hid: 'HID device',\n    usb: 'USB device',\n    serial: 'serial port',\n};`,
                 `const KIND_NOUNS = {\n    hid: ${JSON.stringify(translate('HID device'))},\n    usb: ${JSON.stringify(translate('USB device'))},\n    serial: ${JSON.stringify(translate('serial port'))},\n};`],
                ["'Unknown device'", JSON.stringify(translate('Unknown device')), 2],
                ['message: `${origin} wants to connect to a ${KIND_NOUNS[kind]}`', 'message: `${origin} запрашивает подключение: ${KIND_NOUNS[kind]}`'],
            ]);
        }
        if (moduleName === 'webauthn') {
            source = replaceAnchors(source, [
                ['return `Account ${index + 1}`;', 'return `Аккаунт ${index + 1}`;'],
                ["const rpLabel = details.relyingPartyId || 'this site';", `const rpLabel = details.relyingPartyId || ${JSON.stringify(translate('this site'))};`],
                ['message: `Sign in to ${rpLabel}`,', 'message: `Войти на ${rpLabel}`,'],
            ]);
        }
        if (moduleName === 'webviewPopupSecurity') {
            source = replaceAnchors(source, [
                [`const POPUP_TITLE_SECURITY_LABELS = {\n    secure: '',\n    insecure: 'Not secure',\n    dangerous: '⚠ Not secure',\n    neutral: '',\n};`,
                 `const POPUP_TITLE_SECURITY_LABELS = {\n    secure: '',\n    insecure: ${JSON.stringify(translate('Not secure'))},\n    dangerous: ${JSON.stringify(translate('⚠ Not secure'))},\n    neutral: '',\n};`],
                [`const NOT_SECURE_SUMMARY = [\n    'Your connection to this site is not secure',\n    'You should not enter any sensitive information on this site (for ' +\n        'example, passwords or credit cards), because it could be stolen by ' +\n        'attackers.',\n];`,
                 `const NOT_SECURE_SUMMARY = [\n    ${JSON.stringify(translate('Your connection to this site is not secure'))},\n    ${JSON.stringify(translate('You should not enter any sensitive information on this site (for example, passwords or credit cards), because it could be stolen by attackers.'))},\n];`],
                [`const SECURITY_LEVEL_SUMMARIES = {\n    secure: [\n        'Connection is secure',\n        'Your information (for example, passwords or credit card numbers) is ' +\n            'private when it is sent to this site.',\n    ],\n    insecure: NOT_SECURE_SUMMARY,\n    dangerous: NOT_SECURE_SUMMARY,\n    neutral: ['Connection security information is not available for this page'],\n};`,
                 `const SECURITY_LEVEL_SUMMARIES = {\n    secure: [\n        ${JSON.stringify(translate('Connection is secure'))},\n        ${JSON.stringify(translate('Your information (for example, passwords or credit card numbers) is private when it is sent to this site.'))},\n    ],\n    insecure: NOT_SECURE_SUMMARY,\n    dangerous: NOT_SECURE_SUMMARY,\n    neutral: [${JSON.stringify(translate('Connection security information is not available for this page'))}],\n};`],
                ["return ms > 0 ? new Date(ms).toLocaleString() : 'unknown';", `return ms > 0 ? new Date(ms).toLocaleString() : ${JSON.stringify(translate('unknown'))};`],
                ["lines.push('', state.level === 'secure' ? 'Certificate is valid' : 'Certificate details');", `lines.push('', state.level === 'secure' ? ${JSON.stringify(translate('Certificate is valid'))} : ${JSON.stringify(translate('Certificate details'))});`],
                ['lines.push(`Error: ${state.certificateError}`);', 'lines.push(`Ошибка: ${state.certificateError}`);'],
                ['lines.push(`Issued to: ${certificate.subjectName}`, `Issued by: ${certificate.issuer}`, `Valid from: ${formatDate(certificate.validFromMs)}`, `Valid until: ${formatDate(certificate.validToMs)}`);',
                 'lines.push(`Кому выдан: ${certificate.subjectName}`, `Кем выдан: ${certificate.issuer}`, `Действителен с: ${formatDate(certificate.validFromMs)}`, `Действителен до: ${formatDate(certificate.validToMs)}`);'],
                ['lines.push(`Protocol: ${certificate.protocol}`);', 'lines.push(`Протокол: ${certificate.protocol}`);'],
                ["message: extractOrigin(state.url) ?? (state.url || 'This page'),", `message: extractOrigin(state.url) ?? (state.url || ${JSON.stringify(translate('This page'))}),`],
            ]);
        }
        if (moduleName === 'wsl') {
            source = replaceAnchors(source, [
                ['error: `This folder belongs to the WSL distro "${unc[1]}", but this window is connected to "${distro}".`,', 'error: `Эта папка относится к дистрибутиву WSL «${unc[1]}», а текущее окно подключено к «${distro}».`,'],
                ["warning: 'This folder is on the Windows filesystem. Accessing it from WSL (via /mnt) can be slow — for best performance keep projects inside the WSL filesystem.',",
                 `warning: ${JSON.stringify(translate('This folder is on the Windows filesystem. Accessing it from WSL (via /mnt) can be slow — for best performance keep projects inside the WSL filesystem.'))},`],
                ['return { error: `This location cannot be opened in WSL: ${winPath}` };', 'return { error: `Это расположение нельзя открыть в WSL: ${winPath}` };'],
                ["onStatus?.('Downloading the Antigravity binary\\u2026');", `onStatus?.(${JSON.stringify(translate('Downloading the Antigravity binary…'))});`],
                ['onStatus?.(`Installing into ${distro}\\u2026`);', 'onStatus?.(`Установка в ${distro}…`);'],
            ]);
        }
        if (moduleName === 'disconnectedPage') {
            source = replaceAnchors(source, [
                [`const BODY_BUTTON_LABELS = {\n    reconnect: 'Reconnect',\n    stop: 'Stop Server',\n    close: 'Close',\n};`,
                 `const BODY_BUTTON_LABELS = {\n    reconnect: ${JSON.stringify(translate('Reconnect'))},\n    stop: ${JSON.stringify(translate('Stop Server'))},\n    close: ${JSON.stringify(translate('Close'))},\n};`],
                [`    const title = restarting\n        ? 'Restarting…'\n        : connecting\n            ? 'Reconnecting…'\n            : 'Disconnected';`,
                 `    const title = restarting\n        ? ${JSON.stringify(translate('Restarting…'))}\n        : connecting\n            ? ${JSON.stringify(translate('Reconnecting…'))}\n            : ${JSON.stringify(translate('Disconnected'))};`],
                ['? `Restarting the Antigravity server on ${host}…`', '? `Перезапуск сервера Antigravity на ${host}…`'],
                ['? `Reconnecting to ${host}…`', '? `Повторное подключение к ${host}…`'],
                [': `Disconnected from ${host}`;', ': `Отключено от ${host}`;'],
                ["? 'This window opens it again once it has started.'", `? ${JSON.stringify(translate('This window opens it again once it has started.'))}`],
                ['? `Its server on ${host} stopped, and its agents with it.`', '? `Сервер на ${host} остановлен, а вместе с ним — и его агенты.`'],
                [': `Agents keep running on ${host}.`', ': `Агенты продолжают работать на ${host}.`'],
                ['? `Its agents on ${host} stopped with it.`', '? `Агенты на ${host} остановились вместе с ним.`'],
                [': `Agents keep running on ${host} unless its server stopped.`;', ': `Агенты продолжают работать на ${host}, если только сервер не остановлен.`;'],
            ]);
        }
        if (moduleName === 'sshPrompts') {
            source = replaceAnchors(source, [
                ["const TOUCH_TITLE = 'Touch your security key';", `const TOUCH_TITLE = ${JSON.stringify(translate('Touch your security key'))};`],
                ["(who) => (isAccount(who) ? ['Password', who] : undefined)", `(who) => (isAccount(who) ? [${JSON.stringify(translate('Password'))}, who] : undefined)`],
                ["(who) => (isAccount(who) ? ['Current password', who] : undefined)", `(who) => (isAccount(who) ? [${JSON.stringify(translate('Current password'))}, who] : undefined)`],
                ["(who) => (isAccount(who) ? ['New password', who] : undefined)", `(who) => (isAccount(who) ? [${JSON.stringify(translate('New password'))}, who] : undefined)`],
                ["(who) => (isAccount(who) ? ['Confirm new password', who] : undefined)", `(who) => (isAccount(who) ? [${JSON.stringify(translate('Confirm new password'))}, who] : undefined)`],
                ["(key) => ['Passphrase', baseName(key)]", `(key) => [${JSON.stringify(translate('Passphrase'))}, baseName(key)]`],
                ["return ['PIN', what.slice(1, -1)];", `return [${JSON.stringify(translate('PIN'))}, what.slice(1, -1)];`],
                ["return key < 0 ? undefined : ['PIN', baseName(what.slice(key + 5))];", `return key < 0 ? undefined : [${JSON.stringify(translate('PIN'))}, baseName(what.slice(key + 5))];`],
                ['? `Trust ${hostName(host.split(\' (\')[0])}?`', '? `Доверять ${hostName(host.split(\' (\')[0])}?`'],
                ['? `Connect to ${hostName(host)} anyway?`', '? `Всё равно подключиться к ${hostName(host)}?`'],
                ['return key ? `Add ${baseName(key.split(\' (\')[0])} to ssh-agent?` : undefined;', 'return key ? `Добавить ${baseName(key.split(\' (\')[0])} в ssh-agent?` : undefined;'],
                ['return `Question from ${who}`;', 'return `Вопрос от ${who}`;'],
                ['return `Verification code for ${who}`;', 'return `Код подтверждения для ${who}`;'],
                ['return `Password for ${who}`;', 'return `Пароль для ${who}`;'],
                ['return /\\bpin\\b/i.test(text) ? `PIN for ${who}` : `Sign in to ${who}`;', 'return /\\bpin\\b/i.test(text) ? `ПИН-код для ${who}` : `Вход для ${who}`;'],
                ["buttons: confirm ? ['Yes', 'No'] : ['Cancel'],", `buttons: confirm ? [${JSON.stringify(translate('Yes'))}, ${JSON.stringify(translate('No'))}] : [${JSON.stringify(translate('Cancel'))}],`],
            ]);
        }
        if (moduleName === 'sshErrorText') {
            source = replaceAnchors(source, [
                ['return `Error code: ${err.code}\\nLogs: ${logPath()}`;', 'return `Код ошибки: ${err.code}\\nЖурнал: ${logPath()}`;'],
                ['return err.reportedByRemote ? `${label} reported: ${text}` : text;', 'return err.reportedByRemote ? `Ответ от ${label}: ${text}` : text;'],
                [": 'The connection was closed before it finished.';", `: ${JSON.stringify(translate('The connection was closed before it finished.'))};`],
                ['return `Windows SSH hosts aren\'t supported yet. ${sshArgs_1.LINUX_HOST_NEEDED}`;', 'return `SSH-хосты на Windows пока не поддерживаются. ${sshArgs_1.LINUX_HOST_NEEDED}`;'],
                ['return pointsToLog ? `${text}\\nLogs: ${logPath()}` : text;', 'return pointsToLog ? `${text}\\nЖурнал: ${logPath()}` : text;'],
            ]);
        }
        if (moduleName === 'sshConnection') {
            source = replaceAnchors(source, [
                ['return `Checking ${label}…`;', 'return `Проверка ${label}…`;'],
                ['return `Waiting for another window to finish installing on ${label}…`;', 'return `Ожидание завершения установки в другом окне на ${label}…`;'],
                ['return `Replacing an invalid server binary on ${label}…`;', 'return `Замена повреждённого файла сервера на ${label}…`;'],
                ['return `Downloading the Antigravity server on ${label}…`;', 'return `Загрузка сервера Antigravity на ${label}…`;'],
                ['return `Installed the Antigravity server on ${label}.`;', 'return `Сервер Antigravity установлен на ${label}.`;'],
                ['return `Starting the Antigravity server on ${label}…`;', 'return `Запуск сервера Antigravity на ${label}…`;'],
                ['return `Connecting to the running server on ${label}…`;', 'return `Подключение к запущенному серверу на ${label}…`;'],
                ['return `Restarting the Antigravity server on ${label}…`;', 'return `Перезапуск сервера Antigravity на ${label}…`;'],
                ["return `Checking whether another host still runs your Antigravity server…`;", `return ${JSON.stringify(translate('Checking whether another host still runs your Antigravity server…'))};`],
                ['return `Moving the Antigravity server to ${label}…`;', 'return `Перенос сервера Antigravity на ${label}…`;'],
            ]);
        }
        if (moduleName === 'sshArgs') {
            source = replaceAnchors(source, [
                ["exports.LINUX_HOST_NEEDED = 'Antigravity needs a Linux host on x64 or arm64 with glibc 2.26 or newer.';", `exports.LINUX_HOST_NEEDED = ${JSON.stringify(translate('Antigravity needs a Linux host on x64 or arm64 with glibc 2.26 or newer.'))};`],
                ['return `Couldn\'t connect to the SSH host (${String(code)}).`;', 'return `Не удалось подключиться к SSH-хосту (${String(code)}).`;'],
                [`const AUTH_FAILED_TEXT = {\n    yes: 'SSH authentication failed. Check your password, code or keys, then try again.',\n    onReconnect: 'SSH authentication failed. Click Reconnect to sign in again.',\n    no: "SSH authentication failed. Antigravity can't answer password or code prompts on Windows yet: set up key-based login with ssh-agent, then try again.",\n};`,
                 `const AUTH_FAILED_TEXT = {\n    yes: ${JSON.stringify(translate('SSH authentication failed. Check your password, code or keys, then try again.'))},\n    onReconnect: ${JSON.stringify(translate('SSH authentication failed. Click Reconnect to sign in again.'))},\n    no: ${JSON.stringify(translate("SSH authentication failed. Antigravity can't answer password or code prompts on Windows yet: set up key-based login with ssh-agent, then try again."))},\n};`],
                ['return "That SSH host isn\'t valid. Enter an alias from your SSH config or a host like user@host or user@host:2222.";', `return ${JSON.stringify(translate("That SSH host isn't valid. Enter an alias from your SSH config or a host like user@host or user@host:2222."))};`],
                ['? "The host\'s SSH key is unknown or has changed. Save it with ssh in a terminal. If it changed, ask the host\'s owner first: the connection may be intercepted."', `? ${JSON.stringify(translate("The host's SSH key is unknown or has changed. Save it with ssh in a terminal. If it changed, ask the host's owner first: the connection may be intercepted."))}`],
                [': "The host\'s SSH key has changed or isn\'t trusted. If it changed, ask the host\'s owner first: the connection may be intercepted.";', `: ${JSON.stringify(translate("The host's SSH key has changed or isn't trusted. If it changed, ask the host's owner first: the connection may be intercepted."))};`],
                ["return `Couldn't connect to the SSH host. Check its name, your network and ssh config (e.g. a ProxyCommand), and that ssh to it works in a terminal${prompts === 'no' ? ' without a prompt' : ''}.`;",
                 "return `Не удалось подключиться к SSH-хосту. Проверьте его имя, сеть и конфигурацию SSH (например, ProxyCommand) и убедитесь, что ssh подключается к нему в терминале${prompts === 'no' ? ' без интерактивных запросов' : ''}.`;"],
                ['return "SSH can\'t use your SSH config file. Fix the problem ssh reports, or choose another config file.";', `return ${JSON.stringify(translate("SSH can't use your SSH config file. Fix the problem ssh reports, or choose another config file."))};`],
                ["return 'SSH port forwarding failed. Make sure the server allows TCP forwarding (AllowTcpForwarding) for your account, then try again.';", `return ${JSON.stringify(translate('SSH port forwarding failed. Make sure the server allows TCP forwarding (AllowTcpForwarding) for your account, then try again.'))};`],
                ['return `The SSH host isn\'t supported. ${exports.LINUX_HOST_NEEDED} Windows and macOS hosts aren\'t supported yet.`;', 'return `Этот SSH-хост не поддерживается. ${exports.LINUX_HOST_NEEDED} Хосты на Windows и macOS пока не поддерживаются.`;'],
                ["return 'Another host that shares your home directory runs the Antigravity server. Connect to that host, or connect again and choose Take Over.';", `return ${JSON.stringify(translate('Another host that shares your home directory runs the Antigravity server. Connect to that host, or connect again and choose Take Over.'))};`],
                ['return "Couldn\'t install the Antigravity server on the SSH host. Make sure it has free disk space, and that it or this computer can download from the internet.";', `return ${JSON.stringify(translate("Couldn't install the Antigravity server on the SSH host. Make sure it has free disk space, and that it or this computer can download from the internet."))};`],
                ['return `The Antigravity server failed to start on the SSH host. See its log in ~/${types_1.REMOTE_INSTALL_ROOT}/data on that host.`;', 'return `Не удалось запустить сервер Antigravity на SSH-хосте. Подробности см. в журнале ~/${types_1.REMOTE_INSTALL_ROOT}/data на этом хосте.`;'],
                ["return 'The remote server is out of date. Reconnect to restart and update it.';", `return ${JSON.stringify(translate('The remote server is out of date. Reconnect to restart and update it.'))};`],
                ["return 'The Antigravity server on the SSH host stopped. Reconnect to start it again.';", `return ${JSON.stringify(translate('The Antigravity server on the SSH host stopped. Reconnect to start it again.'))};`],
                ["return 'The SSH connection closed. Check your network connection, then reconnect.';", `return ${JSON.stringify(translate('The SSH connection closed. Check your network connection, then reconnect.'))};`],
                ["return 'The connection was cancelled.';", `return ${JSON.stringify(translate('The connection was cancelled.'))};`],
                ['return "Couldn\'t connect to the SSH host. Try ssh to it in a terminal, and see the Antigravity log for details.";', `return ${JSON.stringify(translate("Couldn't connect to the SSH host. Try ssh to it in a terminal, and see the Antigravity log for details."))};`],
            ]);
        }
        if (moduleName === 'sshConfigHosts') {
            source = replaceAnchors(source, [
                ["const NOT_CONFIG = \"isn't an SSH config file\";", `const NOT_CONFIG = ${JSON.stringify(translate("isn't an SSH config file"))};`],
                ["const CHOOSE_CONFIG = 'Choose a file of ssh settings, such as ~/.ssh/config.';", `const CHOOSE_CONFIG = ${JSON.stringify(translate('Choose a file of ssh settings, such as ~/.ssh/config.'))};`],
                ["const UNREADABLE = \"is saved in a way ssh can't read\";", `const UNREADABLE = ${JSON.stringify(translate("is saved in a way ssh can't read"))};`],
                ["const SAVE_AS_UTF8 = 'Save it as UTF-8 without a byte-order mark.';", `const SAVE_AS_UTF8 = ${JSON.stringify(translate('Save it as UTF-8 without a byte-order mark.'))};`],
                ['const BINARY = notConfig("it\'s a binary file");', `const BINARY = notConfig(${JSON.stringify(translate("it's a binary file"))});`],
                ["const KEY = notConfig('it holds a key or certificate');", `const KEY = notConfig(${JSON.stringify(translate('it holds a key or certificate'))});`],
                ["const PUBLIC_KEYS = notConfig('it holds SSH public keys, like a .pub or authorized_keys file');", `const PUBLIC_KEYS = notConfig(${JSON.stringify(translate('it holds SSH public keys, like a .pub or authorized_keys file'))});`],
                ["const HOST_KEYS = notConfig('it lists SSH host keys, like known_hosts');", `const HOST_KEYS = notConfig(${JSON.stringify(translate('it lists SSH host keys, like known_hosts'))});`],
                ["why: 'it starts with a byte-order mark',", `why: ${JSON.stringify(translate('it starts with a byte-order mark'))},`],
                ["why: \"it's saved as UTF-16\",", `why: ${JSON.stringify(translate("it's saved as UTF-16"))},`],
                ["throw invalid('must be a path on one line.');", `throw invalid(${JSON.stringify(translate('must be a path on one line.'))});`],
                ['throw invalid(`must be an absolute path (got ${shown}).`);', 'throw invalid(`должен быть абсолютным путём (получено: ${shown}).`);'],
                ['throw invalid(`must be on one of this computer\'s drives (got ${shown}).`);', 'throw invalid(`должен находиться на одном из дисков этого компьютера (получено: ${shown}).`);'],
                ['throw invalid(`can\'t be on a network share (${shown}).`);', 'throw invalid(`не может находиться в сетевой папке (${shown}).`);'],
                ['${shown} doesn\'t exist or can\'t be read.', 'Файл ${shown} не существует или недоступен для чтения.', 2],
                ['throw invalid(`${shown} isn\'t a file.`);', 'throw invalid(`Путь ${shown} не является файлом.`);'],
                ['throw invalid(`${shown} can be changed by others: it must be yours or root\'s, and not group- or world-writable.`);', 'throw invalid(`Файл ${shown} доступен для изменения другим пользователям: он должен принадлежать вам или root и не иметь прав на запись для группы или остальных.`);'],
                ['? invalid(`${shown} is now a link: choose the file again.`)', '? invalid(`Файл ${shown} теперь является ссылкой: выберите файл заново.`)'],
                ['throw invalid(`${shown} is over 4 MiB.`);', 'throw invalid(`Размер файла ${shown} превышает 4 МиБ.`);'],
                ['`The SSH config file ${problem}`', '`Файл конфигурации SSH ${problem}`'],
            ]);
        }
        if (moduleName === 'sshBridge') {
            source = replaceAnchor(source,
                "const BAD_CONFIG_FILE = 'The SSH config file must be a path of at most 4 KiB.';",
                `const BAD_CONFIG_FILE = ${JSON.stringify(translate('The SSH config file must be a path of at most 4 KiB.'))};`,
            );
        }
        if (moduleName === 'remoteManager') {
            source = replaceAnchors(source, [
                ['message: `${name} can\'t be the SSH config file`,', 'message: `Файл «${name}» нельзя использовать как конфигурацию SSH`,'],
                ["'Sign-in failed'", JSON.stringify(translate('Sign-in failed')), 2],
                ['message: `Stop the Antigravity server on ${entry.label}?`,', 'message: `Остановить сервер Antigravity на ${entry.label}?`,'],
                ['message: `Not connected to ${label}`,', 'message: `Нет подключения к ${label}`,'],
                ['message: `Allow ${label} to use your microphone?`,', 'message: `Разрешить хосту ${label} использовать ваш микрофон?`,'],
                ['detail: `The page in this window comes from ${label}. If you allow it, that ` +', 'detail: `Страница в этом окне загружена с ${label}. Если вы разрешите, этот ` +'],
                ['"host can use this computer\'s microphone for voice whenever one of " +', '"хост сможет использовать микрофон вашего компьютера для голосового ввода, пока открыто " +'],
                ["'its windows is open. Antigravity asks again after you quit it.',", "'любое его окно. После выхода из Antigravity запрос появится снова.',"],
                ['message: `Sign in to your organization for ${entry.label}?`,', 'message: `Войти в аккаунт организации для ${entry.label}?`,'],
                ["detail: 'Continue only if you just chose to sign in with your organization ' +", "detail: 'Продолжайте только в том случае, если вы только что выбрали вход через организацию ' +"],
                ['`in this window. ${entry.label} will get access to your ` +', '`в этом окне. Хост ${entry.label} получит доступ к аккаунту ` +'],
                ['"organization\'s Google Cloud account.\\n" +', '"Google Cloud вашей организации.\\n" +'],
                ['`Workforce pool: ${names[1]}  Provider: ${names[2]}`', '`Пул сотрудников: ${names[1]}  Поставщик: ${names[2]}`'],
                [': `Identity provider: ${provider}`),', ': `Поставщик удостоверений: ${provider}`),'],
                ['message: `Finish this sign-in on ${entry.label}?`,', 'message: `Завершить вход на ${entry.label}?`,'],
                ['detail: `Continue only if you just chose to sign in from the ${entry.label} ` +', 'detail: `Продолжайте только в том случае, если вы только что начали вход из окна ${entry.label}. ` +'],
                ["'window. Your browser opens the sign-in page; once you sign in, ' +", "'Браузер откроет страницу входа; после авторизации ' +"],
                ['`${entry.label} gets access to that account.\\n` +', '`хост ${entry.label} получит доступ к этому аккаунту.\\n` +'],
                ['`Sign-in page: ${(0, types_1.sanitizeRemoteText)(new URL(origin).host, 200)}`,', '`Страница входа: ${(0, types_1.sanitizeRemoteText)(new URL(origin).host, 200)}`,'],
                ['`This window\'s Antigravity server runs on ${host}, another machine that shares your home directory.`', '`Сервер Antigravity этого окна запущен на ${host} — другой машине с общим домашним каталогом.`'],
                ['`Your Antigravity server runs on ${host}, another machine that shares your home directory.`', '`Ваш сервер Antigravity запущен на ${host} — другой машине с общим домашним каталогом.`'],
                ['`${host}, another machine that shares your home directory, started your Antigravity server.`', '`Машина ${host}, использующая с вами общий домашний каталог, запустила ваш сервер Antigravity.`'],
                ['`${label} reached ${here} this time. Cancel and reconnect to try again for ${host}, or take over to stop the server on ${host}, and its agents, and run it on ${here} instead.`', '`На этот раз подключение ${label} попало на ${here}. Нажмите «Отмена» и переподключитесь, чтобы снова попасть на ${host}, или выберите «Перехватить управление», чтобы остановить сервер на ${host} вместе с агентами и запустить его на ${here}.`'],
                ['`${label} reached ${here}. Take over to stop the server on ${host}, and its agents, and run it on ${here} instead. To keep it running, connect to ${host}.`', '`Подключение ${label} попало на ${here}. Выберите «Перехватить управление», чтобы остановить сервер на ${host} вместе с агентами и запустить его на ${here}. Чтобы оставить его работать, подключитесь к ${host}.`'],
                ['`${label} reached ${here}. Take over only if that server no longer runs, for example if ${host} was shut down or replaced: if it still runs, both servers would write the same files. To check, connect to ${host}.`', '`Подключение ${label} попало на ${here}. Перехватывайте управление только если тот сервер больше не работает (например, ${host} выключен или заменён): если он ещё запущен, оба сервера будут записывать одни и те же файлы. Чтобы проверить, подключитесь к ${host}.`'],
            ]);
        }
        if (moduleName === 'signInCallback') {
            source = replaceAnchors(source, [
                ["<!doctype html><html lang=\"en\">", "<!doctype html><html lang=\"ru\">"],
                ["const SIGNED_IN = page('You have successfully authenticated.', 'You can close this tab and return to Antigravity.');",
                 `const SIGNED_IN = page(${JSON.stringify(translate('You have successfully authenticated.'))}, ${JSON.stringify(translate('You can close this tab and return to Antigravity.'))});`],
                ['return page("Sign-in didn\'t finish", `Antigravity couldn\'t reach ${host} to finish signing in. ` +',
                 `return page(${JSON.stringify(translate("Sign-in didn't finish"))}, \`Antigravity не удалось связаться с \${host} для завершения входа. \` +`],
                ["'Sign in again from Antigravity.');", "'Повторите вход из Antigravity.');", 2],
                ['return page("Sign-in didn\'t finish", \'This sign-in came back from another server than the sign-in page you \' +',
                 `return page(${JSON.stringify(translate("Sign-in didn't finish"))}, 'Ответ на вход пришёл с другого сервера, отличного от выбранной вами страницы входа, ' +`],
                ['`agreed to, so Antigravity didn\'t pass it on to ${host}.`);', '`поэтому Antigravity не передал его хосту ${host}.`);'],
                ['return page("Sign-in didn\'t finish", `Antigravity on ${host} couldn\'t finish signing in (HTTP ${status}). ` +',
                 `return page(${JSON.stringify(translate("Sign-in didn't finish"))}, \`Antigravity на \${host} не удалось завершить вход (HTTP \${status}). \` +`],
            ]);
        }
        if (source !== original.data.toString('utf8')) put(name, source);
    }
    return {image:repack(archive, changes), keyCount:dictionary.size, files:[...changes.keys()]};
}

function main() {
    const [action, installArg, outArg] = process.argv.slice(2);
    if (!['status','build','apply','restore'].includes(action)) throw new Error('Usage: node localize.cjs status|build|apply|restore [Antigravity directory] [output file]');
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
    const audit = {version:appVersion, originalSHA256:hash(original), localizedSHA256:hash(result.image), dictionaryKeys:result.keyCount, files:result.files};
    console.log(JSON.stringify(audit,null,2));
    if (action === 'build') {
        const outTarget = outArg || path.join(versionDir, 'app.asar.preview');
        fs.mkdirSync(path.dirname(outTarget), {recursive:true});
        atomicWrite(outTarget, result.image);
        return;
    }
    fs.mkdirSync(versionDir,{recursive:true});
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
