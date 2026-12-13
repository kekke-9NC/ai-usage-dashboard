import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test, { after } from 'node:test';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { localizeApiPayload, localizeDashboardHtml, resolveLanguage, translateJapaneseStatus } from '../src/japanese.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const htmlPath = path.join(root, 'public/index.html');
const html = fs.readFileSync(htmlPath, 'utf8');
const enStatusTranslations = JSON.parse(fs.readFileSync(path.join(root, 'src/locales/en-status.json'), 'utf8'));
const enUiTranslations = JSON.parse(fs.readFileSync(path.join(root, 'src/locales/en-ui.json'), 'utf8'));
const jaUiTranslations = JSON.parse(fs.readFileSync(path.join(root, 'src/locales/ja-ui.json'), 'utf8'));
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'ai-dashboard-ja-test-'));
const fixture = path.join(temp, 'checkout');
let child;
let baseUrl;
let serverOutput = '';

after(async () => {
  if (child && child.exitCode === null && child.signalCode === null) {
    child.kill('SIGTERM');
    if (!(await waitForChildExit(child, 1500))) {
      child.kill('SIGKILL');
      await waitForChildExit(child, 1500);
    }
  }
  fs.rmSync(temp, { recursive: true, force: true });
});

test('Node entrypoints and localized inline scripts parse', () => {
  for (const rel of ['src/server.mjs', 'src/japanese.mjs', 'src/cli.mjs']) {
    const result = spawnSyncNodeCheck(path.join(root, rel));
    assert.equal(result.status, 0, result.stderr);
  }
  for (const source of [html, localizeDashboardHtml(html, 'en'), localizeDashboardHtml(html, 'ja')]) {
    const scripts = [...source.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)];
    assert.ok(scripts.length > 0);
    scripts.forEach((match, index) => new vm.Script(match[1], { filename: `inline-${index}.js` }));
  }
});

test('language selection defaults to English regardless of Accept-Language and honors explicit selection', () => {
  const req = (url, accept = '') => ({ url, headers: { host: 'localhost', 'accept-language': accept } });
  assert.equal(resolveLanguage(req('/')), 'en');
  assert.equal(resolveLanguage(req('/', 'en-US,en;q=0.9')), 'en');
  assert.equal(resolveLanguage(req('/', 'ja-JP,ja;q=0.9')), 'en');
  assert.equal(resolveLanguage(req('/', 'zh-CN;q=0.9,ja-JP;q=0.6')), 'en');
  assert.equal(resolveLanguage(req('/?lang=en', 'ja-JP')), 'en');
  assert.equal(resolveLanguage(req('/?lang=ja', 'zh-CN')), 'ja');
  assert.equal(resolveLanguage(req('/?lang=zh', 'ja')), 'zh');
});

test('English UI dictionary covers the Japanese UI source catalog', () => {
  const missing = Object.keys(jaUiTranslations).filter(key => !Object.hasOwn(enUiTranslations, key));
  assert.deepEqual(missing, [], `English UI translations missing source keys: ${missing.join(', ')}`);

  for (const [source, translation] of Object.entries(enUiTranslations)) {
    assert.equal(typeof translation, 'string', `${source} has a string translation`);
    assert.notEqual(translation.trim(), '', `${source} has a non-empty translation`);
    assert.doesNotMatch(translation, /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/u,
      `${source} is rendered in English`);
  }
});

