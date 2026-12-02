import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import { syncBuiltinESMExports } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import test from 'node:test';
import { SUBSCRIPTION_PLANS } from '../src/pricing.mjs';
import { codexWindowKey, normalizeCodexLiveQuota, parseWhamWindows, resolveQuotaPlan } from '../src/quota.mjs';

const HOUR = 3_600_000;
const DAY = 24 * HOUR;
const iso = ms => new Date(ms).toISOString();
const epoch = ms => Math.floor(ms / 1000);
const shortSeconds = 18_000;
const weeklySeconds = 604_800;

test('WHAM classifies by duration in either order and distinguishes missing metadata from an absent window', () => {
  const now = Date.now();
  const short = { limit_window_seconds: shortSeconds, used_percent: 37, reset_after_seconds: 60 };
  const week = { limit_window_seconds: weeklySeconds, used_percent: 5, reset_at: epoch(now + 6 * DAY) };
  const weeklyOnly = parseWhamWindows({ primary_window: week, secondary_window: null }, now);
  assert.equal(weeklyOnly.fiveHour, null);
  assert.equal(weeklyOnly.fiveHourAvailable, false);
  assert.equal(weeklyOnly.sevenDay.usedPercentage, 5);
  assert.equal(weeklyOnly.sevenDay.resetsAt, iso(epoch(now + 6 * DAY) * 1000));

  for (const [primary_window, secondary_window] of [[short, week], [week, short]]) {
    const parsed = parseWhamWindows({ primary_window, secondary_window }, now);
    assert.equal(parsed.fiveHour.usedPercentage, 37);
    assert.equal(parsed.fiveHour.resetsAt, iso(now + 60_000));
    assert.equal(parsed.sevenDay.usedPercentage, 5);
  }

  assert.equal(codexWindowKey(86400), 'fiveHour');
  assert.equal(codexWindowKey(86401), 'sevenDay');
  for (const duration of [null, undefined, 0, -1, '', true, Infinity, 'invalid', 1e30]) {
    assert.equal(codexWindowKey(duration), null);
    const parsed = parseWhamWindows({ primary_window: { ...short, limit_window_seconds: duration }, secondary_window: week }, now);
    assert.equal(parsed.fiveHourAvailable, null);
    assert.equal(parsed.sevenDay.usedPercentage, 5);
  }
  assert.equal(parseWhamWindows({ primary_window: { ...week, reset_at: 1e30 } }, now).sevenDay.resetsAt, null);
  assert.equal(parseWhamWindows({ allowed: true }, now).fiveHourAvailable, null);
  assert.equal(parseWhamWindows({ secondary_window: null }, now).fiveHourAvailable, null);
});

test('legacy cache moves windows, resolves conflicts by observation time, and keeps live data fields', () => {
  const now = Date.now();
  const week = { windowSeconds: weeklySeconds, usedPercentage: 5, resetsAt: iso(now + 6 * DAY), asOf: iso(now) };
  const short = { windowSeconds: shortSeconds, usedPercentage: 62, resetsAt: iso(now + HOUR), asOf: iso(now) };
  const legacy = { source: 'codex_wham_api', fiveHour: week, sevenDay: short, allowed: true };
  const normalized = normalizeCodexLiveQuota(legacy);
  assert.equal(normalized.fiveHour.usedPercentage, 62);
  assert.equal(normalized.sevenDay.usedPercentage, 5);
  assert.equal(normalized.allowed, true);

  const duplicate = normalizeCodexLiveQuota({ ...legacy, sevenDay: { ...week, usedPercentage: 99, asOf: iso(now - HOUR) } });
  assert.equal(duplicate.sevenDay.usedPercentage, 5);
  assert.equal(duplicate.fiveHourAvailable, false);

  const mixed = normalizeCodexLiveQuota({ ...legacy, syncedAt: iso(now), sevenDay: { ...short, asOf: iso(now - HOUR) } });
  assert.equal(mixed.fiveHour, null);
  assert.equal(mixed.fiveHourAvailable, false);
  assert.equal(mixed.sevenDay.usedPercentage, 5);

  const partial = normalizeCodexLiveQuota({ ...legacy, fiveHour: { ...week, windowSeconds: 0 } });
  assert.equal(partial.sevenDayAvailable, null);
  assert.deepEqual(normalizeCodexLiveQuota(partial), partial);
  assert.equal(normalizeCodexLiveQuota({ source: 'codex_wham_api', sevenDay: null }).fiveHourAvailable, null);
  assert.equal(normalizeCodexLiveQuota({ fiveHour: { usedPercentage: 8 } }).fiveHour.windowSeconds, shortSeconds);
});

