# Chromium popup widgets do not take clicks

**Status:** open · **Found:** 2026-10-27 · **Severity:** medium (annoyance; a workaround exists)

## Symptom

On a page with a form, Chromium's autofill suggestion list appears over the focused field — the
person's own email, for instance — and **clicking an entry does nothing**. The field stays empty and
the only way forward is to type the value.

Observed on Google's sign-in identifier page while signing in to Webflow:

> "when I click in the field, it shows me my email address as a suggestion, when I click it it
> doesn't acknowledge it. So I have to type it."

## Cause

`EngineWebView` / `EngineTabHostView` (`Sources/UI/EngineWebView.swift`) host the browser in a
**plain `NSView`**: the factory is handed a parent `NSView` and a `CGRect`. CEF therefore renders
outside a `CefWindow`.

Chromium's *popup widgets* — the autofill/password suggestion list and `<select>` dropdown lists —
are separate `views::Widget`s that are parented to CEF's own window and, in CefSwift, routed by the
popup-overlay machinery that only exists for the offscreen path (`CefRenderHandler` /
`CefMetalHostView` both document it). With a bare `NSView` host, the widget **paints** but does not
receive the click; the click lands on the page beneath it.

This is a hosting-layer gap, not a page bug and not an autofill-policy bug. Nothing in `Sources`
implements autofill — the list is Chromium's.

## Predicted, and worth confirming

The same mechanism should make **every `<select>` dropdown unusable**: the list opens and refuses to
select. Not yet tested. If confirmed, the severity rises from annoyance to "forms do not work", and
this becomes the top browser-quality item.

## What was already ruled out

- Not the popup/`window.open` path. That was fixed separately on the same day (`routeWindowOpen`
  now hands user-initiated popups to CEF); the CEF log went from
  `[GSI_LOGGER]: Failed to open popup window …` to zero occurrences, and the Google page loads.
- Not `navigator.webdriver` (fixed the same day by leaving CDP off).
- Not the User-Agent (fixed the same day; it had been `… CrabScape/0.1 …` with no Chrome token).

## Options

1. **Suppress the suggestion UI** so it stops appearing and misleading. Small, if a supported
   Chromium switch exists; costs the convenience and fixes nothing structurally.
2. **Host the browser in a `CefWindow`/`CefBrowserView`** so widget popups are parented and get
   input. Fixes autofill *and* `<select>`. This is the real fix and a view-layer refactor.
3. **Status quo** — typing works; the affordance lies.

## Why it is not being fixed yet

It was parked deliberately on 2026-10-27 to finish the Webflow work in progress. The
reported symptom has a usable workaround (type the value), and option 2 collides with the pane
hosting model, so it needs its own pass rather than being squeezed in beside an unrelated task.

## How to reproduce

No credentials needed: any page with a form the profile has submitted before will show the list.
The blocker for an automated loop is **observation** — the widget is not in the DOM, so
`get_page_text` / `get_element_handles` cannot see it, and the agent surface has no screenshot verb.
A repro therefore needs either a person to confirm, or a window-scoped screenshot capability.