test('provider headings use accessible inline SVG marks in quota and today cards', () => {
  const providers = [
    { symbol: 'ui-provider-claude', card: 'card-quota-claude', color: 'icon-claude', label: 'Claude Code', kpi: 'kpi-today-claude', kpiLabel: '今日 Claude' },
    { symbol: 'ui-provider-openai', card: 'card-quota-gpt', color: 'icon-gpt', label: 'OpenAI Codex / GPT', kpi: 'kpi-today-gpt', kpiLabel: '今日 OpenAI / GPT' },
    { symbol: 'ui-provider-antigravity', card: 'card-quota-agy', color: 'icon-agy', label: 'Google Antigravity', kpi: 'kpi-today-agy', kpiLabel: '今日 Antigravity' }
  ];

  for (const provider of providers) {
    const icon = `<svg class="ui-icon provider-icon ${provider.color}" aria-hidden="true"><use href="#${provider.symbol}"></use></svg>`;
    assert.equal([...html.matchAll(new RegExp(`<symbol id="${provider.symbol}"`, 'g'))].length, 1);

    const cardStart = html.indexOf(`id="${provider.card}"`);
    const cardEnd = html.indexOf('</article>', cardStart);
    assert.ok(cardStart >= 0 && cardEnd > cardStart);
    const cardMarkup = html.slice(cardStart, cardEnd);
    assert.ok(cardMarkup.includes(icon), `${provider.card} uses its provider icon`);
    assert.ok(cardMarkup.includes(`<span>${provider.label}</span>`));

    const kpiStart = html.indexOf(`data-tip-key="${provider.kpi}"`);
    const kpiEnd = html.indexOf('</section>', kpiStart);
    assert.ok(kpiStart >= 0 && kpiEnd > kpiStart);
    const kpiMarkup = html.slice(kpiStart, kpiEnd);
    assert.ok(kpiMarkup.includes(icon), `${provider.kpi} uses its provider icon`);
    assert.ok(kpiMarkup.includes(provider.kpiLabel));
  }
});

test('official provider icon symbols preserve pinned SVG drawing bodies and paint attributes', () => {
  const expected = [
    { id: 'ui-provider-openai', sha256: '7605d8b227e40a3fa895840debb17623e581461658b881acca178e7ca1a1a037' },
    { id: 'ui-provider-claude', sha256: 'f9e9af8e1408ceded0ec5724c920b8038a8b1f6d25f43b702bc88a1e066b3832' },
    { id: 'ui-provider-antigravity', sha256: '1bdcccf5e3d64c2cbefac28a7c602d418d6c7df76c2f70b88b12f22092450740' }
  ];

  for (const { id, sha256 } of expected) {
    const symbols = [...html.matchAll(new RegExp(`<symbol id="${id}"([^>]*)>([\\s\\S]*?)<\\/symbol>`, 'g'))];
    assert.equal(symbols.length, 1, `${id} is declared once`);
    const [, attributes, body] = symbols[0];
    assert.match(attributes, /\bviewBox="0 0 24 24"/);
    assert.match(attributes, /\bstroke="none"/);
    assert.equal(crypto.createHash('sha256').update(body.trim()).digest('hex'), sha256, `${id} drawing body`);
  }

  const openai = html.match(/<symbol id="ui-provider-openai"([^>]*)>/)?.[1] ?? '';
  assert.match(openai, /\bfill="currentColor"/);
  assert.match(openai, /\bfill-rule="evenodd"/);
  assert.match(openai, /\bstyle="color: var\(--text-primary\);"/);
});

test('provider helper icons reuse the corresponding provider symbols', () => {
  const helperStart = html.indexOf('const PROVIDER_ICON_BY_CLASS');
  const helperEnd = html.indexOf('function setIconText', helperStart);
  assert.ok(helperStart >= 0 && helperEnd > helperStart);
  const uiIcon = vm.runInNewContext(`${html.slice(helperStart, helperEnd)}uiIcon`, {});

  for (const [colorClass, symbol] of [
    ['icon-claude', 'provider-claude'],
    ['icon-agy', 'provider-antigravity'],
    ['icon-gpt', 'provider-openai']
  ]) {
    assert.equal(uiIcon('provider', colorClass),
      `<svg class="ui-icon ${colorClass}" aria-hidden="true"><use href="#ui-${symbol}"></use></svg>`);
  }
  assert.equal(uiIcon('provider', 'icon-tp'),
    '<svg class="ui-icon icon-tp" aria-hidden="true"><use href="#ui-provider"></use></svg>');
  assert.equal(uiIcon('provider'),
    '<svg class="ui-icon" aria-hidden="true"><use href="#ui-provider"></use></svg>');
});

test('weekly and quota reset pool switchers use provider-specific icons', () => {
  const expected = [
    ['weekly-pool-switcher', 'claude', 'ui-provider-claude'],
    ['weekly-pool-switcher', 'gpt', 'ui-provider-openai'],
    ['weekly-pool-switcher', 'agy-gemini', 'ui-provider-antigravity'],
    ['qr-pool-switcher', 'claude', 'ui-provider-claude'],
    ['qr-pool-switcher', 'gpt', 'ui-provider-openai'],
    ['qr-pool-switcher', 'agy-gemini', 'ui-provider-antigravity']
  ];

  for (const [switcher, pool, symbol] of expected) {
    const start = html.indexOf(`id="${switcher}"`);
    const end = html.indexOf('</div>', start);
    assert.ok(start >= 0 && end > start, `${switcher} exists`);
    const button = html.slice(start, end).match(new RegExp(`<button[^>]*data-(?:weekly|qr)-pool="${pool}"[^>]*>[\\s\\S]*?<use href="#([^"]+)"`));
    assert.ok(button, `${switcher} has a ${pool} button icon`);
    assert.equal(button[1], symbol, `${switcher} ${pool} icon`);
  }
});

