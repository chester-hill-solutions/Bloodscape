#!/usr/bin/env node
// The witness page, served on loopback for the window battery (`wave1-window.sh`).
//
// The page is the *oracle* for anything about real input: it records `isTrusted` on every click and every key
// phase, and logs document-level key events as well, so "delivered to the wrong element" stays distinguishable
// from "never delivered at all". It also retitles itself about 1.5 s after load, so a title *change* can be
// observed live instead of being confused with the title arriving along with the navigation.
//
//   node fixture/serve.mjs [portfile]
//
// Binds 127.0.0.1 on an ephemeral port — so two batteries can run without fighting over one number — and writes
// the chosen port to `portfile` as a single line. A caller waits for the *file*, not for stdout: the stdout of a
// background job is easy to miss and awkward to poll, and a caller that guesses a fixed port is a caller that
// eventually drives a server somebody else started.
//
// Any path serves the page. The battery navigates somewhere specific and does not care which path it asked for.

import { createServer } from "node:http";
import { readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const page = readFileSync(join(dirname(fileURLToPath(import.meta.url)), "index.html"));
const portFile = process.argv[2];

const server = createServer((_req, res) => {
  res.writeHead(200, { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" });
  res.end(page);
});

server.listen(0, "127.0.0.1", () => {
  const { port } = server.address();
  if (portFile) writeFileSync(portFile, String(port));
  console.log(`fixture on http://127.0.0.1:${port}/`);
});
