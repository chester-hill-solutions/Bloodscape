# FIELD NOTES 9 — native selects, stale builds, and durable tab ids

Session: 2026-11-01, driving VAN Quick Mark (Liberalist) through the crab repl.

## 1. The running build can be older than the source tree

`dist/CrabScape.app` was built **2026-10-29**. `select_option` landed in
`Sources/AgentSurface/ToolCatalog.swift` on **2026-10-31** (commit `06ec437`, "handle native
dialogs and select controls explicitly"). The repl therefore answered:

```
crab: Unknown tool: select_option
```

…while `strings dist/CrabScape.app/Contents/MacOS/CrabApp | grep select_option` found the name,
because a stale bundle still carries strings from the same file it was built from.

**Rule:** when a tool the source documents is missing at runtime, check the bundle's mtime
against `git log -S "<tool>" -- Sources/AgentSurface/ToolCatalog.swift` before assuming the call
was malformed. `./scripts/bundle.sh` fixes it.

## 2. `set_field` cannot choose an option it cannot name

`set_field` on a `<select>` writes the raw `.value`. If that string matches no `<option>`, the
select ends up with no selection and the app posts back with an empty field — VAN answers
`Required Field / Please select a survey question`.

The label is not the value. `2026 Affiliation: LeaderSupport Rank 1` is a 38-character label
whose option value was a 6-digit id (`739279` for a *different* option). `value_length: 38` in
the result is the tell: the literal label was written as the value.

## 3. Auto-postback selects regenerate their options

On `QuickMarkWizard.aspx` step 2 the survey-question select posts back on `change` and re-renders
its option list. Consequences:

- a value that was valid one render ago may not exist in the next;
- `get_element_handles` then reports the combobox with its **raw value** as its text
  (`'739279'`), because no option carries that value to supply a label;
- keyboard `ArrowDown` moves the selection exactly once and then stops moving, because each
  `change` re-renders the list under the cursor.

`select_option` (label or value, dispatched without opening the OS popup) is the only reliable
primitive here. Do not build a keyboard fallback on top of `press_key`.

## 4. `tb_*` handles die on re-render; `si_*` ids do not

`set_pane_width` on a tab addressed by its live `tb_*` handle left **both** the `tb_*` handle and
the previously-reported `si_*` id unresolvable:

```
crab: No tab with id tb_f98a83c6-…   → call list_tabs
crab: No tab with id si_52ed9ef9-…
```

Address tabs by the durable `si_*` id in every call, and re-read `list_tabs` after any command
that can rearrange panes.

## 5. A wedged tab reports nothing, not an error

After a stalled postback, `get_page_text` / `get_field` returned

```
crab: Tab si_… did not report its text in time. It may still be loading; try again, or reload it.
```

even though `get_tab` said `is_loading: false, progress: 1`. `reload` did not recover that tab;
`open_tab` to the same URL did. Budget for a fresh tab rather than trying to nurse a wedged one.

## 6. VAN Quick Mark is a session mode, not a URL

The grid with the per-row `select[name="AddSRSelect"]` renders on
`https://www.vancanada.ca/QuickLookup.aspx`, but a fresh tab to that URL gives the plain
**Quick Look Up** screen with no survey column. The mode is entered through
`QuickMarkWizard.aspx` (step 1 "Add a Survey Response" → step 2 survey question), and no
navigation to the grid is recorded in history — it is a postback, not a route.

Guessed grid URLs all fail with `Error.aspx`:
`QuickMark.aspx`, `QuickMarkGrid.aspx`, `AddSurveyResponse.aspx`, `SurveyResponseList.aspx`,
`QuickMarkList.aspx`, `QuickLookup.aspx?mark=1`, `?quickmark=1`, `?surveymode=1`.

**Corollary for the batch driver:** once the tab is in grid mode it stays there for the life of
the session, which is why a 178-contact run never re-entered the wizard. A fresh session must
re-enter it.

## 7. Resolution — what the working call looks like

After the rebuild the same select that had resisted every value write accepted a **label**:

```
select_option tab_id=si_… \
  selector="#ctl00_…_AddSurveyQuestion" \
  label="2026 Affiliation: LeaderSupport Rank 1"
```

```json
{ "selection": { "status": "selected", "verified": true,
                 "label": "2026 Affiliation: LeaderSupport Rank 1",
                 "value": "739279", "index": 3,
                 "events": ["input", "change"] },
  "verification_scope": "element_selection" }
```

`739279` is the same value `set_field` had been writing. The value was never wrong — nothing
carried it into the option list at the moment the page re-rendered. `select_option` matches the
option, sets it, and dispatches the events the app listens for.

Both selects in the wizard's second step, both by label:

```
select_option … selector="#…_AddSurveyQuestion" label="2026 Affiliation: LeaderSupport Rank 1"
select_option … selector="#…_ContactType"       label="Survey"
```

`set_field` remains correct where the option value is **derived rather than chosen** — the Quick
Mark grid's `select[name="AddSRSelect"]` takes `<VANID>_2966516`, computed from the row, and
setting it that way has marked 179 contacts without a miss. Rule of thumb: choosing an option a
human would recognise → `select_option` with the label; computing one from data → `set_field`
with the value.

## 8. An empty result grid is indistinguishable from "not in that mode"

Detection keyed on the presence of result controls fails on an empty result set. After a search
with no hits the page still had the survey column but rendered no `AddSRSelect`, so a
`get_element_handles`-based check reported "not in mark mode" and re-ran the wizard for nothing —
and the re-run then failed, because the fresh grid was also empty.

Key on the page **title** instead; `get_page_text` returns it alongside the text:

```python
d = call(f"get_page_text tab_id={tab} bytes=200")
return "Quick Mark" in (d.get("title") or "")
```

## 9. Small ones

- `press_key` needs `handle=` **and** `key=`; `key=ArrowDown` alone answers
  "Missing required argument handle".
- `press_key`'s key set is closed: `Enter, Tab, Escape, Backspace, ArrowUp/Down/Left/Right, Home,
  End, PageUp, PageDown`. No modifiers, so `⌥⌘P`-style shortcuts are out.
- `get_element_handles` does not expose `<option>` elements, so "click the option" is not a
  fallback for a select.

## Checklist for the next native select

1. Does `tools` list `select_option`? If not, the bundle is stale — rebuild, don't improvise.
2. Is the option's value something you can compute from data? `set_field` with that exact value.
3. Otherwise `select_option` with the visible **label**; check `selection.verified`.
4. Read the field back with `get_field` — `selected` is what the page kept.
5. Never trust a keyboard fallback: `ArrowDown` moves once, then stalls.