test('Japanese dashboard translates mixed-language captions and input labels', () => {
  const japanese = localizeDashboardHtml(html, 'ja');
  assert.match(japanese, /<nav[^>]+aria-label="表示言語"/);
  assert.match(japanese, /id="session-search"[^>]+placeholder="タイトル・場所・モデルで検索"/);
  assert.match(japanese, /id="tc-model-search"[^>]+placeholder="モデル名で絞り込み"/);
  assert.match(japanese, />利用カレンダー</);
  assert.match(japanese, />最多月</);
  assert.equal([...japanese.matchAll(/<option value="auto">自動検出<\/option>/g)].length, 3);
  assert.match(japanese, /id="gpt-plan-badge">—</);
  assert.match(japanese, /const noOfficialQuota = '公式枠なし'/);
  assert.match(japanese, /data-detail-tab="tier-cost"/);
  assert.doesNotMatch(japanese, /3つの表|>Most active month<|>Activity Calendar</);
  assert.equal(localizeDashboardHtml(html, 'zh'), html);

  const markup = '<input title="筛选模型名称" placeholder="筛选模型名称..." data-placeholder="筛选模型名称...">';
  assert.equal(localizeDashboardHtml(markup, 'ja'),
    '<input title="モデル名で絞り込む" placeholder="モデル名で絞り込み" data-placeholder="筛选模型名称...">');
});

test('English dashboard translates captions and input labels and retains the language switcher', () => {
  const english = localizeDashboardHtml(html, 'en');
  const activityLabel = enUiTranslations['年度用量活跃度 (Activity Calendar)'];
  const languageLabel = enUiTranslations['言語 / 语言'];
  assert.ok(activityLabel);
  assert.ok(languageLabel);
  assert.ok(english.includes(activityLabel));
  assert.match(english, /5-hour rolling quota/i);
  assert.match(english, /7-day rolling quota/i);
  assert.ok(english.includes('5-hour rolling window (5H)'));
  assert.ok(english.includes('7-day cycle (7D)'));
  assert.doesNotMatch(english, /5Hourly|7Daily|API equivalent API/i);
  assert.match(english, /id="chart-metric-toggle"[^>]+aria-label="Daily metrics"/);
  assert.match(english, /data-tz="Asia\/Tokyo" class="active" aria-pressed="true"/);
  assert.ok(english.includes(`aria-label="${languageLabel}"`));
  assert.match(english, /id="session-search"[^>]+placeholder="[^"]+"/);
  assert.match(english, /id="tc-model-search"[^>]+placeholder="[^"]+"/);
  assert.doesNotMatch(english, /id="tc-model-search"[^>]+placeholder="筛选模型名称"/);

  const source = '<input title="筛选模型名称..." placeholder="筛选模型名称..." data-placeholder="筛选模型名称...">';
  const translated = enUiTranslations['筛选模型名称...'];
  assert.equal(localizeDashboardHtml(source, 'en'),
    `<input title="${translated}" placeholder="${translated}" data-placeholder="筛选模型名称...">`);

  const switcherStart = english.indexOf('<nav class="segmented language-switch"');
  const switcherEnd = english.indexOf('</nav>', switcherStart);
  assert.ok(switcherStart >= 0 && switcherEnd > switcherStart, 'language switcher exists');
  const switcher = english.slice(switcherStart, switcherEnd);
  assert.match(switcher, /href="\/?\?lang=en" lang="en" hreflang="en">English<\/a>/);
  assert.match(switcher, /href="\/?\?lang=ja" lang="ja" hreflang="ja">日本語<\/a>/);
  assert.match(switcher, /href="\/?\?lang=zh" lang="zh-CN" hreflang="zh-CN">中文<\/a>/);
  assert.match(english, /language-switch a\[hreflang="\$\{document\.documentElement\.lang\}"\]/);
  assert.match(english, /setAttribute\('aria-current', 'page'\)/);
});

