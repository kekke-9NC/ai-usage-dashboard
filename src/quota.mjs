const UNKNOWN_PLAN_LABEL = 'Unknown plan';
const UNDETECTED_PLAN = /^(?:unknown|none|null|undefined|unspecified|not[_ -]?set)$/i;
const CODEX_WINDOW_KEYS = ['fiveHour', 'sevenDay'];

function safePlanLabel(value) {
  if (typeof value !== 'string') return null;
  const label = value.trim();
  return /^[a-z0-9][a-z0-9 _-]{0,47}$/i.test(label) &&
    /[a-z]/i.test(label) && !UNDETECTED_PLAN.test(label) &&
    !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(label)
    ? label
    : null;
}

function planKey(value) {
  return safePlanLabel(value)?.toLowerCase().replace(/[- ]+/g, '_') || '';
}

function displayPlanLabel(value) {
  return value.split(/[_ -]+/).map(word => /^(?:sci|edu|api|ai|gpt)$/i.test(word)
    ? word.toUpperCase()
    : word.charAt(0).toUpperCase() + word.slice(1)).join(' ');
}

const CLAUDE_PLAN_KEYS = {
  pro: 'pro',
  team: 'team',
  max_5x: 'max5x',
  max5x: 'max5x',
  max_20x: 'max20x',
  max20x: 'max20x'
};

const AGY_PLAN_KEYS = {
  g1_pro_tier: 'pro',
  google_ai_pro: 'pro',
  pro: 'pro',
  g1_ultra_lite_tier: 'ultra5x',
  g1_ultra_lite: 'ultra5x',
  google_ai_ultra_5x: 'ultra5x',
  gemini_ultra_5x: 'ultra5x',
  ultra_5x: 'ultra5x',
  ultra5x: 'ultra5x',
  g1_ultra_tier: 'ultra',
  google_ai_ultra_20x: 'ultra',
  ultra_20x: 'ultra'
};

function mappedPlanKey(aliases, key) {
  return Object.hasOwn(aliases, key) ? aliases[key] : null;
}

function detectClaudePlan(live, account) {
  let maxPlan = null;
  for (const source of [live, account?.oauthPlan, account?.accountInfo || account]) {
    const subscription = planKey(source?.subscriptionType || source?.organizationType).replace(/^claude_/, '');
    const tier = planKey(source?.rateLimitTier).replace(/^(?:default_)?claude_/, '');
    const key = mappedPlanKey(CLAUDE_PLAN_KEYS, tier) || mappedPlanKey(CLAUDE_PLAN_KEYS, subscription);
    if (maxPlan) {
      if (key === 'max5x' || key === 'max20x') return { key };
      continue;
    }
    if (key) return { key };
    const label = subscription || (/^(?:max|enterprise|free|education|edu)(?:_|$)/.test(tier) ? tier : '');
    if (label === 'max') {
      maxPlan = { key: 'max', label: 'Claude Max' };
      continue;
    }
    if (label) return { key: label, label: `Claude ${displayPlanLabel(label)}` };
  }
  return maxPlan;
}

export function resolveQuotaPlan(provider, catalog, selected, live, account) {
  let detected = null;
  if (provider === 'gpt') {
    const key = planKey(live?.planType) || planKey(account?.planType);
    if (key) detected = { key, label: `ChatGPT ${displayPlanLabel(key)}` };
  } else if (provider === 'claude') {
    detected = detectClaudePlan(live, account);
  } else {
    const id = planKey(live?.userTierId);
    const name = safePlanLabel(live?.userTierName);
    const key = mappedPlanKey(AGY_PLAN_KEYS, id) || mappedPlanKey(AGY_PLAN_KEYS, planKey(name));
    if (key) detected = { key };
    else if (id || name) detected = { key: id || planKey(name), label: name || displayPlanLabel(id), unpriced: true };
  }

  const detectedPlan = detected && !detected.unpriced && Object.hasOwn(catalog, detected.key) ? catalog[detected.key] : null;
  const detectedPlanName = detectedPlan?.name?.replace(/\s+\([^)]*\)$/, '') || detected?.label || null;
  const manual = selected !== 'auto' && Object.hasOwn(catalog, selected);
  const plan = manual ? catalog[selected] : detectedPlan;

  return {
    ...plan,
    planId: plan?.id || detected?.key || 'unknown',
    planName: plan?.name || detectedPlanName || UNKNOWN_PLAN_LABEL,
    planSource: manual ? 'manual' : 'auto',
    detectedPlanName,
    monthlyPriceUsd: plan?.monthlyPriceUsd ?? null
  };
}

export function quotaWindowSeconds(value) {
  const seconds = typeof value === 'number' || (typeof value === 'string' && value.trim()) ? Number(value) : NaN;
  return seconds > 0 && Number.isSafeInteger(seconds * 1000) ? seconds : null;
}

