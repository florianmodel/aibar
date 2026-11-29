#!/usr/bin/env node
// render.mjs - render a deterministic HTML animation to MP4 + GIF.
//
// Usage:
//   node render.mjs <page.html> <out-basename> [--fps 25] [--width 960] [--scale 2] [--gif-limit-mb 8]
//
// The page must honour the capture contract when loaded with "?capture":
//   window.ready     Promise resolving when assets are loaded
//   window.DURATION  animation length in ms
//   window.renderAt(ms) synchronously sets the DOM to the frame at ms
//
// Zero dependencies: Chrome is driven over the DevTools protocol using Node's
// built-in WebSocket, and ffmpeg does the encoding.

import { spawn, execFile } from 'node:child_process';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import net from 'node:net';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { promisify } from 'node:util';

const execFileP = promisify(execFile);

const HERE = path.dirname(fileURLToPath(import.meta.url));
const CHROME = process.env.CHROME_PATH || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const FFMPEG = process.env.FFMPEG_PATH || '/opt/homebrew/bin/ffmpeg';
const VIEW_W = 1200;
const VIEW_H = Number(process.env.VIEW_H || 560);
const FALLBACK_FPS = 20;

// ---------- process-wide cleanup state ----------
let activeChrome = null;   // child process of Chrome
let activeWork = null;     // temp work dir (profile + frames)

function killChromeSync() {
  if (activeChrome && activeChrome.exitCode === null && activeChrome.signalCode === null) {
    try { process.kill(-activeChrome.pid, 'SIGKILL'); } catch {}
    try { activeChrome.kill('SIGKILL'); } catch {}
  }
}

function removeWorkSync() {
  if (activeWork) {
    try { fs.rmSync(activeWork, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); } catch {}
  }
}

process.on('SIGINT', () => {
  killChromeSync();
  removeWorkSync();
  process.exit(130);
});
process.on('SIGTERM', () => {
  killChromeSync();
  removeWorkSync();
  process.exit(143);
});

// ---------- args ----------
function usage(msg) {
  if (msg) console.error(`error: ${msg}`);
  console.error('usage: node render.mjs <page.html> <out-basename> [--fps 25] [--width 960] [--scale 2] [--gif-limit-mb 8]');
  process.exit(2);
}

function parseArgs(argv) {
  const opts = { fps: 25, width: 960, scale: 2, gifLimitMb: 8 };
  const pos = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a.startsWith('--')) {
      const key = a.slice(2);
      const val = argv[++i];
      if (val === undefined) usage(`missing value for --${key}`);
      switch (key) {
        case 'fps': opts.fps = Number(val); break;
        case 'width': opts.width = Number(val); break;
        case 'scale': opts.scale = Number(val); break;
        case 'gif-limit-mb': opts.gifLimitMb = Number(val); break;
        default: usage(`unknown option --${key}`);
      }
    } else {
      pos.push(a);
    }
  }
  if (pos.length !== 2) usage('expected <page.html> <out-basename>');
  const [page, out] = pos;
  for (const [k, v] of [['fps', opts.fps], ['width', opts.width], ['scale', opts.scale], ['gif-limit-mb', opts.gifLimitMb]]) {
    if (!Number.isFinite(v) || v <= 0) usage(`--${k} must be a positive number`);
  }
  if (!Number.isInteger(opts.width)) usage('--width must be an integer');
  return { ...opts, page, out };
}

// ---------- helpers ----------
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function freePort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.on('error', reject);
    srv.listen(0, '127.0.0.1', () => {
      const { port } = srv.address();
      srv.close(() => resolve(port));
    });
  });
}

function fileSizeMb(p) {
  return fs.statSync(p).size / (1024 * 1024);
}

async function ffmpeg(args) {
  try {
    await execFileP(FFMPEG, ['-hide_banner', '-loglevel', 'error', '-y', ...args], { maxBuffer: 64 * 1024 * 1024 });
  } catch (e) {
    throw new Error(`ffmpeg failed: ${(e.stderr || e.message).toString().trim()}`);
  }
}

// ---------- Chrome + CDP ----------
function launchChrome(port, profileDir, scale) {
  const child = spawn(CHROME, [
    '--headless=new',
    `--remote-debugging-port=${port}`,
    `--user-data-dir=${profileDir}`,
    '--hide-scrollbars',
    `--force-device-scale-factor=${scale}`,
    `--window-size=${VIEW_W},${VIEW_H}`,
    '--disable-gpu',
    '--no-first-run',
    'about:blank',
  ], {
    stdio: ['ignore', 'ignore', 'pipe'],
    detached: true, // own process group, so the whole Chrome tree can be killed
  });
  let stderr = '';
  child.stderr.on('data', (d) => {
    stderr += d;
    if (stderr.length > 20000) stderr = stderr.slice(-10000);
  });
  child.stderrTail = () => stderr.slice(-2000);
  return child;
}

