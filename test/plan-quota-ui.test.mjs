import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { copyFileSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

test('CLI displays official windows, unavailable windows and unknown prices', () => {
  const home = mkdtempSync(join(tmpdir(), 'dashboard-cli-test-'));
  try {
    const week = {
      usedPercentage: 5, remainingPercentage: 95, resetsAt: '2030-02-03T14:00:00.000Z',
      resetSource: 'official_live', turns: 2, totalTokens: 10_000, costUsd: 1.25
    };
    const unknownUsage = { ...week, usedPercentage: null, remainingPercentage: null, resetSource: 'estimated' };
    const month = { costUsd: 25, cacheSavingsUsd: 0, roiPercentage: null, roiMultiplier: null };
    const gpt = {
      planName: 'ChatGPT SCI', planSource: 'auto', monthlyPriceUsd: null,
      fiveHourBudgetUsd: null, sevenDayBudgetUsd: null,
      fiveHour: { ...week, available: false, usedPercentage: 100 }, sevenDay: week, thirtyDay: month
    };
    const claude = { ...gpt, planName: 'Unknown plan', fiveHour: unknownUsage, sevenDay: unknownUsage };
    const antigravity = {
      planName: 'Google AI Pro ($20/月)', planSource: 'manual', monthlyPriceUsd: 20,
      fiveHourBudgetUsd: 16.5, sevenDayBudgetUsd: 62,
      fiveHour: week, sevenDay: week, thirtyDay: { ...month, roiPercentage: 125, roiMultiplier: 1.25 },
      thirdParty: { fiveHour: unknownUsage, sevenDay: week, fiveHourBudgetUsd: null, sevenDayBudgetUsd: 7 }
    };
    const snapshot = {
      generatedAt: '2030-01-28T00:00:00.000Z', scanDurationMs: 1,
      quotaStatus: { claude, gpt, antigravity }, models: []
    };

    copyFileSync(new URL('../src/cli.mjs', import.meta.url), join(home, 'cli.mjs'));
    writeFileSync(join(home, 'collector.mjs'), `
      export const getDashboardSnapshot = async () => (${JSON.stringify(snapshot)});
      export const fetchAntigravityOfficialQuota = () => null;
      export const getQuotaResetsState = () => ({});
      export const getModelRegistrySummary = () => ({});
      export const triggerManualQuotaReset = () => null;
      export const revertManualQuotaReset = () => null;
    `);
    writeFileSync(join(home, 'model-registry.mjs'), 'export const MODEL_REGISTRY_PATHS = {};\n');
    const result = spawnSync(process.execPath, ['cli.mjs'], { cwd: home, encoding: 'utf8', maxBuffer: 64 * 1024 });
    assert.equal(result.status, 0);
    const parts = result.stdout.split(/^\[(?=Claude Code|OpenAI Codex|Google Antigravity)/m);
    const [, claudeText, gptText, antigravityText] = parts;
    assert.match(claudeText, /未检测到套餐/);
    assert.match(claudeText, /5小时滚动配额: 用量未知/);
    assert.doesNotMatch(claudeText, /(?:重置 |~\$)/);
    assert.match(gptText, /套餐: ChatGPT SCI \(自动检测\)/);
    assert.match(gptText, /5小时滚动配额: 无官方配额$/m);
    assert.match(gptText, /7天滚动配额\s+: 已用 5% \(剩余 95%\).+重置/);
    assert.match(gptText, /30天订阅回本率: —/);
    assert.doesNotMatch(gptText, /(?:ChatGPT Plus|100%|~\$)/);
    assert.match(antigravityText, /套餐: Google AI Pro \(\$20\/月\) \(手动选择\)/);
    assert.match(antigravityText, /\/ ~\$16\.5/);
    assert.match(antigravityText, /30天订阅回本率: 125% \(1\.25x\)/);
    assert.doesNotMatch(result.stdout, /(?:null%|undefined%|NaN|~\$null|~\$undefined)/);
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
});