test('official plans take precedence and prices require a catalog match or explicit selection', () => {
  const plans = SUBSCRIPTION_PLANS;
  for (const planType of ['plus', 'team', 'pro']) {
    const plan = resolveQuotaPlan('gpt', plans.gpt, 'auto', { planType }, { planType: 'plus' });
    assert.equal(plan.planId, planType);
    assert.equal(plan.monthlyPriceUsd, plans.gpt[planType].monthlyPriceUsd);
    assert.equal(plan.detectedPlanName.includes('$'), false);
  }
  for (const planType of ['sci', 'business', 'enterprise', 'edu', 'go', 'free']) {
    const plan = resolveQuotaPlan('gpt', plans.gpt, 'auto', { planType }, { planType: 'plus' });
    assert.equal(plan.planId, planType);
    assert.equal(plan.planName.startsWith('ChatGPT '), true);
    assert.equal(plan.monthlyPriceUsd, null);
    assert.equal(plan.fiveHourBudgetUsd, undefined);
  }
  assert.equal(resolveQuotaPlan('gpt', plans.gpt, 'auto', { planType: '<invalid>' }, { planType: 'team' }).planId, 'team');
  assert.equal(resolveQuotaPlan('gpt', plans.gpt, 'auto', {}, {}).detectedPlanName, null);
  const manual = resolveQuotaPlan('gpt', plans.gpt, 'plus', { planType: 'sci' }, null);
  assert.equal(manual.planSource, 'manual');
  assert.equal(manual.monthlyPriceUsd, 20);
  assert.equal(manual.detectedPlanName, 'ChatGPT SCI');

  assert.equal(resolveQuotaPlan('claude', plans.claude, 'auto', null, { organizationType: 'claude_team' }).planId, 'team');
  assert.equal(resolveQuotaPlan('claude', plans.claude, 'auto', null, {
    organizationType: 'claude_max', rateLimitTier: 'default_claude_max_20x'
  }).planId, 'max20x');
  assert.equal(resolveQuotaPlan('claude', plans.claude, 'auto', { subscriptionType: 'max' }, null).monthlyPriceUsd, null);
  assert.equal(resolveQuotaPlan('claude', plans.claude, 'auto', { subscriptionType: 'max' }, {
    organizationType: 'claude_max', rateLimitTier: 'default_claude_max_5x'
  }).planId, 'max5x');

  const tier = { userTierId: 'g1-ultra-lite-tier', userTierName: 'Google AI Ultra' };
  assert.equal(resolveQuotaPlan('antigravity', plans.antigravity, 'auto', tier).planId, 'ultra5x');
  assert.equal(resolveQuotaPlan('antigravity', plans.antigravity, 'ultra', tier).planId, 'ultra');
  assert.equal(resolveQuotaPlan('antigravity', plans.antigravity, 'auto', { userTierName: 'Google AI Ultra 20x' }).monthlyPriceUsd, 250);
  assert.equal(resolveQuotaPlan('antigravity', plans.antigravity, 'auto', { userTierName: 'Google AI Ultra' }).monthlyPriceUsd, null);
  assert.equal(resolveQuotaPlan('antigravity', plans.antigravity, 'auto', { userTierId: 'ultra' }).monthlyPriceUsd, null);
});

