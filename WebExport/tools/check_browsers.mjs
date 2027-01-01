// Runs out/vr/browsers.html in browsers on this computer and prints what each one drew and how fast.
//
//   node tools/check_browsers.mjs [BROWSER...] [--scenes quick|all|NAME] [--stack webgl2|webgpu] [--time 0] [--save FOLDER] [--patience SECONDS] [--args=SWITCH ...]
//   node tools/check_browsers.mjs chromium --scenes all --stack webgl2 --time 0 --keep
//
// --keep writes down what the scenes should look like, for every later check. Do it after the viewer's look or a scene
// changes on purpose, having looked at the scenes.
//
// BROWSER is chromium (Playwright's), chrome, msedge, firefox, the name of any Mac app, such as Safari or Arc, or the path of a program that takes an address. Firefox gets a
// profile of its own; a Mac app gets a new tab, which stays open. Times mean little while the computer is busy.
import { spawn, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { parseArgs } from 'node:util';

const { values: asked, positionals } = parseArgs({ allowPositionals: true, options: { scenes: { type: 'string', default: 'quick' }, stack: { type: 'string' }, time: { type: 'string' }, save: { type: 'string' }, keep: { type: 'boolean' }, patience: { type: 'string' }, args: { type: 'string', multiple: true } } });
const SITE = path.resolve(import.meta.dirname, '../out'), SILENCE = (Number(asked.patience) || 180) * 1000, TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.wasm': 'application/wasm', '.jpg': 'image/jpeg', '.png': 'image/png', '.json': 'application/json' };
let heard = () => {};
const answers = new Map(), github = (at) => answers.get(at) ?? answers.set(at, fetch(`https://api.github.com/${at}`, { headers: process.env.GITHUB_TOKEN ? { authorization: `Bearer ${process.env.GITHUB_TOKEN}` } : {} }).then(async (r) => ({ status: r.status, text: await r.text() }))).get(at);
const server = http.createServer(async (ask, answer) => {
  if (ask.method === 'POST') { let body = ''; ask.on('data', (d) => { body += d; }); ask.on('end', () => { answer.end(); heard(JSON.parse(body)); }); return; }
  if (ask.url.startsWith('/github/')) { const { status, text } = await github(ask.url.slice(8)).catch((e) => ({ status: 502, text: e.message })); answer.statusCode = status; answer.setHeader('content-type', 'application/json'); return answer.end(text); }
  const file = path.join(SITE, decodeURIComponent(new URL(ask.url, 'http://x').pathname));
  if (!file.startsWith(SITE + path.sep) || !fs.statSync(file, { throwIfNoEntry: false })?.isFile()) { answer.statusCode = 404; return answer.end(); }
  answer.setHeader('content-type', TYPES[path.extname(file)] ?? 'application/octet-stream'); answer.setHeader('cache-control', 'no-store'); answer.end(fs.readFileSync(file));
});
await new Promise((ready) => server.listen(0, '127.0.0.1', ready));
const FIREFOX = { darwin: '/Applications/Firefox.app/Contents/MacOS/firefox', win32: 'C:\\Program Files\\Mozilla Firefox\\firefox.exe', linux: 'firefox' }[process.platform];

/// Opens an address in a browser. - Returns: what closes it again.
async function open(browser, url) {
  if (browser === 'chromium' || browser === 'msedge' || browser === 'chrome') {
    const { chromium } = createRequire(import.meta.url)('playwright'), made = await chromium.launch({ headless: false, ...(browser === 'chromium' ? {} : { channel: browser }), args: asked.args ?? [] });
    const page = await made.newPage({ viewport: { width: 1280, height: 800 } }); page.on('pageerror', (e) => console.error(e.message)); await page.goto(url); return () => made.close();
  }
  if (browser === 'firefox') {
    const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'check-firefox-')); fs.writeFileSync(path.join(profile, 'user.js'), 'user_pref("browser.aboutwelcome.enabled", false); user_pref("datareporting.policy.dataSubmissionEnabled", false); user_pref("browser.shell.checkDefaultBrowser", false); user_pref("termsofuse.bypassNotification", true); user_pref("app.update.enabled", false); user_pref("widget.macos.window-occlusion-tracking.enabled", false);'
      + (process.env.CI ? ' user_pref("webgl.force-enabled", true); user_pref("webgl.angle.force-warp", true);' : ''));
    const child = spawn(FIREFOX, ['-no-remote', '-profile', profile, '-new-window', url], { stdio: 'ignore' }); child.on('error', (e) => heard({ kind: 'done', report: { rows: [], problem: e.message } }));
    return async () => { if (child.exitCode === null) { child.kill(); await new Promise((next) => { child.once('exit', next); setTimeout(next, 5000); }); } try { fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 500 }); } catch (problem) { console.warn(problem.message); } };
  }
  if (browser.includes(path.sep)) { const child = spawn(browser, [url], { stdio: 'inherit' }); return () => child.kill(); }
  execFileSync('open', ['-a', browser, url]); return () => {};
}

let isBad = false;
for (const browser of positionals.length ? positionals : ['chromium', 'firefox', 'Safari']) {
  const switches = new URLSearchParams({ report: '1', scenes: asked.scenes, ...(asked.stack ? { stack: asked.stack } : {}), ...(asked.time ? { time: asked.time } : {}) }), rows = []; let last = null, timer, close = () => {};
  const report = await new Promise(async (ends) => {
    const wait = () => { clearTimeout(timer); timer = setTimeout(() => ends({ rows, graphics: {}, problem: `Nothing heard for ${SILENCE / 1000} s${last ? `, at ${last.scene} with ${last.stack}` : ''}.` }), SILENCE); };
    heard = (m) => { wait(); if (m.kind === 'begins') last = m; if (m.kind === 'trouble') console.error(m.said); if (m.kind === 'row') { rows.push(m.row); const r = m.row; console.log([browser, r.stack, r.scene, r.picture, r.apart === undefined ? '' : `${(100 * r.apart).toFixed(1)}%`, r.ms?.toFixed(1) ?? '', r.seconds?.toFixed(1) ?? '', r.isHidden ? 'hidden' : '', (r.problem ?? '').split('\n')[0]].join('\t')); } if (m.kind === 'done') ends(m.report); };
    wait(); try { close = await open(browser, `http://127.0.0.1:${server.address().port}/vr/browsers.html?${switches}`); } catch (problem) { ends({ rows, graphics: {}, problem: problem.message.split('\n')[0] }); }
  });
  clearTimeout(timer); heard = () => {}; await close(); const count = (kind) => report.rows.filter((r) => r.picture === kind).length;
  console.log(`\n${browser}: ${report.rows.length} checked, ${count('failed')} failed, ${count('differs')} differ${report.problem ? `. ${report.problem}` : ''}\n${report.browser ?? ''}\n${JSON.stringify(report.graphics)}\n`);
  if (asked.save) { fs.mkdirSync(asked.save, { recursive: true }); fs.writeFileSync(path.join(asked.save, `${path.basename(browser)}.json`), JSON.stringify(report, null, 1)); } if (asked.keep) { if (report.problem || !report.rows.length || count('failed')) { isBad = true; continue; } fs.writeFileSync(path.join(SITE, 'vr/browsers-pictures.json'), `${JSON.stringify(Object.fromEntries(report.rows.filter((r) => r.small).map((r) => [r.sha, r.small])), null, 0)}\n`); continue; }
  isBad ||= !!report.problem || !report.rows.length || count('failed') + count('differs') > 0;
}
server.close(); server.closeAllConnections(); process.exitCode = isBad ? 1 : 0;
