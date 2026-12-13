import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { exec, execFile, execSync, spawn } from 'node:child_process';
import { promisify } from 'node:util';
import * as initialCollector from './collector.mjs';
import { localizeApiPayload, localizeDashboardHtml, resolveLanguage } from './japanese.mjs';

const PORT = Number(process.env.PORT || 4321);
const PUBLIC_DIR = path.resolve(import.meta.dirname, '..', 'public');
const COLLECTOR_PATH = path.resolve(import.meta.dirname, 'collector.mjs');
const PRICING_PATH = path.resolve(import.meta.dirname, 'pricing.mjs');
const HOOK_SCRIPT_PATH = path.resolve(import.meta.dirname, 'hook-receiver.mjs').replace(/\\/g, '/');
const FLOATING_BALL_SCRIPT = path.resolve(import.meta.dirname, 'floating-ball.ps1');
const DASHBOARD_ID = 'local.ai-usage-dashboard';
const DASHBOARD_ID_HEADER = 'X-AI-Usage-Dashboard';
const runFile = promisify(execFile);
const shouldOpenBrowser = process.argv.includes('--open');
const shouldOpenWidget = process.argv.includes('--widget');

let activeCollector = initialCollector;
let lastCollectorSig = '';
try {
  lastCollectorSig = `${fs.statSync(COLLECTOR_PATH).mtimeMs}:${fs.statSync(PRICING_PATH).mtimeMs}`;
} catch {}

async function getCollector() {
  try {
    const sig = `${fs.statSync(COLLECTOR_PATH).mtimeMs}:${fs.statSync(PRICING_PATH).mtimeMs}`;
    if (sig !== lastCollectorSig) {
      lastCollectorSig = sig;
      const modUrl = `${pathToFileURL(COLLECTOR_PATH).href}?v=${Date.now()}`;
      activeCollector = await import(modUrl);
    }
  } catch {}
  return activeCollector;
}

async function launchMacWidget(port) {
  const configuredApp = process.env.AI_USAGE_DASHBOARD_WIDGET_APP ||
    path.join(os.homedir(), 'Applications', 'AI Usage Widget.app');
  if (!path.isAbsolute(configuredApp) || path.extname(configuredApp) !== '.app' || configuredApp.endsWith('/')) {
    return { ok: false, error: 'AI_USAGE_DASHBOARD_WIDGET_APP 必须指定 .app 的绝对路径' };
  }

  const app = path.normalize(configuredApp);
  const contents = path.join(app, 'Contents');
  const macos = path.join(contents, 'MacOS');
  const executable = path.join(macos, 'AIUsageWidget');
  const info = path.join(contents, 'Info.plist');
  const missing = { ok: false, error: '找不到可用的 macOS 桌面组件。请检查 AI_USAGE_DASHBOARD_WIDGET_APP 或运行 ./scripts/macos-ctl.sh widget-build。' };
  try {
    if (![app, contents, macos].every(dir => fs.lstatSync(dir).isDirectory())) return missing;
    const infoStat = fs.lstatSync(info);
    if (!infoStat.isFile() || infoStat.size > 16384 || !fs.lstatSync(executable).isFile()) return missing;
    fs.accessSync(executable, fs.constants.X_OK);
    const { stdout } = await runFile('/usr/bin/plutil', ['-convert', 'json', '-o', '-', '--', info], {
      timeout: 3000,
      maxBuffer: 16384
    });
    const metadata = JSON.parse(stdout);
    if (metadata.CFBundleIdentifier !== `${DASHBOARD_ID}.widget` || metadata.CFBundleExecutable !== 'AIUsageWidget') return missing;
  } catch {
    return missing;
  }

  try {
    await runFile('/usr/bin/open', ['-a', app, '--args', '--port', String(port)], { timeout: 10000 });
    return { ok: true };
  } catch {
    return { ok: false, error: '无法打开 macOS 桌面组件。请在登录 macOS 后运行 ./scripts/macos-ctl.sh widget-start。' };
  }
}

async function launchFloatingBall(port) {
  if (process.platform === 'darwin') return launchMacWidget(port);
  if (process.platform !== 'win32') {
    return { ok: false, error: '原生桌面组件支持 macOS 和 Windows' };
  }
  if (!fs.existsSync(FLOATING_BALL_SCRIPT)) {
    return { ok: false, error: '未找到 floating-ball.ps1 脚本' };
  }
  const child = spawn(
    'powershell.exe',
    [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-WindowStyle',
      'Hidden',
      '-Sta',
      '-File',
      FLOATING_BALL_SCRIPT,
      '-Port',
      String(PORT)
    ],
    {
      detached: true,
      stdio: 'ignore',
      windowsHide: true
    }
  );
  child.unref();
  return { ok: true, pid: child.pid };
}

function openBrowser(url) {
  if (process.platform === 'win32') {
    exec(` explorer "${url}"`);
  } else if (process.platform === 'darwin') {
    execFile('/usr/bin/open', [url], err => {
      if (err) console.error(`  无法打开浏览器，请直接访问: ${url}`);
    });
  } else {
    exec(`xdg-open "${url}"`);
  }
}

