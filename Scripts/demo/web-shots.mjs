// 원격 접속 웹 화면을 찍는다 (Scripts/demo/screenshots.sh 에서 부른다). 화면 없는 Chrome 으로 시연 인스턴스에 등록하고 들어간다
// 사용: node web-shots.mjs <앱 데이터 폴더> <포트> <저장할 폴더>
import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { connect, createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const [,, DATA, PORT, OUT] = process.argv;
const ROOT = join(dirname(fileURLToPath(import.meta.url)), '../..');
const CHROME = process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const DEBUG = 9339;
const sleep = ms => new Promise(r => setTimeout(r, ms));
const hub = (...a) => execFileSync(join(ROOT, 'Scripts/ui-control.sh'), ['uitest', DATA, ...a], { encoding: 'utf8' });
// Tailscale Serve 처럼 http://my-mac/claude-hub 로 온 요청에서 경로를 떼고 앱으로 넘긴다 (이 Mac 안에서만)
const proxy = createServer(c => {
  c.on('error', () => {});
  c.once('data', first => {
    const up = connect(+PORT, '127.0.0.1', () => {
      up.write(Buffer.from(first.toString('latin1').replace(/^(\w+) \/claude-hub\/?/, '$1 /'), 'latin1'));
      c.pipe(up).pipe(c);
    });
    up.on('error', () => c.destroy());
  });
});
await new Promise(r => proxy.listen(0, '127.0.0.1', r));
const profile = mkdtempSync(join(tmpdir(), 'claude-hub-shots-'));
const chrome = spawn(CHROME, ['--headless=new', `--remote-debugging-port=${DEBUG}`, `--user-data-dir=${profile}`, '--no-first-run',
  '--use-mock-keychain', `--host-resolver-rules=MAP my-mac:80 127.0.0.1:${proxy.address().port}`, 'about:blank'], { stdio: 'ignore' });

// 폰·태블릿 하나: 등록하고 들어간 뒤 찍는다
async function device(name, width, height, mobile) {
  const version = await (await fetch(`http://127.0.0.1:${DEBUG}/json/version`)).json();
  const ws = new WebSocket(version.webSocketDebuggerUrl);
  await new Promise(r => ws.onopen = r);
  let id = 0, sessionId;
  const wait = new Map();
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id) wait.get(m.id)(m.result ?? m.error); };
  const cmd = (method, params = {}) => new Promise(r => { wait.set(++id, r); ws.send(JSON.stringify({ id, method, params, sessionId })); });
  const { browserContextId } = await cmd('Target.createBrowserContext');
  const { targetId } = await cmd('Target.createTarget', { url: 'about:blank', browserContextId });
  sessionId = (await cmd('Target.attachToTarget', { targetId, flatten: true })).sessionId;
  await cmd('Page.enable');
  await cmd('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 2, mobile });
  const js = async expression => {
    const r = await cmd('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, userGesture: true });
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? expression);
    return r.result?.value;
  };
  await cmd('Page.navigate', { url: 'http://my-mac/claude-hub/' });
  await sleep(1500);
  const code = hub('cmd=remote', 'do=code').match(/typed=(\d{8})/)[1];
  await js(`$('pair-code').value = '${code}'; $('pair-name').value = '${name}'; $('pair-go').click()`);
  await sleep(1000);
  hub('cmd=remote', 'do=approve');
  await sleep(3000);
  return {
    open: async (session, pane) => {
      await js(`[...document.querySelectorAll('#lists .row')].find(r => r.textContent.includes('${session}')).click()`);
      await sleep(1500);
      await js(`setPane('${pane}')`);
      await sleep(2500);
    },
    shot: async file => writeFileSync(join(OUT, file), Buffer.from((await cmd('Page.captureScreenshot', { format: 'png' })).data, 'base64')),
  };
}

try {
  for (let i = 0; i < 50; i++) { await sleep(200); try { await fetch(`http://127.0.0.1:${DEBUG}/json/version`); break; } catch {} }
  const tablet = await device('거실 태블릿', 1180, 820, false);
  await tablet.open('shop-web', 'term');
  await tablet.shot('remote-tablet.png');
  const phone = await device('내 폰', 390, 780, true);
  await phone.open('shop-web', 'conv');
  await phone.shot('remote-phone.png');
} finally {
  chrome.kill();
  await sleep(1000);
  rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
}
process.exit(0);
