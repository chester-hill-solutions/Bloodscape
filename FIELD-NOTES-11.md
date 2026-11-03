# FIELD NOTES 11 — Drive and Docs from a one-shot `crab exec` client

Session: 2026-11-02. One endorsement sourced end-to-end from a shared Drive folder: find two
photos and a quote in a Google Doc, download all three, publish. Every tool call was a separate
`crab exec` process — no repl, no persistent client. Continues FIELD-NOTES-10 (Drive file lists,
`click_at` coordinates); **four of that note's steps did not reproduce**, marked below.

## 1. The row ⋮ is not at a fixed x — and it is off-screen by default

FIELD-NOTES-10 §1 says row buttons sit at `x≈966`. That holds only for a wide pane. The pane this
session opened at **489 CSS px**, which clips the ⋮ column entirely: every click near the right
edge landed on the pane divider or the row's date column, and the menu never opened. Three
attempts were spent before the cause was visible in a screenshot.

Fix first, then click:

```
crab exec set_pane_width tab_id=$TAB width=1024
```

`width` is an **enum** — `contain`, `1024`, `1280`, `1440`. `width=1000` is refused with
`width has an unsupported value: 1000`, so arbitrary widths are not available. With the pane at
1024 the ⋮ sits at `x≈916`.

## 2. Screenshot pixels → `click_at` points

`screenshot` reports both spaces; use them, do not eyeball:

```
css_x = px_x * css_width  / width
css_y = px_y * css_height / height
```

At pane 1024 the screenshot came back 1200 px wide, so the factor was `0.853`. Reusing the factor
from an earlier, taller pane is how a click landed **one row low** and selected the neighbouring
file. `get_element_handles` boxes are already CSS points — prefer them to any screenshot arithmetic.

## 3. A menu does not survive the next `crab exec`

The ⋮ menu is transient UI state in the page. Because each `crab exec` is a fresh process and
connection, the menu is gone by the time the next call arrives: click ⋮ in one call, read
`[role=menuitem]` in the next, and the list comes back empty while the page shows no menu.

The only sequence that works is three consecutive calls with nothing in between:

```
click_at(⋮)  →  get_element_handles(selector="[role=menuitem]")  →  click(handle)
```

Any intervening call — a screenshot, a `get_page_text`, a `cat` of a previous output file — closes
it. For a one-shot client this is the single biggest source of wasted calls in the session; a repl
or a `menu` verb that returns the items in the same response would remove it.

Handles are also re-issued on every read (`eh_<hash>_<n>`), so a handle from a previous read is
stale even when the item is visually the same.

## 4. `Download` no longer downloads — navigate to the export URL instead

**Contradicts FIELD-NOTES-10 §4 and §7.** On 2026-11-01 ⋮ → `Download` produced a dotfile in
`~/Downloads`. This session it did not, three times, on two different files: the menu closed, the
`~/Downloads` directory mtime advanced, and no file appeared. No error was surfaced anywhere.

What works is bypassing the UI once you know the file id:

```
# Google Doc  -> .docx
navigate  https://docs.google.com/document/d/<DOC_ID>/export?format=docx
# Drive image -> original bytes
navigate  https://drive.google.com/uc?export=download&id=<FILE_ID>
```

Two consequences worth knowing:

- **`navigate` looks like it failed.** Chrome keeps the current page while a download runs, so the
  tool returns success and `get_page_text` still reports the old URL and title. Do not re-navigate;
  check the filesystem.
- **Downloads can be slower than the tool call.** The docx appeared within a couple of seconds; the
  image needed a `sleep 6` before `ls -lt ~/Downloads` saw it.

## 5. There is no href to read — get the id from the clipboard

Nothing in the Drive DOM exposes a file URL: `get_dom_outline` shows `tag`, `class`, `text`, `box`
and no `href`, and `get_distilled_dom` only surfaces Drive's own chrome. So the id has to come out
of the UI's copy action:

```
⋮ → Share (submenu) → Copy link
pbpaste          # https://drive.google.com/file/d/<FILE_ID>/view?usp=drive_link
```

`Share` opens a **submenu** whose items are also `role=menuitem` at a smaller `box.x`; `Copy link`
is in that submenu, not the main menu.

**The clipboard lags the click.** The first `pbpaste` after the "Link copied" toast can still hold
the *previous* file's URL — that happened here, and produced a second download of the same image.
Read it twice, or read once after the toast is visible.

## 6. Temp downloads are still invisible and still short-lived

Unchanged from FIELD-NOTES-10 §4: `~/Downloads/.com.chesterhillsolutions.crabscape.<6 chars>`,
no extension, `list_downloads` reports `count: 0`. New observation: **they are cleaned up** — the
two dotfiles from this session were gone within about five minutes. Copy out immediately, then
identify with `file(1)`.

## 7. A Google Doc is not readable as page text

`get_page_text` on a Docs tab returns the toolbar only:

```
Endorsement Language / Editing / 9 8 7 6 5 4 … / Show tabs & outlines / Tab 1
```