function contentLanguage(language) {
  return language === 'ja' ? 'ja' : language === 'zh' ? 'zh-CN' : 'en';
}

function sendJson(res, status, data, language = 'en') {
  const body = JSON.stringify(localizeApiPayload(data, language));
  res.writeHead(status, {
    Vary: 'Accept-Language',
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Language': contentLanguage(language),
    'Cache-Control': 'no-store'
  });
  res.end(body);
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on('data', chunk => chunks.push(chunk));
    req.on('end', () => {
      try {
        const raw = Buffer.concat(chunks).toString('utf8');
        resolve(raw ? JSON.parse(raw) : {});
      } catch (e) {
        reject(e);
      }
    });
    req.on('error', reject);
  });
}

function isLocalRequest(req, port) {
  const host = req.headers.host?.toLowerCase();
  const localHosts = ['127.0.0.1', `127.0.0.1:${port}`, 'localhost', `localhost:${port}`];
  if (!localHosts.includes(host)) return false;
  const origin = req.headers.origin;
  return req.method !== 'POST' || origin === undefined || origin === new URL(`http://${host}`).origin;
}

async function isExistingDashboard(port) {
  try {
    const response = await fetch(`http://127.0.0.1:${port}/api/health`, {
      method: 'HEAD',
      redirect: 'error',
      signal: AbortSignal.timeout(1500)
    });
    return response.status === 204 && response.headers.get(DASHBOARD_ID_HEADER) === DASHBOARD_ID;
  } catch {
    return false;
  }
}

const server = http.createServer(async (req, res) => {
  let language = 'en';
  try {
    if (process.platform === 'darwin' && !isLocalRequest(req, server.address().port)) {
      return sendJson(res, 403, { error: 'Local request required' });
    }
    const url = new URL(req.url, `http://${req.headers.host || 'localhost'}`);
    language = resolveLanguage(req, url);

    if (process.platform === 'darwin' && req.method === 'HEAD' && url.pathname === '/api/health') {
      res.writeHead(204, { [DASHBOARD_ID_HEADER]: DASHBOARD_ID, 'Cache-Control': 'no-store' });
      return res.end();
    }

    if (req.method === 'GET' && url.pathname === '/api/snapshot') {
      const daysParam = url.searchParams.get('days') || '30';
      const days =
        daysParam === 'all' || daysParam === 'today' ? daysParam : Number(daysParam) || 30;
      const tz = url.searchParams.get('tz') || null;
      const force = url.searchParams.get('force') === '1' || url.searchParams.get('force') === 'true';
      const collector = await getCollector();
      const snapshot = await collector.getDashboardSnapshot({ days, tz, force });
      snapshot.hookScriptPath = HOOK_SCRIPT_PATH;
      return sendJson(res, 200, snapshot, language);
    }

    if (req.method === 'POST' && url.pathname === '/api/settings') {
      const body = await readJsonBody(req);
      const collector = await getCollector();
      const updated = collector.saveUserSettings(body);
      return sendJson(res, 200, { ok: true, settings: updated }, language);
    }

    if (req.method === 'POST' && url.pathname === '/api/live-quota') {
      const body = await readJsonBody(req);
      if (!body.platform) return sendJson(res, 400, { error: 'Missing platform' }, language);
      const collector = await getCollector();
      const updated = collector.saveLiveQuota(body.platform, body);
      return sendJson(res, 200, { ok: true, liveQuota: updated }, language);
    }

    if (req.method === 'GET' && url.pathname === '/api/quota-resets') {
      const collector = await getCollector();
      return sendJson(res, 200, { ok: true, quotaResets: collector.getQuotaResetsState() }, language);
    }

    if (req.method === 'POST' && url.pathname === '/api/quota-sync') {
      const body = await readJsonBody(req);
      const collector = await getCollector();
      const result = await collector.syncOfficialQuotasNow({
        pool: body.pool || 'all',
        clearStaleManual: body.clearStaleManual !== false
      });
      return sendJson(res, 200, result, language);
    }

    if (req.method === 'POST' && (url.pathname === '/api/quota-reset' || url.pathname === '/api/quota-reset/revert')) {
      const body = await readJsonBody(req);
      if (!body.pool) return sendJson(res, 400, { error: 'Missing pool' }, language);
      const collector = await getCollector();
      if (url.pathname === '/api/quota-reset/revert' || body.action === 'revert') {
        const result = collector.revertManualQuotaReset({ pool: body.pool });
        return sendJson(res, 200, result, language);
      }
      if (!body.mode) return sendJson(res, 400, { error: 'Missing mode (in_cycle | recalculate)' }, language);
      const result = await collector.triggerManualQuotaReset({
        pool: body.pool,
        mode: body.mode,
        resetAt: body.resetAt || null,
        note: body.note || ''
      });
      return sendJson(res, 200, result, language);
    }

    if (req.method === 'POST' && url.pathname === '/api/launch-widget') {
      const result = await launchFloatingBall(server.address().port);
      return sendJson(res, result.ok ? 200 : 500, result, language);
    }

    if (req.method === 'GET' && (url.pathname === '/voxel-orb.ico' || url.pathname === '/favicon.ico')) {
      const icoPath = path.join(PUBLIC_DIR, 'voxel-orb.ico');
      if (fs.existsSync(icoPath)) {
        const buf = fs.readFileSync(icoPath);
        res.writeHead(200, {
          'Content-Type': 'image/x-icon',
          'Cache-Control': 'public, max-age=86400'
        });
        return res.end(buf);
      }
    }

    if (req.method === 'GET' && (url.pathname === '/' || url.pathname === '/index.html')) {
      const htmlPath = path.join(PUBLIC_DIR, 'index.html');
      let content = fs.readFileSync(htmlPath, 'utf8').replace(/<html lang="(?:zh-CN|zh|ja|en)">/, `<html lang="${contentLanguage(language)}">`);
      if (process.platform === 'darwin') {
        content = content
          .replace('title="启动或呼出 Windows 桌面置顶实时监控悬浮球"', 'title="打开 macOS 桌面组件"')
          .replace('<span class="widget-label">Windows 任务栏组件</span>', '<span class="widget-label">macOS 桌面组件</span>');
      }
      content = localizeDashboardHtml(content, language);
      if (language === 'ja') content = content.replace('<title>AI USAGE // Google DeepMind Genie Style Dashboard</title>', '<title>AI利用状況 // Google DeepMind Genieスタイルのダッシュボード</title>');
      res.writeHead(200, {
        Vary: 'Accept-Language',
        'Content-Type': 'text/html; charset=utf-8',
        'Content-Language': contentLanguage(language),
        'Cache-Control': 'no-cache'
      });
      return res.end(content);
    }

    res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end('Not Found');
  } catch (err) {
    sendJson(res, 500, { error: err.message }, language);
  }
});