test('Japanese translation preserves machine and user data while localizing presentation strings', () => {
  const payload = {
    ok: true,
    quotaStatus: {
      claude: { planName: 'Pro', quotaSourceLabel: '自动读取来源', status: 'official_live', used: 12.5, id: 'claude-5h' },
      gpt: { planId: 'unknown', planName: 'Unknown plan', planSource: 'auto', detectedPlanName: null, monthlyPriceUsd: null },
      antigravity: { planId: 'pro', planName: 'Google AI Pro', planSource: 'manual', detectedPlanName: 'Google AI Ultra' }
    },
    quotaResets: [{ resetSourceLabel: '自动读取来源', mode: 'in_cycle', resetAt: '2030-01-01T00:00:00Z', note: '用户输入的原文', title: 'Custom account' }],
    settings: { theme: 'voxel', preferredLanguage: 'ja', note: 'keep me' },
    accountName: '原样のアカウント'
  };
  const localized = localizeApiPayload(payload, 'ja');
  assert.notEqual(localized, payload);
  assert.notEqual(localized.quotaStatus.claude.quotaSourceLabel, payload.quotaStatus.claude.quotaSourceLabel);
  assert.deepEqual({ ...localized.quotaStatus.claude, quotaSourceLabel: payload.quotaStatus.claude.quotaSourceLabel }, payload.quotaStatus.claude);
  assert.deepEqual(localized.quotaStatus.gpt, { ...payload.quotaStatus.gpt, planName: 'プラン未検出' });
  assert.deepEqual(localized.quotaStatus.antigravity, payload.quotaStatus.antigravity);
  assert.equal(localized.quotaResets[0].resetSourceLabel, translateJapaneseStatus('自动读取来源'));
  assert.equal(localized.quotaResets[0].note, payload.quotaResets[0].note);
  assert.equal(localized.quotaResets[0].title, payload.quotaResets[0].title);
  assert.deepEqual(localized.settings, payload.settings);
  assert.equal(localized.accountName, payload.accountName);
  assert.equal(localizeApiPayload(payload, 'zh'), payload);
  assert.equal(translateJapaneseStatus('Missing platform'), 'プラットフォームを指定してください');
});

test('English API localization translates status fields and preserves user data', () => {
  const sourceLabels = {
    quotaSourceLabel: '离散 5h/7d 周期测算 · 按 message.id 去重',
    resetSourceLabel: '离散 5h/7d 周期测算 · brain/*/transcript.jsonl',
    reason: '未找到 ~/.codex/auth.json'
  };
  for (const source of Object.values(sourceLabels)) {
    assert.equal(typeof enStatusTranslations[source], 'string', `English status translation exists for ${source}`);
    assert.notEqual(enStatusTranslations[source], source, `${source} is localized`);
    assert.doesNotMatch(enStatusTranslations[source], /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/u);
  }

  const payload = {
    quotaStatus: {
      claude: {
        planName: 'Unknown plan',
        quotaSourceLabel: sourceLabels.quotaSourceLabel,
        reason: sourceLabels.reason,
        used: 12.5,
        id: 'claude-5h',
        customLabel: '用户填写的标签'
      }
    },
    quotaResets: [{
      resetSourceLabel: sourceLabels.resetSourceLabel,
      mode: 'in_cycle',
      resetAt: '2030-01-01T00:00:00Z',
      note: '用户输入的原文',
      title: 'Custom account',
      source: 'manual'
    }],
    settings: { theme: 'voxel', preferredLanguage: 'en', note: 'keep me' },
    accountName: '原样のアカウント'
  };
  const original = structuredClone(payload);
  const localized = localizeApiPayload(payload, 'en');
  assert.notEqual(localized, payload);
  assert.equal(localized.quotaStatus.claude.planName, enStatusTranslations['Unknown plan']);
  assert.equal(localized.quotaStatus.claude.planName, 'No plan detected');
  assert.equal(localized.quotaStatus.claude.quotaSourceLabel, enStatusTranslations[sourceLabels.quotaSourceLabel]);
  assert.equal(localized.quotaStatus.claude.reason, enStatusTranslations[sourceLabels.reason]);
  assert.equal(localized.quotaResets[0].resetSourceLabel, enStatusTranslations[sourceLabels.resetSourceLabel]);
  assert.deepEqual({
    ...localized.quotaStatus.claude,
    planName: payload.quotaStatus.claude.planName,
    quotaSourceLabel: payload.quotaStatus.claude.quotaSourceLabel,
    reason: payload.quotaStatus.claude.reason
  }, payload.quotaStatus.claude);
  assert.equal(localized.quotaResets[0].note, payload.quotaResets[0].note);
  assert.equal(localized.quotaResets[0].title, payload.quotaResets[0].title);
  assert.deepEqual(localized.settings, payload.settings);
  assert.equal(localized.accountName, payload.accountName);
  assert.deepEqual(payload, original);
  assert.equal(localizeApiPayload(payload, 'zh'), payload);
});

