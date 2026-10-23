#!/usr/bin/env node
// cdp-drive.mjs — drive a running crab CEF build over the Chrome DevTools Protocol.
//
// This is the page-level half of the agent surface (AGENT-SURFACE.md §1) exercised for real:
// it enumerates targets, navigates, extracts content, reads the accessibility tree, and
// screenshots — using nothing but Node's built-in `fetch` and global `WebSocket`, so the
// demonstration has no dependencies and nothing to install.
//
// Usage:
//   node cdp-drive.mjs [url] [--out shot.png] [--target <id|index>]
//
// NOTE (spike finding, ARCHITECTURE.md "Spike results"): CEF binds the CDP listener to IPv6
// loopback only. Point CDP_ENDPOINT at `http://[::1]:9222`, NOT `127.0.0.1:9222` — on a dev
// machine that address is frequently already owned by a real Chrome, and you would silently
// be driving the wrong browser.

const ENDPOINT = process.env.CDP_ENDPOINT ?? 'http://[::1]:9222';
const TIMEOUT_MS = 20_000;

// ---------------------------------------------------------------- CDP plumbing

class CDP {
  constructor(url) {
    this.url = url;
    this.nextId = 1;
    this.pending = new Map();
    this.listeners = new Map();
  }

  async connect() {
    this.ws = new WebSocket(this.url);
    await new Promise((resolve, reject) => {
      const t = setTimeout(() => reject(new Error('websocket open timed out')), TIMEOUT_MS);
      this.ws.addEventListener('open', () => { clearTimeout(t); resolve(); }, { once: true });
      this.ws.addEventListener('error', (e) => { clearTimeout(t); reject(new Error('websocket error: ' + (e.message ?? e.type))); }, { once: true });
    });
    this.ws.addEventListener('message', (ev) => this.#onMessage(ev));
    return this;
  }

  #onMessage(ev) {
    const text = typeof ev.data === 'string' ? ev.data : Buffer.from(ev.data).toString('utf8');
    const msg = JSON.parse(text);
    if (msg.id !== undefined) {
      const p = this.pending.get(msg.id);
      if (!p) return;
      this.pending.delete(msg.id);
      msg.error ? p.reject(new Error(`${msg.error.message} (${msg.error.code})`)) : p.resolve(msg.result);
    } else if (msg.method) {
      for (const fn of this.listeners.get(msg.method) ?? []) fn(msg.params);
    }
  }

  send(method, params = {}, timeoutMs = TIMEOUT_MS) {
    const id = this.nextId++;
    const payload = JSON.stringify({ id, method, params });
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => { this.pending.delete(id); reject(new Error(`${method} timed out`)); }, timeoutMs);
      this.pending.set(id, {
        resolve: (v) => { clearTimeout(t); resolve(v); },
        reject: (e) => { clearTimeout(t); reject(e); },
      });
      this.ws.send(payload);
    });
  }

  /// Waits for one event. **Has a timeout**, because some navigations legitimately never
  /// produce the event you are waiting for — navigating to a download URL never fires
  /// `Page.loadEventFired`, and the first version of this hung forever rather than saying so.
  once(method, timeoutMs = TIMEOUT_MS) {
    return new Promise((resolve, reject) => {
      const listeners = this.listeners.get(method) ?? new Set();
      this.listeners.set(method, listeners);
      const fn = (params) => {
        listeners.delete(fn);
        clearTimeout(timer);
        resolve(params);
      };
      const timer = setTimeout(() => {
        listeners.delete(fn);
        reject(new Error(`${method} never fired within ${timeoutMs}ms`));
      }, timeoutMs);
      listeners.add(fn);
    });
  }

  close() { try { this.ws.close(); } catch {} }
}

// ---------------------------------------------------------------- helpers

const log = (...a) => console.log(...a);
const rule = (t) => log(`\n\x1b[1m${t}\x1b[0m`);

// A deliberately crude "distilled DOM": what an agent would want to read, not the raw markup.
// A real implementation belongs in the browser (§3 of AGENT-SURFACE.md, "distilled_dom"),
// not in the client — this only exists to show the shape.
const DISTILL = `(() => {
  const clone = document.cloneNode(true);
  clone.querySelectorAll('script,style,noscript,svg,template').forEach(n => n.remove());
  const main = clone.querySelector('main,article,[role=main]') ?? clone.body;
  const text = (main?.innerText ?? '')
    .split('\\n').map(s => s.trim()).filter(Boolean).join('\\n');
  return JSON.stringify({
    title: document.title,
    url: location.href,
    lang: document.documentElement.lang || null,
    headings: [...document.querySelectorAll('h1,h2,h3')].slice(0, 12).map(h => h.tagName + ': ' + h.innerText.trim()).filter(s => s.length > 4),
    links: document.querySelectorAll('a[href]').length,
    forms: document.querySelectorAll('form').length,
    textLength: text.length,
    text
  });
})()`;