async function waitForPageTarget(port, child, timeoutMs = 30000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (child.exitCode !== null) {
      throw new Error(`Chrome exited early (code ${child.exitCode}): ${child.stderrTail()}`);
    }
    try {
      const res = await fetch(`http://127.0.0.1:${port}/json/list`);
      if (res.ok) {
        const targets = await res.json();
        const page = targets.find((t) => t.type === 'page' && t.webSocketDebuggerUrl);
        if (page) return page;
      }
    } catch {
      // not up yet
    }
    await sleep(150);
  }
  throw new Error(`timed out waiting for Chrome DevTools on port ${port}`);
}

class CDP {
  constructor(url) {
    this.url = url;
    this.nextId = 1;
    this.pending = new Map();
    this.waiters = [];
  }

  open() {
    return new Promise((resolve, reject) => {
      this.ws = new WebSocket(this.url);
      this.ws.onopen = () => resolve();
      this.ws.onerror = () => reject(new Error(`WebSocket error connecting to ${this.url}`));
      this.ws.onclose = () => {
        for (const p of this.pending.values()) p.reject(new Error('DevTools connection closed'));
        this.pending.clear();
      };
      this.ws.onmessage = (ev) => {
        const msg = JSON.parse(String(ev.data));
        if (msg.id !== undefined) {
          const p = this.pending.get(msg.id);
          if (!p) return;
          this.pending.delete(msg.id);
          if (msg.error) p.reject(new Error(`${p.method}: ${msg.error.message}`));
          else p.resolve(msg.result);
        } else if (msg.method) {
          const idx = this.waiters.findIndex((w) => w.method === msg.method);
          if (idx >= 0) {
            const [w] = this.waiters.splice(idx, 1);
            clearTimeout(w.timer);
            w.resolve(msg.params);
          }
        }
      };
    });
  }

  send(method, params = {}) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject, method });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }

  waitEvent(method, timeoutMs = 30000) {
    return new Promise((resolve, reject) => {
      const waiter = { method, resolve, reject, timer: null };
      waiter.timer = setTimeout(() => {
        this.waiters = this.waiters.filter((w) => w !== waiter);
        reject(new Error(`timed out waiting for ${method}`));
      }, timeoutMs);
      this.waiters.push(waiter);
    });
  }

  async evaluate(expression, { awaitPromise = false } = {}) {
    const r = await this.send('Runtime.evaluate', { expression, awaitPromise, returnByValue: true });
    if (r.exceptionDetails) {
      const d = r.exceptionDetails;
      throw new Error(`evaluate failed (${expression.slice(0, 80)}): ${d.exception?.description || d.text}`);
    }
    return r.result.value;
  }

  close() {
    try { this.ws?.close(); } catch {}
  }
}

// ---------- frame capture ----------
async function captureFrames(cdp, duration, fps, dir) {
  await fsp.mkdir(dir, { recursive: true });
  const n = Math.floor((duration / 1000) * fps);
  if (n < 1) throw new Error(`no frames to render (DURATION=${duration}ms at ${fps} fps)`);
  for (let i = 0; i < n; i++) {
    const ms = (i * 1000) / fps;
    await cdp.evaluate(`window.renderAt(${ms})`);
    await cdp.evaluate('new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))', { awaitPromise: true });
    const shot = await cdp.send('Page.captureScreenshot', { format: 'png' });
    await fsp.writeFile(path.join(dir, `f${String(i).padStart(5, '0')}.png`), Buffer.from(shot.data, 'base64'));
    if ((i + 1) % 25 === 0 || i + 1 === n) console.log(`  frame ${i + 1}/${n} (${ms.toFixed(1)} ms)`);
  }
  return n;
}

// ---------- encoding ----------
async function encodeMp4(framesDir, fps, width, outFile) {
  await ffmpeg([
    '-framerate', String(fps),
    '-i', path.join(framesDir, 'f%05d.png'),
    '-vf', `scale=${width * 2}:-2:flags=lanczos`,
    '-c:v', 'libx264',
    '-pix_fmt', 'yuv420p',
    '-crf', '18',
    outFile,
  ]);
}

async function encodeGif(framesDir, fps, width, paletteFile, outFile) {
  const pattern = path.join(framesDir, 'f%05d.png');
  const scale = `scale=${width}:-2:flags=lanczos`;
  // pass 1: palette from the scaled frames
  await ffmpeg([
    '-framerate', String(fps),
    '-i', pattern,
    '-vf', `${scale},palettegen=stats_mode=diff:max_colors=256`,
    paletteFile,
  ]);
  // pass 2: apply palette
  await ffmpeg([
    '-framerate', String(fps),
    '-i', pattern,
    '-i', paletteFile,
    '-lavfi', `${scale} [x]; [x][1:v] paletteuse=dither=sierra2_4a:diff_mode=rectangle`,
    '-loop', '0',
    outFile,
  ]);
}

