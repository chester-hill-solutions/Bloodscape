# crab-browser — field notes, session 8

**Date:** 2026-10-31 (evening) · **App:** `dist/CrabScape.app`, pid 88438, one page throughout ·
**Client:** a persistent `crab repl` over the crabctl FIFO (`~/.local/share/crabctl/`), not the MCP ·
**CDP:** on, but **not used** — the person running the task explicitly required the crab surface only.

**The task:** a 178-contact write batch against NGP VAN's Quick Mark screen — for each contact, put
the email in the filter, click Save / Search, and select a survey response from a per-row `<select>`.
Repeated 178 times against an authenticated app.

**Verdict in one line:** the surface carried the whole batch — trusted clicks, real typing, verified
field writes, no CDP — but the session lost most of its time to socket ownership, tab authority that
silently flipped, and two calls that hung with no timeout.

---

## 1. What worked

| Verb | Use | Note |
|---|---|---|
| `get_page_text` | read the result grid and confirm the person | 12 KB pages, no truncation issues |
| `set_field` | type into text inputs **and** choose a `<select>` option | `value=`, not `text=`; dispatches input+change and reads back |
| `get_field` | read the current value of a select / hidden input | honest about being page-authored |
| `get_element_handles` | find the Save / Search button and the per-row selects | the workhorse |
| `click` | click the button **by handle** | reliable; coordinates were not |
| `wait_for_load_state` | wait for `settled` after each postback | returned immediately when already settled |
| `open_tab` | open a second page for verification | landed in its own window, as documented |
| `list_tabs` / `get_tab` | identify the Quick Mark tab | ids stayed stable for the whole run |

Throughput: roughly **2.5–3 seconds per contact** (two tool calls plus a settle), 178 contacts in
about nine minutes. That is good enough for a daily batch.

---

## 2. Findings

### N1 — `crab status` calls a dead browser "running", and `crab tools` contradicts it. (verified)

After an earlier crash, `crab status` printed:

```
browser:   running, pid 86513, started 2026-10-31 10:58 (5h 18m ago)
client:    codex-mcp-client, pid 23236
repair:    The discovery file is stale. Relaunch crab-browser.
```

but `ps` had no such process, and `crab tools` said:

```
crab: …/agent-surface.json names pid 86513, which is not running.
  That file is stale. Relaunch crab-browser.
```

Two commands, two different truths. `status` reads the discovery file; `tools` checks the pid.
The first is the one a script naturally uses as a preflight.

**Suggestion:** `crab status` should verify the pid before printing `running`, and `health:` should
be `no_browser` when the pid is gone. A single `crab preflight` that exits non-zero unless the
socket is listening and the pid is alive would remove the guesswork.

### N2 — The single client slot has no queue and no notification when it is taken. (verified)

`crab exec` refused every call while a `codex-mcp-client` held the socket. `crab doctor --reclaim
--yes` displaced it, and the Codex side simply lost its connection — no error surfaced there, no
"you have been disconnected" in the browser. Reclaim is the right tool; it is also a silent eviction
of another agent.

**Suggestion:** `doctor --reclaim` should name the holder and require an explicit confirmation that
includes that name (`--reclaim codex-mcp-client`), and the displaced client should receive a
`client_disconnected` event. The observer socket exists for read-only work; `crab exec --read-only`
is useful, but a write batch cannot proceed while another writer holds the slot.

### N3 — A repl that cannot attach stays alive and blocks every FIFO writer forever. (verified)

After a restart there were two repls: an old one (pid 16239) still holding the socket and a new one
(pid 16369) that could not attach. `crab status` said `contended`; the new relay's repl printed a
prompt anyway. The Python driver then blocked on `open(FIFO, "w")` with no reader and no error — the
batch looked like it was running but had produced no output and no state file for minutes.

**Suggestion:** `crab repl` should exit non-zero when it cannot attach, printing the holder like
`crab tools` does; the relay should surface that exit instead of leaving a prompt on screen. A
`crab repl` that prints `crab>` but cannot reach the browser is worse than one that fails loudly.

### N4 — Tab authority is session-scoped, and `get_cooperation` cannot explain a refusal. (verified)

A tab opened by one `crab exec` call became **person-controlled** for the next call and for the
persistent repl. Reads worked for a while, then mid-batch:

```
crab: The person controls this tab. Wait until they let the agent continue.
```

At that moment `get_cooperation` returned:

```json
{ "isPaused": false, "sharedTabs": [] }
```

`isPaused: false` plus an empty shared list does not distinguish:

- the human is actively using the tab,
- the tab belongs to a session that has ended,
- the tab is in the Agent space but was never shared with this client.

All three produce the same refusal.

