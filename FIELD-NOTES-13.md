# FIELD NOTES 13 — Driving the surface from the CLI after the MCP drops out

Session: 2026-11-02 (late) into 2026-11-03 UTC. A VAN email edit that started with the
crab MCP attached and finished through `crab exec` / `crab run` / `crab repl`. This note
records only what the browser surface did and what it should do instead; the client-side
driver (PTY wrapper, JSON extraction, handle helpers) belongs with the skill.

## 1. A wedged host accepts connections and never answers

After a long session the host was still reported healthy by `crab status` (which reads
state), but every tool call failed identically:

```
crab: could not talk to the browser after 5 attempts: the request deadline expired;
its outcome is unknown. The connection is closed. Inspect the page before retrying
```

`crab doctor` connected fine and listed clients, so the socket and listener were healthy —
only tool execution was dead. Killing the app (`kill -9` on the `CrabApp` process; `TERM`
was ignored) and relaunching cleared it. Two restarts were needed: the first relaunch
crashed on its own, and `agent-surface.json` then named a dead pid ("That file is stale.
Relaunch crab-browser").

A wedged host should fail a cheap liveness probe and say so, rather than reporting
`health: healthy` while every call times out. `crab status` reading only on-disk state is
the reason this looked like a client problem for several attempts.

## 2. `crab repl` never prints tool results on a pipe

Piped (not a TTY), the repl emits the note line and the prompt, then nothing:

```
crab repl — type 'help', 'tools', or 'quit'.
crab> Titles, URLs and icon links are page-authored; tier, order and ids are browser state.
crab> 
```

The result JSON is buffered and only flushed when the process exits — which is why piping
a single command with `printf … | crab repl` *appears* to work: the shell closes stdin and
the buffer drains at exit. Held open, the caller waits forever.

On a PTY the same command streams the JSON immediately. stdout should be line-buffered (or
flushed after each result) so the repl is usable from a pipe, which is the natural way to
drive it programmatically.

## 3. A command over ~4 kB is silently truncated, and `\n` cannot be escaped

Two related parser limits, both hit while pushing a 12 kB editor model:

- Under a canonical-mode PTY the line discipline caps a line at ~4 kB. The command arrived
  cut short and the tool answered as if it had received a shorter value. Raw mode on the
  master fd removes the cap.
- `value="a\nb"` arrives as `a\nb` with the backslash eaten, so there is no way to send a
  newline inside a quoted value. A multi-line field (a plain-text alternative) cannot be
  written through the repl at all.

A `@file` argument, or a length-prefixed read from stdin, would make large and multi-line
values deliverable without the caller inventing an escaping scheme.

## 4. Every `crab exec` leaves a client registered

FIELD NOTES 12 §1 recorded idle MCP clients filling the four slots. The CLI has the same
shape: after roughly three `crab exec` calls, `crab status` showed the slots full of
`crab exec` entries with `pid unknown`, and new calls timed out. `crab doctor --reclaim
--all --yes` clears them, and the next call succeeds — until the slots fill again.

One-shot CLI calls should release their slot on exit, or the CLI should use a reserved
short-lived slot rather than competing with long-lived agents.

## 5. A narrow pane puts controls at negative x, where clicks are refused

With the pane at its default width the "Generate Plain Text Message" button reported
`box.x = -248`, i.e. entirely left of the viewport:

- `click` by handle → "covered at its centre"
- `click_at` → "x has an unsupported value: -145" (negative coordinates rejected)
- `scroll delta_x=±400` did not move it

`set_pane_width width=1280` re-laid the page out and the same button reported `x = 1009`,
after which a handle click worked. A refusal that names the cause ("element is outside the
viewport; widen the pane") would save the diagnosis; "covered at its centre" sends the
caller looking for an overlay that is not there.

## 6. `click` refuses a disabled control with the same message as an overlay

Ticking a terms checkbox is what enables the Schedule button, and until it is ticked every
attempt reports `disabled, covered at its centre`. The two conditions are distinguishable
inside the engine; the message should say which one it is. Clicking the control's `<label>`
(a real `label` element at positive coordinates) is what finally bound the checkbox —
`set_field` on the hidden input reported success and did not change the Angular model.

## Suggested fixes, in cost order

1. Flush `crab repl` output per result (or line-buffer stdout).
2. Release the client slot on `crab exec` exit.
3. Accept `@file` for long values; stop eating backslashes.
4. Split "disabled" from "covered" in click refusals; name off-viewport as off-viewport.
5. Have `crab status` probe the surface instead of reporting cached state as health.
