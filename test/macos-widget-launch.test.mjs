import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { once } from 'node:events';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { promisify } from 'node:util';

const runFile = promisify(execFile);
const root = path.resolve(import.meta.dirname, '..');

test('macOS widget launch validates the app and reuses an existing local dashboard', { timeout: 15000 }, async t => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'ai-dashboard-widget-test-'));
  const app = path.join(temp, 'Test Widget & QA.app');
  const contents = path.join(app, 'Contents');
  const executable = path.join(contents, 'MacOS', 'AIUsageWidget');
  const info = path.join(contents, 'Info.plist');
  const calls = path.join(temp, 'open.jsonl');
  const failOpen = path.join(temp, 'fail-open');
  const bootstrap = path.join(temp, 'bootstrap.mjs');
  let dashboard;
  let dashboardExit;
  t.after(async () => {
    if (dashboard) {
      if (dashboard.exitCode === null && dashboard.signalCode === null) dashboard.kill();
      await dashboardExit;
    }
    fs.rmSync(temp, { recursive: true, force: true });
  });

  copyDashboardSource(temp);
  fs.cpSync(path.join(root, 'public'), path.join(temp, 'public'), { recursive: true });
  fs.writeFileSync(calls, '');
  fs.writeFileSync(bootstrap, `
    import childProcess from 'node:child_process';
    import fs from 'node:fs';
    import { syncBuiltinESMExports } from 'node:module';
    import { promisify } from 'node:util';
    Object.defineProperty(process, 'platform', { value: 'darwin' });
    const fakeExecFile = () => assertNever();
    fakeExecFile[promisify.custom] = async (file, args) => {
      if (file === '/usr/bin/plutil') return { stdout: fs.readFileSync(args.at(-1), 'utf8') };
      if (file === '/usr/bin/open') {
        fs.appendFileSync(process.env.TEST_OPEN_CALLS, JSON.stringify(args) + '\\n');
        if (fs.existsSync(process.env.TEST_FAIL_OPEN)) throw new Error('Open failed');
        return { stdout: '' };
      }
      assertNever();
    };
    function assertNever() { throw new Error('Unexpected subprocess'); }
    childProcess.execFile = fakeExecFile;
    syncBuiltinESMExports();
  `);

  const args = ['--import', bootstrap, path.join(temp, 'src/server.mjs')];
  const env = {
    ...process.env,
    PORT: '0',
    AI_USAGE_DASHBOARD_PORT: '65535',
    AI_USAGE_DASHBOARD_WIDGET_APP: app,
    TEST_OPEN_CALLS: calls,
    TEST_FAIL_OPEN: failOpen
  };
  dashboard = spawn(process.execPath, args, { cwd: temp, env, stdio: ['ignore', 'pipe', 'ignore'] });
  dashboardExit = once(dashboard, 'exit');
  const port = await listeningPort(dashboard);
  const base = `http://127.0.0.1:${port}`;
  const request = (pathname, options) => fetch(base + pathname, { signal: AbortSignal.timeout(5000), ...options });
  const post = (language, options = {}) => request(`/api/launch-widget?lang=${language}`, { method: 'POST', ...options });
  const openCalls = () => fs.readFileSync(calls, 'utf8').trim().split('\n').filter(Boolean).map(line => JSON.parse(line));
  const openArgs = ['-a', app, '--args', '--port', String(port)];

  const jaHtml = await (await request('/?lang=ja')).text();
  assert.match(jaHtml, /aria-describedby="widget-launch-status"[^>]*>[\s\S]*?<span class="widget-label">macOS ウィジェット<\/span>/);
  assert.match(jaHtml, /id="widget-launch-status" role="status"/);
  const zhHtml = await (await request('/?lang=zh')).text();
  assert.match(zhHtml, /<span class="widget-label">macOS 桌面组件<\/span>/);

  const missing = await post('ja');
  assert.equal(missing.status, 500);
  assert.match((await missing.json()).error, /^macOS ウィジェットが見つかりません。.*widget-build/);
  assert.deepEqual(openCalls(), []);

  fs.mkdirSync(path.dirname(executable), { recursive: true });
  fs.writeFileSync(executable, '', { mode: 0o700 });
  fs.writeFileSync(info, JSON.stringify({ CFBundleIdentifier: 'local.some-other-app', CFBundleExecutable: 'AIUsageWidget' }));
  const invalid = await post('zh');
  assert.equal(invalid.status, 500);
  assert.match((await invalid.json()).error, /^找不到可用的 macOS 桌面组件。.*widget-build/);
  assert.deepEqual(openCalls(), []);

  fs.writeFileSync(info, JSON.stringify({ CFBundleIdentifier: 'local.ai-usage-dashboard.widget', CFBundleExecutable: 'AIUsageWidget' }));
  const refused = await post('zh', { headers: { Origin: 'https://elsewhere.invalid' } });
  assert.equal(refused.status, 403);
  assert.deepEqual(openCalls(), []);

  const launched = await post('ja', { headers: { Origin: base } });
  assert.equal(launched.status, 200);
  assert.deepEqual(await launched.json(), { ok: true });
  assert.deepEqual(openCalls(), [openArgs]);

  fs.writeFileSync(failOpen, '');
  const failed = await post('ja');
  assert.equal(failed.status, 500);
  assert.match((await failed.json()).error, /^macOS ウィジェットを開けませんでした。.*widget-start/);
  fs.unlinkSync(failOpen);

  await runFile(process.execPath, [...args, '--widget'], { cwd: temp, env: { ...env, PORT: String(port) }, timeout: 5000 });
  assert.deepEqual(openCalls(), [openArgs, openArgs, openArgs]);
  assert.equal((await request('/')).status, 200);

  const unrelated = http.createServer((_req, res) => res.writeHead(204).end());
  unrelated.listen(0, '127.0.0.1');
  await once(unrelated, 'listening');
  t.after(() => new Promise(resolve => unrelated.close(resolve)));
  await assert.rejects(
    runFile(process.execPath, [...args, '--widget'], {
      cwd: temp,
      env: { ...env, PORT: String(unrelated.address().port) },
      timeout: 5000
    }),
    { code: 1 }
  );
  assert.deepEqual(openCalls(), [openArgs, openArgs, openArgs]);
  assert.equal(unrelated.listening, true);
});

