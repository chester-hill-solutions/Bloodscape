# FIELD NOTES 10 — driving Google Drive from the crab surface

Session: 2026-11-01. Pulling endorsement photos and copy out of a shared Drive folder through the
crab repl. Continues FIELD-NOTES-9 (native selects, stale builds).

> **Partly superseded by [`FIELD-NOTES-11.md`](FIELD-NOTES-11.md) (2026-11-02).** On a later run the
> ⋮ `Download` path (§4, §7) silently stopped downloading, the fixed `x≈966` row-button coordinate
> (§1) only holds for a wide pane, and the docx regex (§5) leaks `<w:pBdr>` fragments. The menu also
> does not survive between one-shot `crab exec` calls. Export URLs and ElementTree parsing are the
> paths that worked.

## 1. Drive's file list offers no per-file handles

`get_element_handles` on a Drive listing returns only `button`, `tab`, `radio` and the search
`textbox`. The filenames are `<strong class="DNoYtb">` with **no id and no href** —
`get_distilled_dom` shows only Drive's own chrome links, never the files. So a file can be
*located* but not *addressed*: there is no handle to click and no URL to navigate to.

What works is the per-row **⋮** button, which *is* a handle. Its menu items are real handles too:

```
menuitem  Open with      (hover-only submenu — clicking it does nothing)
menuitem  Download
menuitem  Rename ⌥⌘E
menuitem  Make a copy
menuitem  File information
menuitem  Move to trash
```

Row buttons sit at `x≈966`; the button's `box.y` is about 18 px above the row's `<strong>` y. So:
read the `<strong>` box from `get_dom_outline`, then pick the `x>900` button whose `y+18` is
closest to it. Selecting the row first is not required for the ⋮ menu, but it makes the screenshot
readable while debugging.

## 2. `click_at` takes DOM points, not screenshot pixels

The pane was **1120 CSS px** wide, rendered into a **1200 px** screenshot at `zoom_factor 0.91`.
Clicking coordinates read off the screenshot landed on the right-hand rail (it opened a Calendar
tooltip). Every point must come from a `get_dom_outline` box.

## 3. Double-click opens folders, not files

- In **search results**, `click_count=2` on a folder row navigates into it (URL changes to
  `/drive/folders/<id>`).
- In **folder view**, the same double-click only selects the row.
- On a **file** anywhere, `click_count=2` selects the row and nothing else — there is no preview,
  so do not sit waiting for one. Use ⋮ → `Download` instead of trying to open a preview to read a
  file's contents.

A Google Doc and a folder look nearly identical in the listing (both render as a coloured icon).
The tell is the ⋮ menu: a Doc offers `Open with` / `Download` (as `.docx`), a folder does not.

## 4. Downloads are invisible to `list_downloads`

A Drive download lands in `~/Downloads` as a dotfile with a random suffix and **no extension**:

```
~/Downloads/.com.chesterhillsolutions.crabscape.lNkx8U    JPEG, 3984x2656
~/Downloads/.com.chesterhillsolutions.crabscape.AyNrAs    xlsx
~/Downloads/.com.chesterhillsolutions.crabscape.WualEs    docx
```

`list_downloads` returned `{"count": 0}` throughout — it does not track downloads started by the
page's own UI. Detect them on the filesystem:

```bash
ls -lt ~/Downloads | head
file ~/Downloads/.com.chesterhillsolutions.crabscape.*
```

`file(1)` is what distinguishes the three (JPEG / Excel / Word); the suffix carries no clue.
Copy them out to a real name before parsing.

## 5. Reading the downloaded Google formats

```python
# xlsx
import openpyxl
wb = openpyxl.load_workbook(path, data_only=True)

# docx (no dependency needed)
import zipfile, re
xml = zipfile.ZipFile(path).read('word/document.xml').decode()
xml = re.sub(r'</w:p>', '\n', xml)          # paragraph boundaries
txt = re.sub(r'<[^>]+>', '', xml)           # drop tags, keep text
```

Search the extracted text case-insensitively for the surname — the source may misspell the first
name in a way you did not predict (`Lorraine` → `Lorianne` in the tracker, `Lorriane` on the photo),
so match on the surname only.

## 6. Coordinates drift between loads

The same row appeared at `y=247` in one search render and `y=238` in the next. Never cache a point
across a navigation or a re-sort; re-read the outline each time.

## 7. Reusable shape

1. `navigate` to `https://drive.google.com/drive/search?q=<surname>`.
2. `get_dom_outline max_nodes=2000` → find the `<strong>` whose text matches.
3. `click_at` its centre (selects the row).
4. Click the ⋮ button for that row.
5. Click the `Download` menuitem.
6. `ls -lt ~/Downloads` + `file` to find and identify the dotfile.