The body is canvas-rendered, so the DOM readers (`get_page_text`, `get_distilled_dom`,
`get_dom_outline`) all come back with chrome. Reading a Doc means exporting it; there is no
in-page text path. (A note in a `.docx`/`.xlsx` preview may differ — not tested here.)

## 8. Extracting `.docx` text: regex leaks, ElementTree does not

FIELD-NOTES-10 §5's `re.sub(r'<[^>]+>', '', xml)` approach left raw `<w:pBdr>…</w:pBdr>` fragments
in the output wherever a paragraph carried nested properties — visible garbage inside the quote
text. Namespaced parsing is clean:

```python
import zipfile, xml.etree.ElementTree as ET
W = '{http://schemas.openxmlformats.org/wordprocessingml/2006/main}'
root = ET.fromstring(zipfile.ZipFile(path).read('word/document.xml'))
paras = [''.join(t.text or '' for t in p.iter(W + 't')) for p in root.iter(W + 'p')]
text = '\n'.join(paras)
```

Same file, same result otherwise: ~90k characters, ~1.1k paragraphs, no leakage.

## 9. `press_key` cannot reach a row, and Drive's own shortcuts are closed

Drive renders "More actions (Alt+A)" on every row, which looks like a keyboard path around the
fragile menu. It is not reachable:

- `press_key` requires a `handle`, and focusing a row's `<strong>` does not move the page's
  keyboard focus to the row. Sending `Enter` that way went to the search box and navigated to
  `drive.google.com/drive/ai` ("Ask Gemini"), losing the folder view.
- `press_key` with `modifiers="option"` is refused outright:
  `crab: This browser cannot perform that page action.`

So there is no keyboard fallback for a row action; the pointer path is the only one.

## 10. Tool output envelopes

Two shapes, both easy to mis-parse:

- Default output is a human sentence followed by JSON. `json.loads(sys.stdin.read())` fails; parse
  from the first `{`.
- `--json` wraps the payload: `{"data": "<json string>", "note": …, "tool": …}`. A
  `screenshot --json` therefore needs `json.loads(payload["data"])["image_base64"]` — decoding
  `payload["data"]` as base64 gives a file `file(1)` calls "data".

## 11. Connection flakiness and the build banner

Twice in one session:

```
crab: could not talk to the browser after 5 attempts: the request deadline expired;
its outcome is unknown. The connection is closed.
```

Both cleared on a retry a few seconds later. `crab status` during the same window reported
`health: healthy`, and also showed a persistent mismatch: *the running app advertises 53 tools;
this crab expects 55 — the app bundle is older than the CLI*. Whether the two are related is
unproven, but a stale-bundle banner that appears on every invocation is easy to ignore by the time
it matters.

Also: long `crab` sequences piped through a shell got moved to the background by the harness, which
turns a 2-second call into a read-the-output-file round trip. Keep each step to one tool call.

## 12. Measured

| Step | Wall clock |
|---|---|
| `crab exec` round trip | 0.5–3 s, occasionally 5 s to timeout |
| Docx export + parse | ~15 s |
| `navigate` to a download URL → file on disk | 2–6 s |
| API GET/POST for the publish | ~5 s each |
| Failed menu / download / double-click attempts | ~20 min |

The work was minutes; the retries were the session. Almost all of it traces to §1 (pane width),
§3 (menu lifetime) and §4 (`Download` silently doing nothing).

## 13. Corrected shape

1. `navigate` to `https://drive.google.com/drive/search?q=<surname>` — search lists files from the
   whole drive, which is more reliable than the folder grid.
2. `set_pane_width … width=1024`, then `get_element_handles selector="[role=row]"`; rows are
   `<tr>` with `role: passage` and CSS boxes.
3. Per file: `click_at` the ⋮ (`x≈916`, row `box.y + 24`) → read `[role=menuitem]` → `Share` →
   `Copy link` → `pbpaste` (twice if the toast just appeared).
4. Doc: `navigate … /document/d/<ID>/export?format=docx`; image: `navigate … uc?export=download&id=<ID>`.
5. `ls -lt ~/Downloads` + `file`; copy out of the dotfile immediately.
6. Parse docx with ElementTree (§8), not regex.

## 14. What this asks of the browser

Ordered by cost in this session:

1. **Menu lifetime across calls.** A one-shot client cannot complete a menu interaction. Either
   keep transient UI alive for a short grace period, or return menu items in the `click` response
   when a click opens a menu.
2. **A download verb.** `download(url)` that waits for completion and returns the final path would
   replace the whole dotfile hunt, and would survive Drive UI changes like the one in §4.
3. **File ids in the read surface.** Drive knows the id; the outline exposes none. A `href` or
   `data-id` passthrough on list rows would remove the clipboard round trip (§5).
4. **Pane width as a number.** `set_pane_width` accepting arbitrary px would let a client size the
   pane to the content instead of guessing between four presets.
5. **Docs text.** If a canvas-rendered body has no accessible tree, say so in the read result
   (`text: unavailable, canvas-rendered`) rather than returning toolbar strings that look like a
   successful read.