test('English localizes automatic resets and keeps template identifiers intact', () => {
  const note = '5H 窗口官方回血重置 (75% → 10%)';
  const payload = {
    quotaResets: [{ source: 'auto', note }, { source: 'manual', note }],
    quotaStatus: {
      claude: { resetSourceLabel: 'Claude Desktop 官方历史对齐' },
      gpt: { quotaSourceLabel: '已应用周内重置 (10:45:30 起算 · 保持原自然重置时间)' }
    },
    plansCatalog: { gpt: { plus: { name: 'ChatGPT Plus ($20/月)' } } },
    tierCostStats: { tiers: [{ label: '默认', tierLabel: '默认', key: 'default' }] }
  };
  const translated = localizeApiPayload(payload, 'en');
  assert.match(translated.quotaResets[0].note, /reset .*75% → 10%/);
  assert.equal(translated.quotaResets[1].note, note);
  assert.equal(translated.quotaStatus.claude.resetSourceLabel, 'Based on Claude Desktop quota history');
  assert.equal(translated.quotaStatus.gpt.quotaSourceLabel, 'Mid-cycle reset applied (10:45:30 onward · scheduled reset unchanged)');
  assert.equal(translated.plansCatalog.gpt.plus.name, 'ChatGPT Plus ($20/month)');
  assert.deepEqual(translated.tierCostStats.tiers[0], { label: 'Default', tierLabel: 'Default', key: 'default' });
  const script = '<script>const t = `${date}T00:00:00Z #id${i} ${width}px`;</script>';
  assert.equal(localizeDashboardHtml(script, 'en'), script);
});

test('Japanese reset history translates collector notes and preserves custom notes', () => {
  const cases = [
    ['7d', 'in_cycle', '自动检测到官方周内重置 (77.5% → 11%)，自然重置时间不变', '7日枠の途中で公式リセットを検出 (77.5% → 11%)、予定時刻は変更なし'],
    ['5h', 'in_cycle', '5H 窗口官方回血重置 (75% → 10%)', '5時間枠の公式リセットを検出 (75% → 10%)'],
    ['5h', 'recalculate', '5H 窗口官方重算重置时间 (11:14 → 13:18 UTC)', '5時間枠の公式リセット時刻の変更を検出 (11:14 → 13:18 UTC)'],
    ['7d', 'recalculate', '自动检测到官方重算重置时间 (12-02T11:14 → 12-08T13:18 UTC)', '7日枠の公式リセット時刻の変更を検出 (12-02T11:14 → 12-08T13:18 UTC)'],
    ['7d', 'recalculate', '自动检测到新周期重新锚定 (12-08T13:18 UTC)', '7日枠の新しいリセット予定時刻を検出 (12-08T13:18 UTC)']
  ];
  const events = cases.map(([window, mode, note]) => ({ window, mode, source: 'auto', note, prevUsedPct: 77.5 }));
  const expected = events.map((event, index) => ({ ...event, note: cases[index][3] }));
  const custom = [
    { ...events[0], source: 'manual' },
    { ...events[0], note: '用户输入的原文' },
    { ...events[0], note: events[0].note + ' · 补充说明' }
  ];
  const payload = { quotaResets: { gpt: { events: [...events, ...custom] } } };
  const original = structuredClone(payload);
  assert.deepEqual(localizeApiPayload(payload, 'ja').quotaResets.gpt.events, [...expected, ...custom]);
  assert.deepEqual(payload, original);
  assert.equal(localizeApiPayload(payload, 'zh'), payload);

  const statusCases = [
    ['已自动识别周内重置 (自 11:14:08 起重算消耗 · 原自然重置时间不变)', '週内リセットを検出。11:14:08から使用量を再集計（予定時刻は変更なし）'],
    ['已自动识别完全重置 (自 11:14:08 起重算新自然重置周期)', '利用枠の全面リセットを検出。11:14:08から新しい集計期間を開始'],
    ['检测到采样周内重置 (自 11:14:08 起算 · 原自然重置时间不变)', '使用量の記録から週内リセットを検出。11:14:08から再集計（予定時刻は変更なし）'],
    ['当前周期为重置后重新计算的自然周期', 'リセット後に再計算した集計期間']
  ];
  for (const [note, translated] of statusCases) {
    const resetInfo = { source: 'auto', note, lastEvent: events[0] };
    const payload = { quotaStatus: { gpt: { sevenDay: { resetInfo } } } };
    assert.deepEqual(localizeApiPayload(payload, 'ja').quotaStatus.gpt.sevenDay.resetInfo,
      { ...resetInfo, note: translated, lastEvent: expected[0] });
  }
});

