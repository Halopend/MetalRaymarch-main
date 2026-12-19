// Capture a still of every gallery scene into out/media/scenes/<slug>.jpg.
// Run by `python3 build_site.py --thumbs`, or directly: node tools/capture_thumbs.js
// Needs Playwright (`npm i -g playwright` or NODE_PATH pointing at one) and a GPU.
// It serves out/ itself on a free local port.
const http = require('http'), fs = require('fs'), path = require('path');
const { chromium } = require('playwright');

const SITE = path.join(__dirname, '..', 'out');
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json' };
const server = http.createServer((req, res) => {
  const file = path.join(SITE, decodeURIComponent(new URL(req.url, 'http://x').pathname));
  if (!file.startsWith(SITE) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) { res.writeHead(404); return res.end(); }
  res.writeHead(200, { 'content-type': TYPES[path.extname(file)] || 'application/octet-stream' });
  fs.createReadStream(file).pipe(res);
});

(async () => {
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const base = `http://127.0.0.1:${server.address().port}/`;
  const scenes = JSON.parse(fs.readFileSync(path.join(SITE, 'scenes.json')));
  fs.mkdirSync(path.join(SITE, 'media', 'scenes'), { recursive: true });
  const browser = await chromium.launch({ args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'] });
  const page = await browser.newPage({ viewport: { width: 640, height: 360 }, deviceScaleFactor: 2 });
  for (const s of scenes) {
    // ?scale=1: full resolution for the still; the music runs a moment so the scene is mid-motion.
    await page.goto(`${base}${s.slug}.html?embed&scale=1&spin=0`);
    await page.waitForFunction(() => window.__ready || window.__error, null, { timeout: 30000 });
    const error = await page.evaluate(() => window.__error);
    if (error) { console.error(`${s.slug}: ${error}`); process.exitCode = 1; continue; }
    await page.waitForTimeout(1500);
    const out = path.join(SITE, 'media', 'scenes', `${s.slug}.jpg`);
    await page.screenshot({ path: out, type: 'jpeg', quality: 85 });
    console.log('captured ' + path.relative(process.cwd(), out));
  }
  await browser.close();
  server.close();
})();
