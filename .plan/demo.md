# The multi-pane demo

## Scene

```bash
CRAB_DEMO_SCENE=split \
CRAB_DEMO_SECOND_URL=http://127.0.0.1:8731/notes.html \
  swift run crab-browser
```

A fresh window already has a blank tab, so the scene **reuses** it rather than opening a third: the
blank tab becomes the second page, and it is placed to the right of the first. The result is exactly
two panes — no orphan tab, no third column.

- `CRAB_DEMO_SCENE=split` is the only scene. **DEBUG only**, and deliberately not a command: a shipped
  browser must not carry a hidden "arrange my workspace" verb.
- `CRAB_DEMO_SECOND_URL` names the right-hand page. Omit it and the scene splits whatever is open.
- The scene navigates **before** it splits. Moving a pane re-hosts its browser, and doing that mid-load
  left a failure banner in the frame.

## Storyboard (≈60 s, no narration)

| Time | Shot | What it proves |
|---|---|---|
| 0–8s | Start from the seeded split; drag the divider | Panes are a first-class gesture |
| 8–20s | Share the **form** pane; the agent fills it while you scroll **notes** | Two actors, two panes, one window |
| 20–30s | Click the form pane once → overlay; click again → agent pauses; type | Hand-back is a click |
| 30–42s | Notes pane: *"find the departure time…"* → **Do it**; trace appears | The cheap tier is ambient |
| 42–52s | Review tab: approve a claim; the agent pane updates | The loop closes inside the split |
| 52–60s | Equalize, close a pane | A workspace, not a gimmick |

## What the demo surfaced

Fixing the frame found a real product bug: **every pane move raised "Stopped or blocked before it
loaded"** over a page that was on screen and fine. A pane move re-hosts the browser, CEF reports the
interrupted load as `ERR_ABORTED`, and the controller recorded it as a page failure. Aborts are now
dropped at the source (`engineTab(_:didFail:)`), with a test pinning both halves: an abort is not a
failure, a real error still is.
