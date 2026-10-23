#!/usr/bin/env node
// One MCP session against a *running* crab, over the authorized stdio surface (tier 1).
//
// Deliberately one-shot per invocation, and deliberately not a framework: a gate walk wants one readable
// transcript per step, and a long-lived multiplexed session would make each step's output a slice of a
// stream rather than a thing a person can read and judge. `script` mode exists for the opposite need — the
// same session, several calls, printed one after another.
//
//   probe.mjs init
//   probe.mjs list
//   probe.mjs call open_tab '{"url":"http://127.0.0.1:8765/"}'
//   probe.mjs script steps.json
//
// `--mcp <path>` overrides the proxy; the default is `<this checkout>/.build/debug/crab-mcp`.
//
// `crab-mcp` is a thin stdio↔socket proxy: it frames JSON-RPC as one object per line and finds the browser
// through agent-surface.json. This speaks that framing and nothing else.

import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join, resolve } from "node:path";

// Default to the build in *this* checkout rather than to the current directory. This file lives at
// spike/tools/probe.mjs, so a caller gets the right proxy without spelling out --mcp from wherever it happens to
// be standing — which matters, because the window battery invokes it from several working directories.
const REPO = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..");

const argv = process.argv.slice(2);
let mcpPath = join(REPO, ".build/debug/crab-mcp");
const rest = [];
for (let i = 0; i < argv.length; i++) {
  if (argv[i] === "--mcp") mcpPath = argv[++i];
  else rest.push(argv[i]);
}
const [cmd, ...cmdArgs] = rest;

const child = spawn(mcpPath, [], { stdio: ["pipe", "pipe", "pipe"] });
child.stderr.on("data", (d) => process.stderr.write(`[crab-mcp] ${d}`));
child.on("error", (e) => { console.error(`cannot spawn ${mcpPath}: ${e.message}`); process.exit(1); });

let buffer = "";
const pending = new Map();
child.stdout.on("data", (d) => {
  buffer += d.toString();
  let nl;
  while ((nl = buffer.indexOf("\n")) >= 0) {
    const line = buffer.slice(0, nl).trim();
    buffer = buffer.slice(nl + 1);
    if (!line) continue;
    let msg;
    try { msg = JSON.parse(line); } catch { console.log("(non-JSON line) " + line); continue; }
    if (msg.id !== undefined && pending.has(msg.id)) { pending.get(msg.id)(msg); pending.delete(msg.id); }
    else console.log("(unsolicited) " + JSON.stringify(msg));
  }
});

let nextId = 1;
function send(method, params) {
  const id = nextId++;
  const req = { jsonrpc: "2.0", id, method };
  if (params !== undefined) req.params = params;
  child.stdin.write(JSON.stringify(req) + "\n");
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`timed out waiting for ${method}`)), 90_000);
    pending.set(id, (m) => { clearTimeout(timer); resolve(m); });
  });
}
function notify(method, params) {
  const req = { jsonrpc: "2.0", method };
  if (params !== undefined) req.params = params;
  child.stdin.write(JSON.stringify(req) + "\n");
}

const INIT = { protocolVersion: "2024-11-05", capabilities: {}, clientInfo: { name: "gate-probe", version: "0" } };

function printCall(response) {
  if (response.error) { console.log("RPC ERROR " + JSON.stringify(response.error)); return; }
  const result = response.result ?? {};
  const content = result.content ?? [];
  const text = content.filter((c) => c.type === "text").map((c) => c.text).join("\n");
  if (result.isError === true) console.log("TOOL ERROR: " + text);
  else if (text) console.log(text);
  else console.log(JSON.stringify(result, null, 2));
}

async function main() {
  const init = await send("initialize", INIT);
  if (cmd === "init") { console.log(JSON.stringify(init.result ?? init, null, 2)); return; }
  notify("notifications/initialized");

  if (cmd === "list") {
    const r = await send("tools/list", {});
    const tools = (r.result?.tools) ?? [];
    console.log(`${tools.length} tools:`);
    for (const t of tools) console.log(`  ${t.name}`);
    return;
  }

  if (cmd === "call") {
    const [tool, argsJSON] = cmdArgs;
    if (!tool) throw new Error("call needs a tool name");
    const r = await send("tools/call", { name: tool, arguments: argsJSON ? JSON.parse(argsJSON) : {} });
    printCall(r);
    return;
  }

  if (cmd === "script") {
    const steps = JSON.parse(readFileSync(cmdArgs[0], "utf8"));
    for (const step of steps) {
      console.log(`\n── ${step.name} ${step.arguments ? JSON.stringify(step.arguments) : ""}`);
      const r = await send("tools/call", { name: step.name, arguments: step.arguments ?? {} });
      printCall(r);
    }
    return;
  }

  console.error("usage: probe.mjs [--mcp PATH] init|list|call <tool> '<json>'|script <file>");
  process.exitCode = 2;
}

main()
  .catch((e) => { console.error(String(e.message ?? e)); process.exitCode = 1; })
  .finally(() => { child.stdin.end(); setTimeout(() => process.exit(process.exitCode ?? 0), 150); });