test('Windows widget launch preserves the PowerShell command for startup and the local API', { timeout: 15000 }, async t => {
  const temp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'ai-dashboard-widget-test-')));
  const bootstrap = path.join(temp, 'bootstrap.mjs');
  const script = path.join(temp, 'src', 'floating-ball.ps1');
  const calls = path.join(temp, 'powershell.jsonl');
  // The server uses a free port while PowerShell still receives the configured PORT value.
  const configuredPort = '0';
  const pid = 12345;
  let dashboard;
  let dashboardExit;
  t.after(async () => {
    if (dashboard) {
      if (dashboard.exitCode === null && dashboard.signalCode === null) dashboard.kill();
      await dashboardExit;
    }
    fs.rmSync(temp, { recursive: true, force: true });
  });

  copyDashboardSource(temp);
  fs.writeFileSync(script, '');
  fs.writeFileSync(calls, '');
  fs.writeFileSync(bootstrap, `
    import childProcess from 'node:child_process';
    import fs from 'node:fs';
    import { syncBuiltinESMExports } from 'node:module';
    Object.defineProperty(process, 'platform', { value: 'win32' });
    function record(call) {
      fs.appendFileSync(process.env.TEST_POWERSHELL_CALLS, JSON.stringify(call) + '\\n');
    }
    function unexpectedSubprocess() { throw new Error('Unexpected subprocess'); }
    childProcess.exec = unexpectedSubprocess;
    childProcess.execFile = unexpectedSubprocess;
    childProcess.execSync = unexpectedSubprocess;
    childProcess.spawn = (file, args, options) => {
      record({ file, args, options });
      return { pid: ${pid}, unref: () => record({ unref: true }) };
    };
    syncBuiltinESMExports();
  `);

  dashboard = spawn(process.execPath, ['--import', './bootstrap.mjs', './src/server.mjs', '--widget'], {
    cwd: temp,
    env: { ...process.env, PORT: configuredPort, TEST_POWERSHELL_CALLS: calls },
    stdio: ['ignore', 'pipe', 'ignore']
  });
  dashboardExit = once(dashboard, 'exit');
  const port = await listeningPort(dashboard);
  const origin = `http://127.0.0.1:${port}`;
  const response = await fetch(`${origin}/api/launch-widget`, {
    method: 'POST',
    headers: { Origin: origin },
    signal: AbortSignal.timeout(5000)
  });
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true, pid });

  const launch = {
    file: 'powershell.exe',
    args: ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-Sta', '-File', script, '-Port', configuredPort],
    options: { detached: true, stdio: 'ignore', windowsHide: true }
  };
  const unref = { unref: true };
  const recorded = fs.readFileSync(calls, 'utf8').trim().split('\n').filter(Boolean).map(line => JSON.parse(line));
  assert.deepEqual(recorded, [launch, unref, launch, unref]);
});

function copyDashboardSource(target) {
  fs.mkdirSync(path.join(target, 'src'));
  for (const file of ['src/server.mjs', 'src/japanese.mjs', 'src/locales']) {
    fs.cpSync(path.join(root, file), path.join(target, file), { recursive: true });
  }
  fs.writeFileSync(path.join(target, 'src/collector.mjs'), 'export async function warmUpCollector() {}\n');
}

async function listeningPort(child) {
  let output = '';
  for await (const chunk of child.stdout.iterator({ destroyOnReturn: false })) {
    output += chunk;
    const match = output.match(/http:\/\/127\.0\.0\.1:(\d+)\r?\n/);
    if (match) return Number(match[1]);
    assert.ok(output.length <= 16384, 'Could not determine the dashboard port');
  }
  assert.fail('The temporary dashboard did not start');
}
