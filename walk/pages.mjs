// walk/pages.mjs: opens each tool's page as a person would see it, in headless
// Chrome, recording a 1280x720 video and a screenshot of its first screen.
//
//   node pages.mjs <out-dir> <tool>...
//
// Each tool's page server must be running: its entry is
// <state>/<tool>/live/serve.json (state: an absolute $XDG_STATE_HOME, else
// ~/.local/state), whose url carries the page's first-load token. For each
// tool it writes <out-dir>/<tool>.png, <tool>.webm and <tool>.log (the page's
// errors and refused requests) and <tool>.txt (the text it showed), prints one
// line, and writes pages.json. A page that doesn't load, answers an error,
// shows nothing, or whose own server refuses one of its requests (4xx, 5xx)
// fails; every page is opened and recorded first, then each failure's line
// goes to <out-dir>/failed.txt and the exit code is 1.
//
// playwright-core comes from $WALK_PLAYWRIGHT (its index.mjs) or the module
// path; Chrome from $WALK_CHROME or playwright's chrome channel. Chrome takes
// --use-mock-keychain --password-store=basic, so it never asks for a keychain.
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { isAbsolute, join } from 'node:path';
import { pathToFileURL } from 'node:url';

const [outDir, ...tools] = process.argv.slice(2);
if (!outDir || tools.length === 0) {
  console.error('usage: node pages.mjs <out-dir> <tool>...');
  process.exit(2);
}

const W = 1280;
const H = 720;
const LOAD_MS = 30000;
const SETTLE_MS = 4000;

const pw = await import(process.env.WALK_PLAYWRIGHT ? pathToFileURL(process.env.WALK_PLAYWRIGHT).href : 'playwright-core');
const chromium = pw.chromium ?? pw.default.chromium;

const stateRoot = isAbsolute(process.env.XDG_STATE_HOME || '') ? process.env.XDG_STATE_HOME : join(homedir(), '.local', 'state');

// pageURL: the entry's url (with ?t= for the first load), else its loopback
// address with the token.
function pageURL(tool) {
  const file = join(stateRoot, tool, 'live', 'serve.json');
  if (!existsSync(file)) throw new Error(`${tool} has no page entry at ${file}`);
  const e = JSON.parse(readFileSync(file, 'utf8'));
  if (e.url) return e.url;
  const base = e.local || e.base;
  if (!base) throw new Error(`${tool}'s page entry names no address`);
  return e.token ? `${base}/?t=${encodeURIComponent(e.token)}` : `${base}/`;
}

mkdirSync(outDir, { recursive: true });
rmSync(join(outDir, 'failed.txt'), { force: true });
// Anything that stops the script itself (Chrome won't start, video can't be
// recorded) still leaves its one line for the walk.
const stopped = (e) => {
  const line = `pages.mjs stopped: ${String((e && e.message) || e).split('\n')[0]}`;
  console.error(String((e && e.stack) || e));
  writeFileSync(join(outDir, 'failed.txt'), line + '\n');
  process.exit(1);
};
process.on('uncaughtException', stopped);
process.on('unhandledRejection', stopped);
const browser = await chromium.launch({
  headless: true,
  ...(process.env.WALK_CHROME ? { executablePath: process.env.WALK_CHROME } : { channel: 'chrome' }),
  args: ['--use-mock-keychain', '--password-store=basic'],
});

const results = [];
for (const tool of tools) {
  const r = { tool, ok: false, url: '', status: 0, title: '', text: '', errors: [], refused: [], why: '' };
  const videoDir = join(outDir, `.video-${tool}`);
  const ctx = await browser.newContext({
    viewport: { width: W, height: H },
    recordVideo: { dir: videoDir, size: { width: W, height: H } },
  });
  const page = await ctx.newPage();
  page.on('pageerror', (e) => r.errors.push(String(e)));
  // A request the page's own server refuses is something the person sees
  // broken on the page (muster's bar says "404 page not found"): it fails
  // the page. Other origins' answers are not the tool's.
  let origin = '';
  page.on('response', (resp) => {
    if (resp.status() < 400) return;
    try {
      const u = new URL(resp.url());
      if (origin && u.origin === origin) r.refused.push(`${resp.status()} ${u.pathname}`);
    } catch {}
  });
  page.on('console', (m) => {
    if (m.type() === 'error') r.errors.push(`console: ${m.text()}`);
  });
  try {
    r.url = pageURL(tool);
    origin = new URL(r.url).origin;
    const resp = await page.goto(r.url, { waitUntil: 'load', timeout: LOAD_MS });
    r.status = resp ? resp.status() : 0;
    // Pages keep an event stream open, so the network never goes idle: give
    // the first screen a moment to draw instead.
    await page.waitForTimeout(SETTLE_MS);
    r.title = await page.title();
    const text = (await page.evaluate(() => (document.body ? document.body.innerText : ''))).trim();
    // The whole text the page showed, for collect's token check.
    writeFileSync(join(outDir, `${tool}.txt`), text + '\n');
    r.text = text.slice(0, 400);
    await page.screenshot({ path: join(outDir, `${tool}.png`) });
    if (r.status >= 400) r.why = `${tool}'s page answered ${r.status}`;
    else if (!r.text) r.why = `${tool}'s page loaded but showed nothing`;
    else if (r.refused.length) r.why = `${tool}'s page opened, but its server refused ${[...new Set(r.refused)].join(', ')}`;
    else r.ok = true;
  } catch (e) {
    r.why = `${tool}'s page didn't open: ${String(e.message || e).split('\n')[0]}`;
    await page.screenshot({ path: join(outDir, `${tool}.png`) }).catch(() => {});
  }
  const video = page.video();
  await ctx.close();
  if (video) {
    try {
      renameSync(await video.path(), join(outDir, `${tool}.webm`));
    } catch {}
  }
  rmSync(videoDir, { recursive: true, force: true });
  const log = [...r.refused.map((x) => `refused: ${x}`), ...r.errors];
  writeFileSync(join(outDir, `${tool}.log`), log.join('\n') + (log.length ? '\n' : ''));
  // The url's token is the page's key: keep it out of the evidence.
  r.url = r.url.replace(/([?&]t=)[^&#]*/, '$1…');
  results.push(r);
  const first = r.text.split('\n')[0].slice(0, 80);
  console.log(r.ok ? `page ok: ${tool} (${r.title || 'no title'}): ${first}` : `page FAILED: ${r.why}`);
}
await browser.close();

writeFileSync(join(outDir, 'pages.json'), JSON.stringify(results, null, 2) + '\n');
// Every page was opened and recorded before any failure is reported.
const failed = results.filter((r) => !r.ok);
if (failed.length) {
  writeFileSync(join(outDir, 'failed.txt'), failed.map((r) => r.why).join('; ') + '\n');
  process.exit(1);
}