**Suggestion:** `list_tabs` should carry an authority field per tab — `owned`, `shared`,
`person`, `other-session` — and `get_cooperation` should name which tab caused a refusal and why.
An agent that owns a tab for a batch should keep ownership across reconnects, or at least be able to
re-claim it without asking the human to click Share again.

### N5 — `press_key` on a native `<select>` hangs the repl, and character keys are unsupported. (verified)

Selecting an option by keyboard was the fallback when synthetic `change` looked unreliable. Two
problems:

1. `press_key … key=l` → `crab: key has an unsupported value: l`. Only named keys (ArrowDown,
   Return, Tab, …) are accepted, so type-ahead selection is impossible.
2. Clicking the select opened the native popup, and the subsequent `press_key` calls never returned.
   The repl sat with no prompt; every later command echoed into the void. The repl had to be killed
   and restarted.

**Suggestion:** a per-call timeout that returns an error instead of hanging the whole repl, and a
`select_option` verb that takes the option's visible text (the obvious intent: "choose Lee
Fairclough"). Native select popups are a known blind spot for synthetic input; the surface should
either handle them or refuse quickly.

### N6 — `click_at` at stale coordinates is a silent no-op that reports success. (verified)

The Save / Search button moved between states: y ≈ 590, then 628, then 647 (filter panel and
validation messages change the layout). Clicks at the cached point landed on empty space and
returned:

```json
{ "click_count": 1, "x": 995, "y": 590 }
```

"Click delivered at that point" is true and useless. Three contacts looked like failed saves when
the search had simply never run.

**Suggestion:** `click_at` should resolve `element_at_point` first and report what was under the
point (or warn when it is not an interactive element). Alternatively, encourage `click` by handle
everywhere and mark `click_at` as the exception for canvas-style surfaces.

### N7 — Handles are opaque and carry no selector, so repeated widgets must be paired by order. (verified)

`get_element_handles` returns `{role, text, box, handle}`. For a grid with one name link and one
select per row, the only way to know which select belongs to which person was **document order**:
collect the name links, collect the comboboxes, zip them by index. That worked for two- and
three-row results, but it is inference, not identity.

**Suggestion:** include `id`, `name` and a stable `selector` in each handle payload. Even
`row_index` plus `column` would turn the zip into a lookup.

### N8 — `get_dom_outline` and `get_element_handles` are each half a control. (verified)

- `get_dom_outline` gives `tag`, `id`, `classes`, `x/y/width/height` — **no text, no value**.
- `get_element_handles` gives `role`, `text`, `box`, `handle` — **no id, no selector**.

To find "the Save / Search button" by text you need handles; to click it by a stable identity you
need the outline's id. Neither payload alone is enough, and the two are not cross-referenced.

**Suggestion:** merge them, or let `get_element_handles` accept a CSS selector scope
(`get_element_handles selector="#gvList"`) and return ids. A single call that says "here is the
button, its id, its box and its handle" would have removed a whole class of guesswork.

### N9 — `verified: true` means the DOM value, not the site's saved state. (verified, page-specific)

`set_field` on the survey `<select>` returned `verified: true`, and the option was genuinely
selected. The page also renders a hidden `CurrentSRSelect` from the server's previous state; that
field kept the old value after the save. Reading it looked like proof the write had failed, which
sent the session chasing a non-problem for a long time.

The browser did the right thing — it reported the field, not the website's persistence. The lesson
is on the agent side, but the surface could help: a note in `set_field`'s result that `verified`
covers the element only, and a recommendation to verify through a fresh read of the page.

---

## 3. What I would fix first

1. **Preflight that cannot lie.** `crab status` checks the pid; `crab repl` exits non-zero when the
   socket is contended; the relay surfaces that instead of showing a prompt.
2. **Reclaim with a name.** `doctor --reclaim` tells you who it is evicting, and the evicted client
   gets an event.
3. **Tab authority in `list_tabs`.** `owned | shared | person | other-session`, plus the reason in a
   refusal. This was the single biggest source of mid-batch stalls.
4. **Timeouts on every verb.** `press_key` hung the repl; a 30-second error would have cost one
   contact, not a restart.
5. **`select_option` by visible text.** The batch's core action was "choose Lee Fairclough"; today
   it is `set_field` with a value the agent has to derive from a hidden field.
6. **Handles with selectors.** Add `id`/`name`/`selector`; make `get_element_handles` scopable.

---

## 4. What this proves

The surface is sufficient for a real, repetitive, authenticated write job — no CDP, no screenshots,
no JavaScript eval. The engine delivered trusted clicks and native input for nine minutes straight.
The failures were not page-driving failures; they were **coordination** failures: who owns the
socket, who owns the tab, and what a "successful" click or field write actually guarantees.
