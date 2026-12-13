import englishStatusTranslations from './locales/en-status.json' with { type: 'json' };
import englishUiTranslations from './locales/en-ui.json' with { type: 'json' };
import japaneseStatusTranslations from './locales/ja-status.json' with { type: 'json' };
import japaneseUiTranslations from './locales/ja-ui.json' with { type: 'json' };

const hanRun = /\p{Script=Han}+/gu;
const japaneseStatusFragments = makeStatusFragments(japaneseStatusTranslations);
const englishStatusFragments = makeStatusFragments(englishStatusTranslations);

function makeStatusFragments(translations) {
  return Object.entries(translations)
    .filter(([source]) => source.length >= 8 && /\p{Script=Han}/u.test(source))
    .sort(([a], [b]) => b.length - a.length);
}

export function resolveLanguage(request, url = new URL(request.url, 'http://localhost')) {
  const explicit = url.searchParams.get('lang');
  if (explicit === 'ja' || explicit === 'zh' || explicit === 'en') return explicit;
  return 'en';
}

function translateStatus(value, statusTranslations, uiTranslations, statusFragments) {
  if (typeof value !== 'string') return value;
  if (Object.hasOwn(statusTranslations, value)) return statusTranslations[value];
  let translated = value;
  for (const [source, replacement] of statusFragments) {
    translated = translated.replaceAll(source, replacement);
  }
  return translated.replace(hanRun, run => statusTranslations[run] ?? uiTranslations[run] ?? run);
}

export function translateJapaneseStatus(value) {
  return translateStatus(value, japaneseStatusTranslations, japaneseUiTranslations, japaneseStatusFragments);
}

export function translateEnglishStatus(value) {
  if (typeof value !== 'string') return value;
  return translateStatus(value.replaceAll('/月', '/month'), englishStatusTranslations, englishUiTranslations, englishStatusFragments);
}

// Only add word breaks at translated text boundaries. Other template fragments
// can be parts of DOM identifiers, CSS dimensions, or ISO timestamps.
function translateUiRuns(value, uiTranslations, language) {
  return value.replace(/\p{Script=Han}+|，/gu, (run, offset) => {
    let translation = uiTranslations[run];
    if (translation == null) return run;
    if (language === 'en') {
      if (run === '，') return ', ';
      if (value[offset - 1] === '}' && /^[A-Za-z]/.test(translation)) translation = ' ' + translation;
      if (value.startsWith('${', offset + run.length) && /[a-z0-9]$/i.test(translation)) translation += ' ';
    }
    return translation;
  });
}

function translateUiText(value, uiTranslations, language) {
  const phrase = value.trim();
  if (phrase === '日本語' || phrase === '中文') return value;
  return Object.hasOwn(uiTranslations, phrase)
    ? value.replace(phrase, () => uiTranslations[phrase])
    : translateUiRuns(value, uiTranslations, language);
}