export function codexWindowKey(seconds) {
  const duration = quotaWindowSeconds(seconds);
  return duration === null ? null : duration <= 86400 ? 'fiveHour' : 'sevenDay';
}

export function parseQuotaTimestampMs(value) {
  if (typeof value !== 'number' && (typeof value !== 'string' || !value.trim())) return NaN;
  const n = Number(value);
  const ms = Number.isNaN(n) ? Date.parse(value) : n < 1e11 ? n * 1000 : n;
  return Number.isFinite(ms) && Math.abs(ms) <= 8.64e15 ? ms : NaN;
}

export function parseWhamWindows(rateLimit, nowMs) {
  const windows = { fiveHour: null, sevenDay: null };
  let invalidWindow = false;
  const asOf = new Date(nowMs).toISOString();
  for (const raw of [rateLimit?.primary_window, rateLimit?.secondary_window]) {
    if (raw == null) continue;
    const windowSeconds = quotaWindowSeconds(raw.limit_window_seconds);
    const key = codexWindowKey(windowSeconds);
    if (!key) {
      invalidWindow = true;
      continue;
    }
    let resetMs = parseQuotaTimestampMs(raw.reset_at);
    if (!Number.isFinite(resetMs) && Number.isFinite(raw.reset_after_seconds) && raw.reset_after_seconds >= 0) {
      resetMs = new Date(nowMs + raw.reset_after_seconds * 1000).getTime();
    }
    const window = {
      usedPercentage: Number.isFinite(raw.used_percent) ? raw.used_percent : null,
      windowSeconds,
      resetsAt: Number.isFinite(resetMs) && Number.isFinite(new Date(resetMs - windowSeconds * 1000).getTime())
        ? new Date(resetMs).toISOString()
        : null,
      asOf
    };
    if (!windows[key] || (windows[key].usedPercentage === null && window.usedPercentage !== null)) windows[key] = window;
  }
  const fullResponse = !invalidWindow && Boolean(windows.fiveHour || windows.sevenDay ||
    ['primary_window', 'secondary_window'].every(key => Object.hasOwn(rateLimit || {}, key)));
  return {
    ...windows,
    fiveHourAvailable: windows.fiveHour ? true : fullResponse ? false : null,
    sevenDayAvailable: windows.sevenDay ? true : fullResponse ? false : null
  };
}

export function normalizeCodexLiveQuota(entry) {
  if (!entry || typeof entry !== 'object') return null;
  const windows = { fiveHour: null, sevenDay: null };
  const isWham = entry.source === 'codex_wham_api';
  const syncedMs = isWham ? parseQuotaTimestampMs(entry.syncedAt) : NaN;
  let invalidWindow = false;
  for (const originalKey of CODEX_WINDOW_KEYS) {
    const window = entry[originalKey];
    if (window == null) continue;
    const asOfMs = parseQuotaTimestampMs(window.asOf);
    if (asOfMs < syncedMs) continue;
    // Named hook windows historically omitted duration; WHAM and rollout slots require a length.
    const seconds = quotaWindowSeconds(window.windowSeconds ?? (!isWham && (originalKey === 'fiveHour' ? 18000 : 604800)));
    const key = codexWindowKey(seconds);
    if (!key) {
      invalidWindow = true;
      continue;
    }
    const prev = windows[key];
    const stamp = Number.isFinite(asOfMs) ? asOfMs : 0;
    const prevStamp = parseQuotaTimestampMs(prev?.asOf) || 0;
    const hasUsage = Number.isFinite(window.usedPercentage);
    const preferAtSameTime = Number.isFinite(prev?.usedPercentage)
      ? hasUsage && originalKey === key
      : hasUsage || originalKey === key;
    if (!prev || stamp > prevStamp || (stamp === prevStamp && preferAtSameTime)) {
      const resetMs = parseQuotaTimestampMs(window.resetsAt);
      windows[key] = {
        ...window,
        windowSeconds: seconds,
        source: window.source || entry.source,
        usedPercentage: hasUsage ? window.usedPercentage : null,
        resetsAt: Number.isFinite(resetMs) && Number.isFinite(new Date(resetMs - seconds * 1000).getTime())
          ? new Date(resetMs).toISOString()
          : null
      };
    }
  }

  const fullResponse = isWham && !invalidWindow && Boolean(windows.fiveHour || windows.sevenDay ||
    CODEX_WINDOW_KEYS.every(key => Object.hasOwn(entry, key)));
  const result = { ...entry };
  for (const key of CODEX_WINDOW_KEYS) {
    const available = `${key}Available`;
    const absent = entry[available] === false || (!Object.hasOwn(entry, available) && fullResponse && !windows[key]);
    result[available] = absent ? false : windows[key] ? true : null;
    result[key] = absent ? null : windows[key];
  }
  return result;
}