let retriedPortReplace = false;

function killProcessOnPort(port) {
  try {
    if (process.platform === 'win32') {
      const out = execSync(`netstat -ano | findstr :${port}`, { encoding: 'utf8', timeout: 3000 });
      const pids = new Set();
      for (const line of out.split(/\r?\n/)) {
        if (/LISTENING/i.test(line)) {
          const parts = line.trim().split(/\s+/);
          const pid = Number(parts.at(-1));
          if (pid && pid !== process.pid) pids.add(pid);
        }
      }
      for (const pid of pids) {
        try {
          process.kill(pid);
        } catch {}
      }
      return pids.size > 0;
    } else {
      execSync(`lsof -ti tcp:${port} | xargs kill -9`, { stdio: 'ignore', timeout: 3000 });
      return true;
    }
  } catch {
    return false;
  }
}

server.on('error', async err => {
  if (err.code === 'EADDRINUSE') {
    if (process.platform === 'darwin') {
      if (shouldOpenWidget && await isExistingDashboard(PORT)) {
        const result = await launchFloatingBall(PORT);
        if (result.ok) return;
        console.error(`  ${result.error}`);
      } else {
        console.error(`  AI Usage & Quota Global Dashboard: 端口 ${PORT} 已被占用，无法启动。`);
      }
      process.exitCode = 1;
      return;
    }
    if (!retriedPortReplace && killProcessOnPort(PORT)) {
      retriedPortReplace = true;
      console.log(`  检测到旧版后台服务占用端口 ${PORT}，正在自动热替换重启...`);
      setTimeout(() => {
        server.listen(PORT, '127.0.0.1');
      }, 350);
      return;
    }
    const url = `http://127.0.0.1:${PORT}`;
    console.log(`================================================================`);
    console.log(`  全局使用量仪表盘服务已在后台运行中！`);
    console.log(`  直接访问: ${url}`);
    console.log(`================================================================`);
    if (shouldOpenBrowser) {
      openBrowser(url);
    }
    if (shouldOpenWidget) {
      void launchFloatingBall(PORT);
    }
    process.exit(0);
  } else {
    console.error('Server error:', err);
    process.exit(1);
  }
});

server.listen(PORT, '127.0.0.1', () => {
  const actualPort = server.address().port;
  const url = `http://127.0.0.1:${actualPort}`;
  console.log(`================================================================`);
  console.log(`  AI Usage & Quota Global Dashboard 已启动！`);
  console.log(`  浏览器访问地址: ${url}`);
  console.log(`================================================================`);
  // Warm up SQLite cache, session scans & official quota sync immediately in background
  if (typeof activeCollector.warmUpCollector === 'function') {
    activeCollector.warmUpCollector().catch(() => {});
  }
  if (shouldOpenBrowser) {
    openBrowser(url);
  }
  if (shouldOpenWidget) {
    void launchFloatingBall(actualPort).then(result => {
      if (process.platform === 'darwin' && !result.ok) console.error(`  ${result.error}`);
    });
  }
});
