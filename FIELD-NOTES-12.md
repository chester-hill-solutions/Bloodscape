# FIELD NOTES 12 — Read-surface limits on a 57k-row table extraction

Session: 2026-11-02. A 57k-row, 124-table extraction. This note records only what
the browser surface did and what it should do instead. Client-side choices — the
persistent repl, retry policy, page-URL shortcut, CSV writing — belong with the
skill, not here.

## 1. Four client slots are consumed by idle MCP clients

The largest cost, and invisible from inside a tool call:

```
crab: could not talk to the browser after 5 attempts: the request deadline expired;
its outcome is unknown. The connection is closed.
```

`crab status` showed `clients: 4/4`, all of them the agent harness's own MCP
connections. `crab doctor --reclaim --all --yes` frees them; they reconnect. A
one-shot `crab exec` needs a temporary slot for every call, so a long job spends
its life waiting out the deadline.

Idle clients should not own a scarce write slot. LRU eviction, or one reserved
slot for short-lived CLI calls, would remove this class of failure.

## 2. `get_element_handles` is a cell reader, not a row reader

`max_handles` caps at 1,000. A ten-column table therefore yields **100 rows per
call**, each with a `box`, `tag`, `text` and `handle`. A 1,000-row page costs
2.5–4.5 s and ~320 KB of JSON per 100-row batch.

That ceiling, not the site, set the runtime: ~600 reads for 57k rows. A
`read_table(selector, offset, limit)` verb that returns row arrays from inside
the page would collapse the job to tens of calls.

## 3. Truncation loses the last row, not the last column

At exactly 1,000 handles the result is `truncated: true`. If a batch also matched
one non-row cell — a footer, a spacer — the thousandth handle is the *last cell of
the last row*, so that row is one cell short and gets dropped. The failure is
silent: the batch looks fine, the total is 99 instead of 100.

The read surface should either return whole rows at the boundary or report the
boundary as a row index, not a handle count.

## 4. `nth-child` is per parent, so a table footer matches every range

A table footer lives in `<tfoot>`, but a selector like
`#grid tr:nth-child(n+1):nth-child(-n+100) td` still includes it: the footer `tr`
is the first child of *its* parent. The batch picks up an extra cell and triggers
the truncation in §3.

A row-aware read would make this moot. Until then, a selector described by row
position is not a selector for data rows, and the result shape should say so.

## 5. `settled` does not mean the table is ready

After a postback the URL is unchanged, `is_loading` is false, and
`wait_for_load_state(settled)` returns — while the table body is briefly *only*
the footer row. Any verification that accepts “the first row text changed” reads
the footer as the new page.

`settled` measures transport, not content. What is missing is a *content-quiet*
signal: no DOM mutations for a short window, or an explicit data-row readiness.
`wait_for_selector` gets close only when the caller knows a stable row signature.

## 6. `navigate` returns at the redirect, not at the content

Some list URLs redirect through a loader before landing on the reader.
`navigate` reports success at the redirect; the content arrives later, and can
briefly be the *previous* list. Reading immediately gets stale rows with the new
URL in `get_tab`.

`navigate` should either wait for the final document or expose a “navigation
settled” signal distinct from `is_loading`. A URL check is not proof of content.

## 7. Authority changes abort an in-flight call

```
crab: Authority changed while this operation was waiting. Read the current
cooperation state and try again.
```

It fired when a person focused an agent tab, and when closing a heavy tab. The
command had already been sent; “try again” means re-reading handles and often
re-navigating.

Hold authority for the duration of a command rather than re-checking mid-flight.
A read the agent initiated should not be cancelled by a person focus change.

## 8. Closing heavy tabs wedges the app, and agent tabs come back after a crash

With a dozen restored tabs, `close_tab` on multi-thousand-row pages hung one after
another (`TIMEOUT`) and the browser stopped answering. Closing the tabs — not the
copy — was the wedge.

The app also restores agent-created tabs after a crash, including the tab that
just wedged it. `workspace.json`
(`document.windows[].spaces[].unpinned[]`) is the restore set; filtering it
offline is the only deterministic cleanup. Agent tabs should be ephemeral, and a
bulk `close_tabs(filter=…)` should exist for the live case.

## 9. Rendered text caps at 32 KB with no offset

`get_page_text` accepts `limit` up to 32768 and has no cursor. A 1,000-row table
is ~100 KB of text; you see ~300 rows and cannot ask for the next chunk. That
forces cell-by-cell reads even when the text is already rendered.

An `offset`/`cursor` on text reads, or the table reader in §2, makes the text path
viable.

## 10. Link handles do not carry `href`

`get_element_handles` returns `tag`, `text`, `role`, `handle` and a `box` — no
attributes. `get_distilled_dom` returns `href` for the same page. Recovering an id
from a link therefore means a second, different read.

A `get_attributes` verb, or `href`/`data-*` on link handles, removes that round
trip and the mis-identification it invites.

## 11. CLI envelopes

- `crab exec` prints a note line before the JSON. Parse from the first `{` and
  use `raw_decode` so trailing prose does not break the parse.
- Errors are stderr, not JSON. A `crab:` line is a failure even when stdout is
  empty.
- `--json` wraps the payload; do not treat `data` as base64 unless it is a
  screenshot.

## 12. Measured

| Step | Wall clock |
|---|---|
| `crab exec` round trip | 0.5–3 s; 5 s to timeout when contended |
| `get_element_handles`, 1,000 cells | 2.5–4.5 s |
| One 500-row table | ~20 s |
| One 2,257-row table (3 pages) | ~2 min |
| One 3,903-row table (4 pages) | ~3 min |
| 57k rows, 124 tables | ~45 min of reading |
| Three-client parallel pass | 0 rows; all slots contended |

## 13. What this asks of the browser

Ordered by cost in this session:

1. **`read_table(selector, offset, limit)`** returning row arrays in one call.
   The 1,000-handle / 100-row ceiling is the entire runtime.
2. **Offset on `get_page_text`.** 32 KB with no cursor forces cell-by-cell reads.
3. **Capacity that ignores idle MCP clients.** Four slots filled by reconnecting
   idlers made every `crab exec` a timeout. Evict LRU, or reserve one slot.
4. **Authority held for the duration of an agent-initiated command.**
5. **Bulk tab close, and ephemeral agent tabs.** Do not restore agent tabs after
   a crash; closing multi-thousand-row tabs live wedges the app.
6. **`href`/attributes on link handles.**
7. **A content-quiet signal.** `settled` is true while a postback is still
   swapping rows; a data-row wait or DOM-mutation quiet period is not.