// ---------- main ----------
async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const pagePath = path.resolve(opts.page);
  if (!fs.existsSync(pagePath)) usage(`page not found: ${pagePath}`);
  if (!fs.existsSync(CHROME)) throw new Error(`Chrome not found at ${CHROME} (set CHROME_PATH)`);
  if (!fs.existsSync(FFMPEG)) throw new Error(`ffmpeg not found at ${FFMPEG} (set FFMPEG_PATH)`);

  const outBase = path.resolve(opts.out);
  await fsp.mkdir(path.dirname(outBase), { recursive: true });
  const mp4Path = `${outBase}.mp4`;
  const gifPath = `${outBase}.gif`;
  const gifFallbackPath = `${outBase}-${FALLBACK_FPS}fps.gif`;

  // Temp work dir lives inside gifdemo and is removed on every exit path.
  const workDir = await fsp.mkdtemp(path.join(HERE, '.work-'));
  activeWork = workDir;
  let cdp = null;
  let chrome = null;

  try {
    const port = await freePort();
    chrome = launchChrome(port, path.join(workDir, 'profile'), opts.scale);
    activeChrome = chrome;
    const target = await waitForPageTarget(port, chrome);

    cdp = new CDP(target.webSocketDebuggerUrl);
    await cdp.open();
    await cdp.send('Page.enable');
    await cdp.send('Emulation.setDeviceMetricsOverride', {
      width: VIEW_W,
      height: VIEW_H,
      deviceScaleFactor: opts.scale,
      mobile: false,
    });

    const pageUrl = `${pathToFileURL(pagePath).href}?capture`;
    const loaded = cdp.waitEvent('Page.loadEventFired');
    await cdp.send('Page.navigate', { url: pageUrl });
    await loaded;

    const duration = await cdp.evaluate('window.ready.then(()=>window.DURATION)', { awaitPromise: true });
    if (typeof duration !== 'number' || !(duration > 0)) {
      throw new Error(`window.DURATION is not a positive number (got ${JSON.stringify(duration)})`);
    }
    const hasRender = await cdp.evaluate('typeof window.renderAt === "function"');
    if (!hasRender) throw new Error('page does not define window.renderAt');

    console.log(`page: ${pagePath}`);
    console.log(`duration: ${duration} ms, viewport ${VIEW_W}x${VIEW_H} @${opts.scale}x`);

    // MP4 + GIF at the requested fps
    const framesDir = path.join(workDir, `frames-${opts.fps}`);
    const n = await captureFrames(cdp, duration, opts.fps, framesDir);
    console.log(`rendered ${n} frames at ${opts.fps} fps`);

    await encodeMp4(framesDir, opts.fps, opts.width, mp4Path);
    await encodeGif(framesDir, opts.fps, opts.width, path.join(workDir, 'palette-main.png'), gifPath);

    console.log(`MP4: ${mp4Path} (${fileSizeMb(mp4Path).toFixed(2)} MB, ${n} frames)`);
    const gifMb = fileSizeMb(gifPath);
    console.log(`GIF: ${gifPath} (${gifMb.toFixed(2)} MB, ${n} frames @ ${opts.fps} fps)`);

    // Size fallback: re-render at 20 fps (a real re-capture, not a re-timed copy)
    if (gifMb > opts.gifLimitMb) {
      console.log(`GIF is over ${opts.gifLimitMb} MB, trying ${FALLBACK_FPS} fps`);
      const fbDir = path.join(workDir, `frames-${FALLBACK_FPS}`);
      const nFb = await captureFrames(cdp, duration, FALLBACK_FPS, fbDir);
      await encodeGif(fbDir, FALLBACK_FPS, opts.width, path.join(workDir, 'palette-fb.png'), gifFallbackPath);
      console.log(`GIF: ${gifFallbackPath} (${fileSizeMb(gifFallbackPath).toFixed(2)} MB, ${nFb} frames @ ${FALLBACK_FPS} fps)`);
    }
  } finally {
    if (cdp) cdp.close();
    if (chrome && chrome.exitCode === null && chrome.signalCode === null) {
      await new Promise((resolve) => {
        const t = setTimeout(resolve, 3000);
        chrome.once('exit', () => { clearTimeout(t); resolve(); });
        try { process.kill(-chrome.pid, 'SIGKILL'); } catch {}
        try { chrome.kill('SIGKILL'); } catch {}
      });
    }
    activeChrome = null;
    removeWorkSync();
    activeWork = null;
  }
}

main().then(
  () => process.exit(0),
  (err) => {
    console.error(`error: ${err.message}`);
    process.exit(1);
  },
);