test('HTTP responses select localized HTML and Japanese dynamic error messages', async t => {
  fs.mkdirSync(fixture, { recursive: true });
  fs.cpSync(path.join(root, 'src'), path.join(fixture, 'src'), { recursive: true });
  fs.cpSync(path.join(root, 'public'), path.join(fixture, 'public'), { recursive: true });
  const sessions = path.join(temp, '.codex', 'sessions');
  fs.mkdirSync(sessions, { recursive: true });
  const timestamps = ['2026-07-31T14:59:00Z', '2026-07-31T15:01:00Z'];
  const rollout = [
    { timestamp: timestamps[0], type: 'session_meta', payload: { id: 'midnight' } },
    ...timestamps.map(timestamp => ({
      timestamp, type: 'event_msg',
      payload: { type: 'token_count', info: { last_token_usage: { input_tokens: 10, output_tokens: 3 } } }
    }))
  ];
  fs.writeFileSync(path.join(sessions, 'midnight.jsonl'), rollout.map(record => JSON.stringify(record)).join('\n') + '\n');
  const fixtureNow = Date.parse('2026-07-31T15:02:00Z');
  const bootstrap = path.join(temp, 'bootstrap.mjs');
  fs.writeFileSync(bootstrap, `import os from 'node:os';\nimport { syncBuiltinESMExports } from 'node:module';\nos.homedir = () => ${JSON.stringify(temp)};\nsyncBuiltinESMExports();\nglobalThis.fetch = async () => { throw new Error('network disabled by isolated test'); };\nimport http from 'node:http';\nconst listen = http.Server.prototype.listen;\nhttp.Server.prototype.listen = function (...args) { this.once('listening', () => console.log('TEST_ADDRESS=' + this.address().port)); return listen.apply(this, args); };\n`);
  fs.appendFileSync(bootstrap, `Date.now = () => ${fixtureNow};\n`);
  child = spawn(process.execPath, ['--import', bootstrap, path.join(fixture, 'src/server.mjs')], {
    cwd: fixture,
    env: { ...process.env, PORT: '0' },
    stdio: ['ignore', 'pipe', 'pipe']
  });
  child.stdout.setEncoding('utf8');
  child.stderr.setEncoding('utf8');
  child.stdout.on('data', chunk => { serverOutput += chunk; const match = serverOutput.match(/TEST_ADDRESS=(\d+)/); if (match) baseUrl = `http://127.0.0.1:${match[1]}`; });
  child.stderr.on('data', chunk => { serverOutput += chunk; });
  const deadline = Date.now() + 10000;
  while (!baseUrl && Date.now() < deadline && child.exitCode === null) await new Promise(resolve => setTimeout(resolve, 25));
  assert.ok(baseUrl, `temporary server did not start: ${serverOutput}`);

  const request = (url, init = {}) => fetch(url, { ...init, signal: AbortSignal.timeout(10000) });
  const defaultEnglish = await request(`${baseUrl}/`, { headers: { 'Accept-Language': 'ja-JP,ja;q=0.9' } });
  const defaultEnglishHtml = await defaultEnglish.text();
  assert.equal(defaultEnglish.status, 200);
  assert.equal(defaultEnglish.headers.get('content-language'), 'en');
  assert.match(defaultEnglish.headers.get('vary') || '', /Accept-Language/i);
  assert.match(defaultEnglishHtml, /<html lang="en">/);
  assert.ok(defaultEnglishHtml.includes(enUiTranslations['年度用量活跃度 (Activity Calendar)']));

  const en = await request(`${baseUrl}/?lang=en`, { headers: { 'Accept-Language': 'ja-JP' } });
  const enHtml = await en.text();
  assert.equal(en.headers.get('content-language'), 'en');
  assert.match(enHtml, /<html lang="en">/);
  assert.ok(enHtml.includes('href="/?lang=en" lang="en" hreflang="en"'));

  const ja = await request(`${baseUrl}/?lang=ja`);
  const jaHtml = await ja.text();
  assert.equal(ja.status, 200);
  assert.equal(ja.headers.get('content-language'), 'ja');
  assert.match(ja.headers.get('vary') || '', /Accept-Language/i);
  assert.match(jaHtml, /<html lang="ja">/);
  assert.match(jaHtml, /<title>AI 使用量 · Usage Dashboard<\/title>/);
  assert.match(jaHtml, /日本語/);
  assert.match(jaHtml, /稼働/);
  assert.match(jaHtml, /使用量/);
  assert.match(jaHtml, /時間帯別の利用状況 \(<span id="hourly-tz-label">日本標準時 UTC\+9<\/span>\)/);
  assert.match(jaHtml, /data-tz="Asia\/Tokyo" class="active" aria-pressed="true"/);
  assert.match(jaHtml, /data-tz="Asia\/Shanghai" aria-pressed="false"/);
  assert.match(jaHtml, /quota-reset-dialog/);
  assert.match(jaHtml, /id="card-quota-claude"/);

  const zh = await request(`${baseUrl}/?lang=zh`);
  const zhHtml = await zh.text();
  assert.equal(zh.headers.get('content-language'), 'zh-CN');
  assert.match(zhHtml, /<html lang="zh-CN">/);
  assert.match(zhHtml, /语言/);
  assert.match(zhHtml, /<title>AI 消耗 · Usage Dashboard<\/title>/);
  assert.match(zhHtml, /id="hourly-tz-label">东八区 UTC\+8</);
  assert.match(zhHtml, /data-tz="Asia\/Shanghai" class="active" aria-pressed="true"/);
  assert.doesNotMatch(zhHtml, /AI利用状況/);

  const explicitJa = await request(`${baseUrl}/?lang=ja`, { headers: { 'Accept-Language': 'en-US' } });
  assert.equal(explicitJa.headers.get('content-language'), 'ja');
  assert.match(explicitJa.headers.get('vary') || '', /Accept-Language/i);

  const apiError = await request(`${baseUrl}/api/live-quota?lang=ja`, {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({})
  });
  const errorBody = await apiError.json();
  assert.equal(apiError.status, 400);
  assert.equal(apiError.headers.get('content-language'), 'ja');
  assert.match(apiError.headers.get('vary') || '', /Accept-Language/i);
  assert.equal(errorBody.error, 'プラットフォームを指定してください');

  const snapshotResponse = await request(`${baseUrl}/api/snapshot?lang=ja&days=1`);
  const snapshot = await snapshotResponse.json();
  assert.equal(snapshotResponse.status, 200);
  assert.equal(snapshotResponse.headers.get('content-language'), 'ja');
  assert.match(snapshotResponse.headers.get('vary') || '', /Accept-Language/i);
  assert.ok(snapshot.quotaStatus?.antigravity);
  assert.ok(snapshot.quotaStatus?.gpt);
  assert.ok(snapshot.quotaStatus?.claude);
  assert.equal(snapshot.quotaStatus.antigravity.quotaSourceLabel, '5時間・7日周期の推計（brain/*/transcript.jsonl）');
  assert.equal(snapshot.quotaStatus.gpt.quotaSourceLabel, 'Codex のローカルログから5時間・7日の利用枠を推計');
  assert.equal(snapshot.quotaStatus.claude.quotaSourceLabel, '5時間・7日周期の推計（message.idで重複排除）');
  assert.equal(snapshot.quotaSyncDiagnostics.antigravity.reason, '実行中のAntigravity LanguageServerが見つかりません（Antigravityが起動しているか確認してください）');
  assert.equal(snapshot.quotaSyncDiagnostics.gpt.reason, '~/.codex/auth.json が見つかりません');
  assert.equal(snapshot.quotaSyncDiagnostics.claude.reason, '~/.claude/.credentials.json が見つからないため、Claude公式OAuthに接続できません');
  assert.equal(typeof snapshot.generatedAt, 'string');
  assert.equal(typeof snapshot.totals.combined.costUsd, 'number');
  assert.ok(Array.isArray(snapshot.recentSessions));
  assert.equal(snapshot.timezone, 'Asia/Shanghai');

  const englishSnapshotResponse = await request(`${baseUrl}/api/snapshot?lang=en&days=1`);
  const englishSnapshot = await englishSnapshotResponse.json();
  assert.equal(englishSnapshotResponse.status, 200);
  assert.equal(englishSnapshotResponse.headers.get('content-language'), 'en');
  assert.match(englishSnapshotResponse.headers.get('vary') || '', /Accept-Language/i);
  assert.equal(englishSnapshot.quotaStatus.antigravity.quotaSourceLabel,
    enStatusTranslations['离散 5h/7d 周期测算 · brain/*/transcript.jsonl']);
  assert.equal(englishSnapshot.quotaStatus.gpt.quotaSourceLabel,
    enStatusTranslations['离散 5h/7d 周期测算 · Codex 本地日志']);
  assert.equal(englishSnapshot.quotaStatus.claude.quotaSourceLabel,
    enStatusTranslations['离散 5h/7d 周期测算 · 按 message.id 去重']);

  await t.test('snapshots group the same turns into the requested local dates and hours', async () => {
    const readSnapshot = async (tz, days = 'all', lang = 'zh') => {
      const query = new URLSearchParams({ lang, tz, days });
      const response = await request(`${baseUrl}/api/snapshot?${query}`);
      assert.equal(response.status, 200);
      return response.json();
    };
    const dailyTurns = series => series.map(day => [day.date, day.gptTurns]);
    const hourlyTurns = data => data.hourlyCounts.filter(hour => hour.gptTurns > 0)
      .map(hour => [hour.hour, hour.gptTurns]);
    const [jst, shanghai, eastern] = await Promise.all([
      readSnapshot('Asia/Tokyo', 'all', 'ja'),
      readSnapshot('Asia/Shanghai'),
      readSnapshot('America/New_York')
    ]);

    assert.equal(jst.timezone, 'Asia/Tokyo');
    assert.equal(jst.timezoneLabel, '日本標準時 (JST)');
    assert.deepEqual(hourlyTurns(jst), [[0, 1], [23, 1]]);
    assert.deepEqual(dailyTurns(jst.dailySeries), [['2026-07-31', 1], ['2026-08-01', 1]]);
    assert.deepEqual(dailyTurns(jst.annualDailySeries), dailyTurns(jst.dailySeries));
    assert.equal(jst.todayStats.date, '2026-08-01');
    assert.equal(jst.todayStats.gpt.turns, 1);

    assert.equal(shanghai.timezone, 'Asia/Shanghai');
    assert.deepEqual(hourlyTurns(shanghai), [[22, 1], [23, 1]]);
    assert.deepEqual(dailyTurns(shanghai.dailySeries), [['2026-07-31', 2]]);
    assert.equal(shanghai.todayStats.gpt.turns, 2);

    assert.equal(eastern.timezone, 'America/New_York');
    assert.deepEqual(hourlyTurns(eastern), [[10, 1], [11, 1]]);
    assert.deepEqual(dailyTurns(eastern.dailySeries), [['2026-07-31', 2]]);

    const today = await readSnapshot('JST', 'today', 'ja');
    assert.equal(today.timezone, 'Asia/Tokyo');
    assert.equal(today.totals.gpt.turns, 1);
    assert.deepEqual(hourlyTurns(today), [[0, 1]]);
    assert.deepEqual(dailyTurns(today.dailySeries), [['2026-08-01', 1]]);
  });
});

async function waitForChildExit(process, timeoutMs) {
  if (process.exitCode !== null || process.signalCode !== null) return true;
  return Promise.race([
    once(process, 'exit').then(() => true),
    new Promise(resolve => setTimeout(() => resolve(false), timeoutMs))
  ]);
}

function spawnSyncNodeCheck(file) {
  return spawnSync(process.execPath, ['--check', file], { encoding: 'utf8' });
}