export function localizeDashboardHtml(html, language) {
  if (language !== 'ja' && language !== 'en') return html;
  const hourlyLabel = language === 'ja' ? '日本标准时间 UTC+9' : 'Japan Standard Time (JST, UTC+9)';
  html = html
    .replace('data-tz="Asia/Shanghai" class="active" aria-pressed="true"', 'data-tz="Asia/Shanghai" aria-pressed="false"')
    .replace('data-tz="Asia/Tokyo" aria-pressed="false"', 'data-tz="Asia/Tokyo" class="active" aria-pressed="true"')
    .replace(/(id="hourly-tz-label">)[^<]+/, `$1${hourlyLabel}`);
  const uiTranslations = language === 'ja' ? japaneseUiTranslations : englishUiTranslations;
  return html.replace(/<!--[\s\S]*?-->|<script\b[^>]*>[\s\S]*?<\/script>|<[^>]*>|[^<]+/gi, token => {
    if (token.startsWith('<!--')) return token;
    if (/^<script\b/i.test(token)) {
      const openEnd = token.indexOf('>') + 1;
      const closeStart = token.toLowerCase().lastIndexOf('</script>');
      const script = token.slice(openEnd, closeStart);
      const localizedScript = translateUiRuns(script, uiTranslations, language);
      return token.slice(0, openEnd) + localizedScript + token.slice(closeStart);
    }
    if (token.startsWith('<')) {
      return token.replace(/(\s(?:title|aria-label|aria-description|placeholder)\s*=\s*)(["'])(.*?)\2/gi,
        (_match, prefix, quote, value) => `${prefix}${quote}${translateUiText(value, uiTranslations, language)}${quote}`);
    }
    return translateUiText(token, uiTranslations, language);
  });
}

const PRESENTATION_KEYS = new Set([
  'planName', 'detectedPlanName', 'quotaSourceLabel', 'resetSourceLabel', 'sourceLabel',
  'tierLabel', 'reason', 'message', 'detail'
]);
const API_STATUS_BRANCHES = new Set(['quotaStatus', 'quotaResets', 'diagnostics', 'quotaSyncDiagnostics', 'tierCostStats']);
const RESET_PERCENT = String.raw`-?\d+(?:\.\d+)?(?:e[+-]\d+)?%`;
const RESET_DATETIME = String.raw`\d{2}-\d{2}T\d{2}:\d{2}`;
const AUTO_RESET_NOTES = [
  [new RegExp(String.raw`^5H 窗口官方回血重置 \((${RESET_PERCENT} → ${RESET_PERCENT})\)$`, 'u'),
    '5時間枠の公式リセットを検出 ($1)',
    'Detected official 5h window reset ($1)'],
  [/^5H 窗口官方重算重置时间 \((\d{2}:\d{2} → \d{2}:\d{2} UTC)\)$/u,
    '5時間枠の公式リセット時刻の変更を検出 ($1)',
    'Detected a change to the official 5h reset time ($1)'],
  [new RegExp(String.raw`^自动检测到官方周内重置 \((${RESET_PERCENT} → ${RESET_PERCENT})\)，自然重置时间不变$`, 'u'),
    '7日枠の途中で公式リセットを検出 ($1)、予定時刻は変更なし',
    'Detected an official in-cycle weekly reset ($1); scheduled reset unchanged'],
  [new RegExp(String.raw`^自动检测到官方重算重置时间 \((${RESET_DATETIME} → ${RESET_DATETIME} UTC)\)$`, 'u'),
    '7日枠の公式リセット時刻の変更を検出 ($1)',
    'Detected a change to the official weekly reset time ($1)'],
  [new RegExp(String.raw`^自动检测到新周期重新锚定 \((${RESET_DATETIME} UTC)\)$`, 'u'),
    '7日枠の新しいリセット予定時刻を検出 ($1)',
    'Detected a new weekly reset cycle anchor ($1)'],
  [/^已自动识别周内重置 \(自 (\d{2}:\d{2}:\d{2}) 起重算消耗 · 原自然重置时间不变\)$/u,
    '週内リセットを検出。$1から使用量を再集計（予定時刻は変更なし）',
    'Detected an in-cycle reset; usage recalculated from $1, scheduled reset unchanged'],
  [/^已自动识别完全重置 \(自 (\d{2}:\d{2}:\d{2}) 起重算新自然重置周期\)$/u,
    '利用枠の全面リセットを検出。$1から新しい集計期間を開始',
    'Detected a full quota reset; new natural cycle recalculated from $1'],
  [/^检测到采样周内重置 \(自 (\d{2}:\d{2}:\d{2}) 起算 · 原自然重置时间不变\)$/u,
    '使用量の記録から週内リセットを検出。$1から再集計（予定時刻は変更なし）',
    'Detected an in-cycle reset from usage samples at $1; scheduled reset unchanged'],
  [/^当前周期为重置后重新计算的自然周期$/u, 'リセット後に再計算した集計期間',
    'Current cycle recalculated after reset']
];

function translateAutoResetNote(note, language) {
  for (const [pattern, japanese, english] of AUTO_RESET_NOTES) {
    if (pattern.test(note)) return note.replace(pattern, language === 'ja' ? japanese : english);
  }
  return note;
}

// Project known presentation fields and automatic reset notes generated by the collector.
export function localizeApiPayload(payload, language) {
  if ((language !== 'ja' && language !== 'en') || !payload || typeof payload !== 'object') return payload;
  const translate = language === 'ja' ? translateJapaneseStatus : translateEnglishStatus;
  const clone = { ...payload };
  if (typeof payload.error === 'string') clone.error = translate(payload.error);
  if (typeof payload.timezoneLabel === 'string') clone.timezoneLabel = translate(payload.timezoneLabel);
  const visit = (value, branch) => {
    if (!value || typeof value !== 'object') return value;
    const output = Array.isArray(value) ? value.slice() : { ...value };
    for (const [key, child] of Object.entries(value)) {
      if (typeof child === 'string' && PRESENTATION_KEYS.has(key)) {
        output[key] = translate(child);
      } else if (language === 'en' && branch === 'tierCostStats' && (key === 'label' || key === 'shortLabel') && child === '默认') {
        output[key] = translate(child);
      } else if (branch === 'plansCatalog' && key === 'name' && typeof child === 'string') {
        output[key] = translate(child);
      } else if (key === 'note' && value.source === 'auto' && typeof child === 'string') {
        output[key] = translateAutoResetNote(child, language);
      } else if (child && typeof child === 'object') {
        output[key] = visit(child, branch);
      }
    }
    return output;
  };
  for (const key of API_STATUS_BRANCHES) {
    if (payload[key] && typeof payload[key] === 'object') clone[key] = visit(payload[key], key);
  }
  if (language === 'en' && payload.plansCatalog) clone.plansCatalog = visit(payload.plansCatalog, 'plansCatalog');
  return clone;
}
