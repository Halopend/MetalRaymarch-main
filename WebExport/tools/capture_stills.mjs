// Draws the gallery picture of every example scene that has none yet, and removes those no scene uses.
//
//   node tools/capture_stills.mjs [JOBS]
//
// Reads the scenes and effects of this checkout, with the Engine submodule, not GitHub. Needs Playwright
// (`npm i -g playwright`, with NODE_PATH pointing at the global modules).
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import { createRequire } from 'node:module';
import path from 'node:path';

const { chromium } = createRequire(import.meta.url)('playwright');
const APP = path.resolve(import.meta.dirname, '../..'), SITE = path.join(APP, 'WebExport/out'), STILLS = path.join(SITE, 'media/stills'), ENGINE = process.env.ENGINE ?? path.join(APP, 'Engine'), jobs = Number(process.argv[2]) || 3;
const TYPES = { '.html': 'text/html', '.js': 'text/javascript' };
const under = (root, folder) => fs.readdirSync(path.join(root, folder), { recursive: true, withFileTypes: true }).filter((e) => e.isFile()).map((e) => path.relative(root, path.join(e.parentPath, e.name)).split(path.sep).join('/'));
const server = http.createServer((ask, answer) => {
  const { pathname } = new URL(ask.url, 'http://x'), file = path.join(SITE, decodeURIComponent(pathname)); if (pathname === '/blank') { answer.setHeader('content-type', 'text/html'); return answer.end(); }
  if (!file.startsWith(SITE + path.sep) || !fs.statSync(file, { throwIfNoEntry: false })?.isFile()) { answer.statusCode = 404; return answer.end(); }
  answer.setHeader('content-type', TYPES[path.extname(file)] ?? 'application/octet-stream'); answer.end(fs.readFileSync(file));
});
await new Promise((ready) => server.listen(0, '127.0.0.1', ready)); fs.mkdirSync(STILLS, { recursive: true });

const files = under(APP, 'Threshold/Examples'), hashes = execFileSync('git', ['hash-object', '--stdin-paths'], { cwd: APP, input: files.join('\n') }).toString().trim().split('\n');
const trees = { app: [...files.map((f, i) => ({ path: f, type: 'blob', sha: hashes[i] })), { path: 'Engine', type: 'commit', sha: '0'.repeat(40) }], engine: under(ENGINE, 'Formulas').map((f) => ({ path: f, type: 'blob', sha: '' })) };
const browser = await chromium.launch({ args: process.platform === 'darwin' ? ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'] : ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'] });
async function open() {
  const page = await browser.newPage();
  await page.route(/^https:\/\/(api\.github|raw\.githubusercontent)\.com\//, (route) => {
    const { host, pathname } = new URL(route.request().url()), [, , , , ...rest] = decodeURIComponent(pathname).split('/'), kind = pathname.includes('/Threshold-engine/') ? 'engine' : 'app';
    if (host.startsWith('api')) return route.fulfill({ json: { tree: trees[kind] } });
    const file = path.join(kind === 'engine' ? ENGINE : APP, ...rest); return fs.existsSync(file) ? route.fulfill({ body: fs.readFileSync(file) }) : route.fulfill({ status: 404 });
  });
  await page.goto(`http://127.0.0.1:${server.address().port}/blank`);
  const scenes = await page.evaluate(async () => { window.library = await (await import('/vr/repo.js')).Library.open('main'); window.still = (await import('/vr/still.js')).still; return library.scenes.map(({ id, sha }) => ({ id, sha })); });
  return { page, scenes };
}

const workers = await Promise.all(Array.from({ length: jobs }, open)), { scenes } = workers[0], used = new Set(scenes.map((s) => `${s.sha}.jpg`)), left = scenes.filter((s) => !fs.existsSync(path.join(STILLS, `${s.sha}.jpg`)));
for (const name of fs.readdirSync(STILLS)) if (/^[0-9a-f]{40}\.jpg$/.test(name) && !used.has(name)) fs.rmSync(path.join(STILLS, name));
await Promise.all(workers.map(async ({ page }) => {
  for (let s; (s = left.shift());) {
    try {
      const picture = await page.evaluate(async (id) => { const blob = await still(library, library.scenes.find((x) => x.id === id)); return new Promise((done) => { const r = new FileReader(); r.onload = () => done(r.result.split(',')[1]); r.readAsDataURL(blob); }); }, s.id);
      fs.writeFileSync(path.join(STILLS, `${s.sha}.jpg`), Buffer.from(picture, 'base64')); console.log(`drew ${s.id}`);
    } catch (problem) { console.error(`${s.id}: ${problem.message.split('\n')[0]}`); process.exitCode = 1; }
  }
}));
await browser.close(); server.close();