test('collector settings, official data, legacy state, rollout history and manual reset agree', async t => {
  const temp = await fs.mkdtemp(path.join(os.tmpdir(), 'usage-quota-test-'));
  const fixtureHome = path.join(temp, 'fixture-home');
  const originalHome = os.homedir;
  const originalFetch = globalThis.fetch;
  t.after(async () => {
    os.homedir = originalHome;
    syncBuiltinESMExports();
    globalThis.fetch = originalFetch;
    await fs.rm(temp, { recursive: true, force: true });
  });
  os.homedir = () => fixtureHome;
  syncBuiltinESMExports();

  const appSources = new URL('../src/', import.meta.url);
  await fs.mkdir(path.join(temp, 'src'));
  for (const name of ['collector.mjs', 'model-registry.mjs', 'pricing.mjs', 'quota.mjs']) {
    await fs.copyFile(new URL(name, appSources), path.join(temp, 'src', name));
  }
  const collector = await import(pathToFileURL(path.join(temp, 'src', 'collector.mjs')));

  async function write(relative, value) {
    const file = path.join(temp, relative);
    await fs.mkdir(path.dirname(file), { recursive: true });
    await fs.writeFile(file, typeof value === 'string' ? value : JSON.stringify(value));
  }
  function snapshot() {
    return collector.getDashboardSnapshot({ days: 'all', force: true, tz: 'UTC' });
  }

  const now = Date.now();
  const resetShort = iso(epoch(now + 3 * HOUR) * 1000);
  const resetWeekly = iso(epoch(now + 6 * DAY + 21 * HOUR) * 1000);
  const whamShort = { limit_window_seconds: shortSeconds, used_percent: 37, reset_at: epoch(Date.parse(resetShort)) };
  const whamWeek = { limit_window_seconds: weeklySeconds, used_percent: 5, reset_at: epoch(Date.parse(resetWeekly)) };
  let wham = null;
  let agyUserStatus = { userTier: { id: 'g1-pro-tier', name: 'Google AI Pro' } };
  globalThis.fetch = async input => {
    const url = new URL(input);
    if (url.hostname === 'chatgpt.com' && wham) return Response.json(wham);
    if (url.hostname === 'api.anthropic.com') return Response.json({ seven_day: { utilization: 31, resets_at: resetWeekly } });
    if (url.port === '64219' && url.pathname.endsWith('/GetUserStatus')) {
      return Response.json({ userStatus: agyUserStatus });
    }
    if (url.port === '64219') return Response.json({
      response: { groups: [{
        displayName: 'Gemini Models',
        buckets: [{ window: '5h', remainingFraction: 0.82, resetTime: resetShort }]
      }] }
    });
    return new Response(null, { status: 503 });
  };
  const claims = Buffer.from(JSON.stringify({ 'https://api.openai.com/auth': { chatgpt_plan_type: 'team' } })).toString('base64url');
  await write('fixture-home/.codex/auth.json', { tokens: { access_token: 'fixture', id_token: ['fixture', claims, 'fixture'].join('.') } });
  await write('fixture-home/.claude.json', { oauthAccount: { organizationType: 'claude_pro' } });
  await write('fixture-home/.claude/.credentials.json', {
    claudeAiOauth: { accessToken: 'fixture', subscriptionType: 'max', rateLimitTier: 'default_claude_max_5x' }
  });
  await write('fixture-home/.gemini/antigravity/daemon/hub_64219.json', { httpPort: 64219, csrfToken: 'fixture' });

  async function seedRollout(name, time, limits) {
    const records = [
      { timestamp: iso(time), type: 'session_meta', payload: { id: name, model: 'gpt-6.2-sol' } },
      ...limits.map((rate_limits, i) => ({
        timestamp: iso(time + i * 1000), type: 'event_msg',
        payload: { type: 'token_count', rate_limits, info: { last_token_usage: { input_tokens: 3_000_000, output_tokens: 200 } } }
      }))
    ];
    await write(`fixture-home/.codex/sessions/${name}.jsonl`, records.map(record => JSON.stringify(record)).join('\n') + '\n');
  }
  const rolloutShort = { window_minutes: 300, used_percent: 42, resets_at: epoch(Date.parse(resetShort)) };
  const rolloutWeek = { window_minutes: 10080, used_percent: 11, resets_at: epoch(Date.parse(resetWeekly)) };
  const previousReset = now - DAY;
  await seedRollout('current', now - 110 * 60_000, [
    { primary: rolloutShort, secondary: rolloutWeek },
    { primary: rolloutWeek, secondary: { ...rolloutShort, used_percent: 43 } },
    { primary: { ...rolloutShort, used_percent: 100, window_minutes: null }, secondary: null },
    { limit_id: 'premium', primary: { ...rolloutShort, used_percent: 99 } }
  ]);
  await seedRollout('previous', now - 2 * DAY, [
    { primary: { ...rolloutWeek, used_percent: 18, resets_at: epoch(previousReset) } }
  ]);

  await t.test('migrates ambiguous defaults and preserves other legacy choices and custom budgets', async () => {
    assert.equal(collector.loadUserSettings().gptPlan, 'auto');
    await write('data/settings.json', {
      gptPlan: 'plus', claudePlan: 'team', antigravityPlan: 'ultra5x', customGpt5hUsd: 87, timezone: 'America/New_York'
    });
    const settings = collector.loadUserSettings();
    assert.equal(settings.gptPlan, 'auto');
    assert.equal(settings.antigravityPlan, 'auto');
    assert.equal(settings.claudePlan, 'team');
    assert.equal(settings.customGpt5hUsd, 87);
    const saved = collector.saveUserSettings({ gptPlan: 'plus', claudePlan: 'pro', antigravityPlan: 'ultra5x' });
    assert.deepEqual(collector.loadUserSettings(), saved);
    assert.equal(saved.gptPlan, 'plus');
    assert.equal(saved.antigravityPlan, 'ultra5x');
    assert.equal(saved.claudePlan, 'pro');
    assert.equal(saved.timezone, 'America/New_York');
    collector.saveUserSettings({ gptPlan: 'auto', claudePlan: 'auto', antigravityPlan: 'auto', customGpt5hUsd: null });
  });

  await t.test('normalizes legacy live data and keeps malformed weekly history out of snapshots and reset diagnostics', async () => {
    await write('data/live_quota.json', {
      gpt: {
        source: 'codex_wham_api', planType: 'sci', allowed: true, updatedAt: iso(now),
        fiveHour: { windowSeconds: weeklySeconds, usedPercentage: 5, resetsAt: resetWeekly }, sevenDay: null
      },
      extraField: { present: true }
    });
    const oldShort = {
      source: 'codex_wham_api', windowMs: 5 * HOUR, usedPercentage: 64,
      cycleStartAt: iso(now - 2 * DAY - 5 * HOUR), resetsAt: iso(now - 2 * DAY), asOf: iso(now - 2 * DAY - HOUR)
    };
    const oldWeekly = {
      source: 'codex_wham_api', windowMs: 7 * DAY, usedPercentage: 22,
      cycleStartAt: iso(now - 16 * DAY), resetsAt: iso(now - 9 * DAY), asOf: iso(now - 10 * DAY)
    };
    await write('data/quota_history.json', { gpt: [oldShort, oldWeekly], extraField: { present: true } });
    await write('data/quota_resets.json', { pools: { gpt: {
      observed: oldShort, lastAnchorResetsAt: oldShort.resetsAt,
      fiveHourObserved: { usedPercentage: 5, resetsAt: resetWeekly, asOf: iso(now), source: 'codex_wham_api' }
    } } });

    const live = collector.loadLiveQuota();
    assert.equal(live.gpt.sevenDay.usedPercentage, 5);
    assert.equal(live.gpt.fiveHour, null);
    assert.equal(live.gpt.fiveHourAvailable, false);
    assert.equal(live.extraField.present, true);
    assert.equal(collector.getQuotaResetsState().gpt.observed, null);
    assert.equal(collector.getQuotaResetsState().gpt.fiveHourObserved, null);

    const payload = await snapshot();
    const { gpt } = payload.quotaStatus;
    assert.equal(gpt.sevenDay.resetsAt, resetWeekly);
    assert.equal(gpt.fiveHour.resetsAt, null);
    assert.equal(gpt.sevenDay.weeklyHistory.cycles.some(cycle => cycle.usedPercentage === 64), false);
    assert.equal(gpt.sevenDay.weeklyHistory.cycles.some(cycle => cycle.usedPercentage === 22), true);
    const history = collector.loadQuotaHistory();
    assert.equal(history.gpt.some(row => row.resetsAt === resetWeekly), true);
    assert.equal(history.gptShortTerm.length, 1);
    assert.equal(history.gptShortTerm[0].usedPercentage, 64);
    assert.equal(history.extraField.present, true);
  });

  await t.test('projects a WHAM weekly-only plan and preserves real usage without a synthetic price', async () => {
    wham = { plan_type: 'sci', rate_limit: { allowed: false, primary_window: whamWeek, secondary_window: null } };
    const { gpt, claude, antigravity } = (await snapshot()).quotaStatus;
    assert.equal(gpt.planId, 'sci');
    assert.equal(gpt.planName, 'ChatGPT SCI');
    assert.equal(gpt.planSource, 'auto');
    assert.equal(gpt.monthlyPriceUsd, null);
    assert.equal(gpt.fiveHourBudgetUsd, null);
    assert.equal(gpt.sevenDayBudgetUsd, null);
    assert.ok(gpt.sevenDay.costUsd > 2);
    assert.equal(gpt.thirtyDay.roiMultiplier, null);
    assert.equal(gpt.thirtyDay.roiPercentage, null);
    assert.equal(gpt.fiveHour.available, false);
    assert.equal(gpt.fiveHour.usedPercentage, null);
    assert.equal(gpt.fiveHour.remainingPercentage, null);
    assert.equal(gpt.fiveHour.resetsAt, null);
    assert.equal(gpt.sevenDay.usedPercentage, 5);
    assert.equal(gpt.sevenDay.resetsAt, resetWeekly);
    assert.equal(gpt.sevenDay.dailyBreakdown.totalFiveHourWindowsCount, null);
    assert.equal(gpt.sevenDay.dailyBreakdown.fiveHourToWeeklyRatio, null);
    assert.equal(gpt.sevenDay.weeklyHistory.totalFiveHourWindows, null);
    assert.ok(gpt.sevenDay.weeklyHistory.cycles.every(cycle => cycle.budgetUsd === null));
    assert.equal(claude.planId, 'max5x');
    assert.equal(antigravity.planId, 'pro');
    assert.equal(collector.getQuotaResetsState().gpt.fiveHourObserved, null);

    collector.saveLiveQuota('gpt', {
      source: 'codex_wham_api', syncedAt: iso(now - DAY), planType: 'plus',
      fiveHour: { windowSeconds: shortSeconds, usedPercentage: 77, resetsAt: resetShort }
    });
    assert.equal(collector.loadLiveQuota().gpt.planType, 'sci');
    collector.saveLiveQuota('gpt', { source: 'hook', fiveHour: { usedPercentage: 88, resetsAt: resetShort } });
    assert.equal(collector.loadLiveQuota().gpt.fiveHourAvailable, false);

    wham = { plan_type: 'sci' };
    assert.equal((await snapshot()).quotaStatus.gpt.fiveHour.available, false);
    wham = { plan_type: 'sci', rate_limit: { primary_window: whamWeek, secondary_window: null } };
  });

  await t.test('prefers the WHAM weekly reset and retains an automatic segment in the same cycle', async t => {
    await snapshot();
    const original = collector.loadQuotaResets();
    t.after(() => write('data/quota_resets.json', original));
    const resetAt = iso(now - HOUR);

    for (const [mode, naturalResetsAt, retained] of [
      ['recalculate', iso(now + 2 * DAY), false],
      ['in_cycle', resetWeekly, true]
    ]) {
      const activeOverride = { mode, source: 'auto', resetAt, cycleStartAt: resetAt, naturalResetsAt, windowMs: 7 * DAY };
      await write('data/quota_resets.json', { pools: { ...original.pools, gpt: {
        ...original.pools.gpt, activeOverride, lastAnchorResetsAt: naturalResetsAt
      } } });

      assert.equal(collector.getQuotaResetsState().gpt.activeOverride?.mode ?? null, retained ? mode : null);
      const { quotaStatus, quotaResets } = await snapshot();
      const weekly = quotaStatus.gpt.sevenDay;
      assert.equal(weekly.resetsAt, resetWeekly);
      assert.equal(weekly.usedPercentage, 5);
      assert.equal(weekly.resetInfo.hasActiveOverride, retained);
      if (retained) assert.equal(weekly.cycleStartAt, resetAt);
      assert.equal(quotaResets.gpt.activeOverride?.mode ?? null, retained ? mode : null);
      assert.equal(quotaResets.gpt.lastAnchorResetsAt, retained ? resetWeekly : null);
      assert.equal(collector.loadQuotaResets().pools.gpt.lastAnchorResetsAt, retained ? resetWeekly : null);
    }
  });

  await t.test('restores auto after manual selection and exposes short budgets only when the window exists', async () => {
    wham = { plan_type: 'plus', rate_limit: { primary_window: whamWeek, secondary_window: null } };
    let quota = (await snapshot()).quotaStatus.gpt;
    assert.equal(quota.planId, 'plus');
    assert.equal(quota.planSource, 'auto');
    assert.equal(quota.fiveHour.available, false);
    assert.equal(quota.fiveHourBudgetUsd, null);

    wham = { ...wham, plan_type: 'sci' };
    collector.saveUserSettings({ gptPlan: 'plus' });
    quota = (await snapshot()).quotaStatus.gpt;
    assert.equal(quota.planSource, 'manual');
    assert.equal(quota.detectedPlanName, 'ChatGPT SCI');
    assert.equal(quota.monthlyPriceUsd, 20);
    assert.ok(quota.thirtyDay.roiMultiplier > 0);
    collector.saveUserSettings({ gptPlan: 'auto', customGpt5hUsd: 73 });
    quota = (await snapshot()).quotaStatus.gpt;
    assert.equal(quota.planSource, 'auto');
    assert.equal(quota.fiveHour.available, false);
    assert.equal(quota.fiveHourBudgetUsd, null);
    assert.equal(collector.loadUserSettings().customGpt5hUsd, 73);
    assert.equal(quota.sevenDayBudgetUsd, null);
    assert.equal(quota.thirtyDay.roiMultiplier, null);

    for (const [primary_window, secondary_window] of [[whamShort, whamWeek], [whamWeek, whamShort]]) {
      wham = { plan_type: 'pro', rate_limit: { allowed: true, primary_window, secondary_window } };
      quota = (await snapshot()).quotaStatus.gpt;
      assert.equal(quota.planId, 'pro');
      assert.equal(quota.fiveHourBudgetUsd, 73);
      assert.equal(quota.fiveHour.usedPercentage, 37);
      assert.equal(quota.sevenDay.usedPercentage, 5);
      assert.equal(quota.fiveHour.resetsAt, resetShort);
      assert.equal(quota.sevenDay.resetsAt, resetWeekly);
    }
    collector.saveUserSettings({ customGpt5hUsd: null });
  });

  await t.test('uses window lengths in cached rollout data and preserves a WHAM plan without rate-limit metadata', async () => {
    wham = { plan_type: 'enterprise' };
    let quota = (await snapshot()).quotaStatus.gpt;
    assert.equal(quota.planId, 'enterprise');
    assert.equal(quota.monthlyPriceUsd, null);
    assert.equal(quota.fiveHour.usedPercentage, 43);
    assert.equal(quota.sevenDay.usedPercentage, 11);
    assert.equal(quota.sevenDay.weeklyHistory.cycles.some(cycle => cycle.usedPercentage === 18), true);

    wham = { rate_limit: { primary_window: whamWeek, secondary_window: null } };
    quota = (await snapshot()).quotaStatus.gpt;
    assert.equal(quota.planId, 'team');
    assert.equal(quota.monthlyPriceUsd, 30);
    assert.equal(quota.sevenDay.usedPercentage, 5);
  });

  await t.test('manual reset calculates no weekly percentage from an unknown reference budget', async () => {
    wham = { plan_type: 'sci', rate_limit: { primary_window: whamWeek, secondary_window: null } };
    await snapshot();
    const reset = await collector.triggerManualQuotaReset({ pool: 'gpt', mode: 'in_cycle', resetAt: iso(now - 90 * 60_000) });
    assert.equal(reset.ok, true);
    assert.equal(reset.resetEvent.prevUsedPct, null);
    assert.ok(reset.resetEvent.prevCostUsd > 0);
    assert.equal(reset.sevenDay.usedPercentage, null);
    assert.equal(reset.sevenDay.remainingPercentage, null);
    assert.equal(collector.revertManualQuotaReset({ pool: 'gpt' }).reverted, true);
  });

  await t.test('unknown Claude and Antigravity plans retain official values and use no default budgets', async () => {
    await write('fixture-home/.claude/.credentials.json', {
      claudeAiOauth: { accessToken: 'fixture', subscriptionType: 'enterprise', rateLimitTier: 'default_claude_enterprise' }
    });
    agyUserStatus = { planStatus: { planInfo: { name: 'Google AI Ultra' } } };
    const { claude, antigravity } = (await snapshot()).quotaStatus;
    assert.equal(claude.planName, 'Claude Enterprise');
    assert.equal(claude.sevenDay.usedPercentage, 31);
    assert.equal(claude.monthlyPriceUsd, null);
    assert.equal(claude.sevenDayBudgetUsd, null);
    assert.equal(claude.thirtyDay.roiMultiplier, null);
    assert.equal(antigravity.planName, 'Google AI Ultra');
    assert.equal(antigravity.fiveHour.usedPercentage, 18);
    assert.equal(antigravity.monthlyPriceUsd, null);
    assert.equal(antigravity.fiveHourBudgetUsd, null);
    assert.equal(antigravity.thirdParty.fiveHourBudgetUsd, null);
    assert.equal(antigravity.thirdParty.sevenDayBudgetUsd, null);
    assert.equal(antigravity.thirtyDay.roiMultiplier, null);
  });

  await t.test('an expired manual override with recorded cost and no reference price archives an unknown percentage', async () => {
    wham = null;
    await fs.rm(path.join(temp, 'data', 'live_quota.json'));
    const freeClaims = Buffer.from(JSON.stringify({ 'https://api.openai.com/auth': { chatgpt_plan_type: 'free' } })).toString('base64url');
    await write('fixture-home/.codex/auth.json', { tokens: { access_token: 'fixture', id_token: ['fixture', freeClaims, 'fixture'].join('.') } });
    const start = iso(now - 3 * HOUR);
    const end = iso(now - 90 * 60_000);
    await write('data/quota_resets.json', { pools: { gpt: { activeOverride: {
      eventId: 'fixture', mode: 'in_cycle', source: 'manual', resetAt: start, cycleStartAt: start, naturalResetsAt: end
    } } } });

    const { gpt } = (await snapshot()).quotaStatus;
    assert.equal(gpt.planId, 'free');
    assert.equal(gpt.sevenDayBudgetUsd, null);
    assert.equal(gpt.sevenDay.resetInfo.hasActiveOverride, false);
    const archived = collector.loadQuotaHistory().gpt.find(row => row.isResetArchive && row.resetsAt === end);
    assert.ok(archived);
    assert.equal(archived.usedPercentage, null);
  });

  await t.test('a rollout reported as 1440 minutes still appears in the short slot', async () => {
    await seedRollout('boundary', now - 60_000, [{ primary: rolloutWeek, secondary: { ...rolloutShort, window_minutes: 1440 } }]);
    const { gpt } = (await snapshot()).quotaStatus;
    assert.equal(gpt.fiveHour.available, true);
    assert.equal(gpt.fiveHour.usedPercentage, 42);
    assert.equal(gpt.fiveHour.resetsAt, resetShort);
    assert.equal(gpt.sevenDay.usedPercentage, 11);
  });
});