async function main() {
  // Parsed by hand. The previous version used `argv.find((a, i) => ... i !== outIdx + 1)`,
  // which — with no `--out` — compared against index 0 and therefore *silently discarded the
  // URL*, skipping navigation while still reporting success. Explicit parsing removes the
  // possibility.
  const args = process.argv.slice(2);
  let outFile = null;
  let url = null;
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--out') { outFile = args[++i]; continue; }
    if (args[i].startsWith('--')) continue;
    url = args[i];
  }

  rule('1. Discover targets');
  const targets = await (await fetch(`${ENDPOINT}/json`)).json();
  const version = await (await fetch(`${ENDPOINT}/json/version`)).json();
  log(`   endpoint   : ${ENDPOINT}`);
  log(`   browser    : ${version.Browser}`);
  log(`   protocol   : ${version['Protocol-Version']}`);
  log(`   targets    : ${targets.length}`);
  for (const [i, t] of targets.entries()) log(`     [${i}] ${t.type.padEnd(6)} ${JSON.stringify(t.title).slice(0, 34).padEnd(36)} ${t.url.slice(0, 46)}`);

  const page = targets.find((t) => t.type === 'page');
  if (!page) throw new Error('no page target found');

  rule('2. Attach');
  const cdp = await new CDP(page.webSocketDebuggerUrl).connect();
  log(`   attached to ${page.id}`);
  await cdp.send('Page.enable');
  await cdp.send('Runtime.enable');
  log('   Page.enable + Runtime.enable ok');

  if (url) {
    rule(`3. Navigate -> ${url}`);
    const loaded = cdp.once('Page.loadEventFired', 15_000);
    await cdp.send('Page.navigate', { url });
    try {
      await loaded;
      log('   loadEventFired');
    } catch (e) {
      // Expected for a download: the response is never rendered, so there is no load event.
      log(`   no load event (${e.message}) — normal if this URL is a download`);
    }
  } else {
    rule('3. Navigate: skipped (no URL argument)');
  }

  rule('4. Read the page (agent-style extraction)');
  const { result } = await cdp.send('Runtime.evaluate', { expression: DISTILL, returnByValue: true });
  const d = JSON.parse(result.value);
  log(`   title      : ${d.title}`);
  log(`   url        : ${d.url}`);
  log(`   lang       : ${d.lang}`);
  log(`   headings   : ${d.headings.length}`);
  for (const h of d.headings.slice(0, 5)) log(`     · ${h.slice(0, 74)}`);
  log(`   links      : ${d.links}    forms: ${d.forms}`);
  log(`   textLength : ${d.textLength}`);
  log(`   text head  : ${JSON.stringify(d.text.slice(0, 150))}`);

  rule('5. Accessibility tree (the actionable addressing scheme)');
  // Scoped, not whole-document. A full AX tree over a large article is tens of thousands of
  // nodes and seconds of work — so an agent-facing implementation must fetch a *subtree*
  // (or a filtered, interactive-only view), ideally in the browser where it can be cached.
  // Requesting the whole tree per call is the anti-pattern.
  let ax;
  try {
    ax = await cdp.send('Accessibility.getFullAXTree', { depth: 4 }, 60_000);
  } catch (e) {
    log(`   full tree unavailable (${e.message}) — this is why the tree must be scoped`);
    ax = { nodes: [] };
  }
  const roles = {};
  for (const n of ax.nodes) {
    const r = n.role?.value ?? 'unknown';
    roles[r] = (roles[r] ?? 0) + 1;
  }
  const named = ax.nodes.filter((n) => n.name?.value).length;
  log(`   nodes      : ${ax.nodes.length} (depth-limited)   with accessible name: ${named}`);
  log(`   top roles  : ${Object.entries(roles).sort((a, b) => b[1] - a[1]).slice(0, 8).map(([k, v]) => `${k}=${v}`).join('  ')}`);
  const handles = ax.nodes.filter((n) => typeof n.backendDOMNodeId === 'number');
  const interactive = handles.filter((n) => ['button', 'link', 'textbox', 'checkbox', 'menuitem'].includes(n.role?.value));
  log(`   nodes with backendDOMNodeId (clickable by handle): ${handles.length}   of which interactive: ${interactive.length}`);
  if (interactive.length) {
    const sample = interactive.slice(0, 3).map((n) => `${n.role.value}(${n.backendDOMNodeId})=${JSON.stringify(n.name?.value ?? '').slice(0, 28)}`);
    log(`   sample     : ${sample.join('  ')}`);
  }

  rule('6. Screenshot');
  const shot = await cdp.send('Page.captureScreenshot', { format: 'png' });
  const bytes = Buffer.from(shot.data, 'base64');
  if (outFile) {
    const { writeFile } = await import('node:fs/promises');
    await writeFile(outFile, bytes);
    log(`   wrote ${outFile} (${(bytes.length / 1024).toFixed(0)} KB)`);
  } else {
    log(`   captured ${(bytes.length / 1024).toFixed(0)} KB (pass --out <file> to save)`);
  }

  cdp.close();
  log('\n\x1b[32mok\x1b[0m — an external agent drove this browser over CDP with no dependencies.\n');
}

main().catch((e) => { console.error(`\n\x1b[31mfailed\x1b[0m: ${e.message}\n`); process.exit(1); });
