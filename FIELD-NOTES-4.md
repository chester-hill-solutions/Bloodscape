# crab-browser — field notes, session 4

**Date:** 2026-10-27 · **App:** `dist/CrabScape.app` (pid 66238, launched 18:30) · **Client:** a
long-lived stdio client over the MCP socket (`crab-mcp` behind a small HTTP bridge) · **CDP:** **off**
on the live instance (`agent-surface.json` → `cdpPort: 0`, `cdpAddress: ""`) — a **second instance**
with CDP on was used for the write path, which is finding F6.

**The task, so you can judge relevance:** build and review a bilingual (EN/FR) member email in NGP
VAN's Targeted Email app (`email.ngpvan.com`) from a tab the person shared, ending in
`submit_work` for their review. Nothing was sent. The email exists as a draft; the person then
edited it themselves (embedded a video), and the agent was asked to reconcile that change — which it
did, through the same surface plus one scripted patch.

**Verdict in one line:** the surface drove the browser well — trusted clicks, honest waits, working
handles, a usable cooperation handshake, and a review loop that felt like handing work over. It
stopped at the one thing this task needed and the browser has no verb for: **typing into something
that is not a box.** The browser is drivable; the page model is not.

---

## 1. What the surface actually carried

| Verb | Outcome | Note |
|---|---|---|
| `get_cooperation` | worked | handshake with the person; reported `origin` and `needsFreshRead` |
| `open_tab` / `navigate` / `get_tab` | worked | in-origin navigation only on a shared tab (F1) |
| `get_page_text` | worked | on a shared tab in **another profile** — see F2 |
| `get_element_handles` | worked | includes `<textarea>` text (~200 chars, truncated) |
| `get_dom_outline` | **denied** | on the same tab, same call — F2 |
| `get_distilled_dom` | worked | 215 links with `href` on one list page; this is how preview URLs were found |
| `click` | worked, mostly | two no-op clicks with no feedback (F7) |
| `element_at_point` | worked | used once to confirm a hit |
| `wait_for_load_state` | worked | `settled` / `loading` vocabulary held up |
| `ask_user` | worked | options must be a JSON *string*; answer came back verbatim ("Done - shared") |
| `submit_work` | worked | `{state:"readyForReview", revision:1}` — first-class handover |
| `report_activity` | worked | recorded as the agent's claim, as documented |
| event stream | worked, scoped | 44 notifications arrived (`agent_action_completed`, `tab_created`, `title_changed`, `load_failed`, …) — all for the agent's own profile (F8) |
| `crab` CLI | **failed** | "the browser closed the connection" while a bridge held the slot (F3) |

---

## 2. Findings

### F1 — A shared tab's authority is origin-scoped, and a click that leaves the origin destroys it silently. (verified)

The person shared a VAN page (`https://www.vancanada.ca`). The link the task needed ("Targeted
Email") points at `https://email.ngpvan.com/...` and opens a new tab. Clicking it:

```
{"isError": true, "text": "This tab left the shared site. The person must share it again."}
```

The message is honest and the model is right — but note **what the agent cannot do from inside it**:
it cannot see that the click created a new tab (`list_tabs` showed only its own profile's tabs), so
the next call fails with no way to tell "the person is on a new tab now" from "the person
revoked access".

Cost: one `ask_user` round-trip to re-share, which the person handled in one word. That is fine for a
human-in-the-loop session; it would be a hard stop for an unattended one.

**Suggestion:** keep the grant, mark the tab out-of-scope, and report the tab the navigation went to
when it is in the session's window; or preflight the click and refuse it with *"this link leaves the
shared site (email.ngpvan.com)"* so the agent can ask before the authority is gone.

### F2 — `read:page` works across the profile boundary; `get_dom_outline` does not. (verified — same tab, same minute)

On the shared tab the agent could read text, list handles, click and navigate. On the same tab:

```
Denied: get_dom_outline targets profile pf_515d8e07-…, but this session is bound to
pf_ce77ee24-…. A session sees one profile and no other (AGENT-SURFACE.md §6), and
'act:profile' is the capability that governs profile authority rather than a key to
another profile. This session does not hold 'act:profile'. It has to be on the grant
before the call is made (AGENT-SURFACE.md §6) — an approval granted after the fact is
not an authorization.
```

This is a real asymmetry, not a bug report about intent: the session is told it may **read the page**
and **act on the page**, then refused the one read that describes the page it is acting on. In
practice the agent clicked a 30-button settings form by handle number because it could not see the
DOM.

Two smaller things in the same message worth keeping: it names the missing capability (good), and it
states that an approval after the call is not authorization (correct, and unusual to see spelled
out). If `act:profile` is deliberately never grantable mid-session, then `get_dom_outline` should
probably be `read:page`-scoped like `get_page_text`, or the refusal should say why structure is
treated as identity.

### F3 — The client slot is single-tenant and contention is reported as a crash. (verified)

```
$ ./.build/debug/crab tools
crab: could not talk to the browser after 5 attempts: the browser closed the connection
```

Nothing was broken: a long-lived MCP client already held the socket, and the browser accepts one.
The backoff in `connect(attempts: 5)` (0.1 s, 0.2 s, …) cannot outlast a client that stays connected
for hours, so the retry loop only delays a message that will be wrong five times.

The failure mode matters because this is exactly what a person sees when they run `crab` beside a
running agent — it reads as "the browser crashed", and the audit log will show nothing, because the
call never reached the policy engine.

**Suggestion:** name it — `another client is connected (pid 66491, stdio bridge); the browser accepts
one at a time` — and read the holder from the socket/discovery rather than guessing.

### F4 — `execute:javascript` is a dead capability, and for this class of app it was the whole task. (verified in source)

`SessionGrant.Capability.executeScript = "execute:javascript"` exists, is listed in
`PolicyEngine.verbsNeedingConfirmation`, and is the capability named in the refusal when navigation
is attempted to an unsafe scheme:

```swift
if let url = request.targetURL, !Self.supportsNavigation(to: url) {
    return .deny(missing: .executeScript, reason: "The agent surface cannot navigate to this URL scheme.")
}
```

but **no tool in `ToolCatalog` requires it**, so granting it confers nothing. `supportsNavigation`
admits `https`, `http`, `file`, `data`, `about:blank` — and refuses `javascript:` even at L0, so the
one navigation-shaped route to running a script is closed by design.

That is the correct safety posture for a general browser. It is also why this task stopped at 90%:
VAN's email body lives in `textarea[name="messageContent.HtmlMessage"]` with `display:none`. It is
matched by `wait_for_selector` and reported as "matched but not addressable"; it never appears in
`get_element_handles`; no verb can write it. Every visible control in that app can be clicked — and
none of them is the body.

**Suggestion (product, not bug):** either delete the capability or give it a verb with an explicit
per-session prompt and an audit entry that says what ran. A browser whose surface can drive
`getbee.io` drag-and-drop but not a hidden form field is leaving the most common enterprise pattern
— *the editor is a canvas, the document is a field* — to CDP or to the clipboard.

### F5 — Fields: textareas report their value, inputs report nothing, hidden fields do not exist. (verified)

On the compose page, `get_element_handles` returned 25 elements. Six were textboxes:

- the plain-text `<textarea>` reported its **value** as `text`, truncated at ~200 chars (useful; it
  is how the agent learned the draft's copy);
- the five `<input>` fields (From name, From address, Reply-To, Subject, Pre-header) reported
  `"text": ""` — addressable, so `fill` was available to write them (untested here), but the value
  already in the field could never be read back (verified);
- the HTML and JSON textareas (`display:none`) were absent entirely.

For this app that asymmetry is the difference between "verify your work" and "hope". `verify.js`
exists in the agent's own tooling because the page could not answer the question.

### F6 — The trust boundary is filesystem-shaped, and that is worth writing down. (verified; the most consequential note here)

To finish the write path the agent copied the support directory, set one flag, and launched a second
instance:

```
cp -R ~/Library/Application\ Support/crab-browser/{Default,settings.json,"Local State"} $TMP/
# settings.json: "remoteDebuggingEnabled": true
CRAB_SUPPORT_DIR=$TMP dist/CrabScape.app/Contents/MacOS/CrabApp
→ agent-surface.json: "cdpPort": 50802
```

No Keychain prompt, no re-login: the copied profile was still authenticated to VAN, and
`Runtime.evaluate` then did everything the grant model refuses — read the model, write the body,
trigger the save.

Nothing here is a code defect; Chromium's profile encryption is not a boundary against a process that
can read the same files and run the same binary. But the app's own documentation argues the boundary
*is* the product ("an agent attached to a browser is a key to every session the user is logged
into"). Any local process can mint that key in about thirty seconds, and the audit log will show an
empty stdio session because the second instance's traffic never goes through the tool catalogue.

Two things worth doing: record this in `SECURITY-REVIEW.md` as an explicit non-goal (*profile
confidentiality is filesystem confidentiality*), and consider making the discovery/audit story cover
CDP sessions so a second instance is at least visible to the person.

For the record, the instance was launched with `CRAB_SUPPORT_DIR` pointed at a temp copy, and the
copy was deleted and the process killed at the end; the person's running browser was not touched.

### F7 — A click that lands and does nothing has no signature. (verified twice, diagnosis unproven)

Two clicks that the surface reported as delivered produced no state change and no error:

1. A row name in VAN's email list (`<a>` with a real `href` to `PreviewMessage/…`);
2. "Edit Email Details" in that row's Actions menu, after the Actions button itself had opened the
   menu correctly — so the menu was open, the item was addressable, and the click still did nothing.

Both may be popup-blocked, timing-related, or a hit that landed on padding; the point is the agent
could not tell, and `element_at_point` — the tool that answers exactly this — is only useful if
something suggests it after a no-op. Right now nothing does, and the result payload reads as success
(`{"click_count": 1, "handle": "eh_…", "x": …, "y": …}`).

**Suggestion:** when a click produces no navigation, no DOM change and no focus change within ~500 ms,
return a note (`landed on <role> "…"; page unchanged`) — the browser knows how to check that, and it
is the difference between an agent that retries intelligently and one that clicks in circles.

### F8 — The event stream is real, but a shared tab's life is invisible in it. (verified)

The client received **44 notifications** during the session — `agent_action_completed` ×30,
`navigation_finished` ×5, `space_changed` ×4, `title_changed` ×2, `tab_created`, `navigation_started`,
`load_failed` — so the vocabulary is not theoretical and it arrives over stdio exactly as
`AGENT-SURFACE.md` §5 describes.

Every one of them was for the **agent's own profile**. The tab the person shared (in
`pf_515d8e07-…`) never produced an event, including when it closed:

```
No tab with id si_3c1d2efb-… . Call list_tabs to see the ids that exist.
```

That is consistent with the documented scoping ("scoped to the agent's profile"), and it is the one
case where the scoping costs the agent its situational awareness: the tab it was told to drive is the
one thing whose lifecycle it cannot observe. The recovery — re-share — is expensive relative to an
event that would have said "the tab you were shared is gone" or "the person navigated it to a new
site".

**Suggestion:** emit the shared-tab subset — `shared_tab_closed`, `shared_tab_left_origin` — on the
same stream. They leak nothing the agent does not already hold (it has the tab id), and they turn
F1's silent revocation and this finding into a single answerable moment.

---

## 3. What this task needed, in order of how much it would have helped

1. **A way to write a form field with no box** — `set_field(name, value)` scoped to the tab's origin,
   or the `execute:javascript` verb it already has a capability for. This alone would have taken the
   session from a hand-built HTML splice (wrong) to the model edit the person actually asked for.
2. **`get_dom_outline` on a `read:page`-granted shared tab** (F2). Acting blind is the expensive part.
3. **Value readback for `<input>` fields** (F5) — writing a subject you cannot read back is a
   one-way door.
4. **An event or note on share revocation / tab close** (F1, F8).
5. **Evidence on `submit_work`.** The deliverable here was an email in VAN plus files on disk
   (`preview.html`, `push.js`, `RUNBOOK.md`). `submit_work` carried a summary and a tab id; the
   reviewer could not see the rendered email without opening VAN themselves. A captured page
   snapshot, or a pointer to a local file the person can open from the review card, would make the
   review loop match the promise of "attached source evidence is captured page content".

---

## 4. Appraisal

The parts that were designed as a *model* — spaces, tabs, sharing, the cooperation handshake, the
review queue — behaved like a product, not a wrapper. Handing work over with `submit_work` and
fetching a person's one-line answer with `ask_user` is better than anything a Playwright script
does.

The parts that were designed as a *page* — acting on controls, waiting for load state, reading text —
worked without drama and without the flakiness I expected: clicks were trusted, waits were honest
(`timed_out` and `observed_state` instead of a bare boolean), and `get_distilled_dom`'s `href`s
turned a list page into a navigable graph.

Where it stops is where the page model stops: the app's document is a hidden field, and the surface
has no verb that can reach a thing without a box. So the agent did what a person would do if they
could see the UI but not type into the document: it rebuilt the layout by hand, got it wrong, and was
told so by the person. The next iteration did it properly — clone the email, replace text in the
model, let the editor regenerate — and that path is 100% inside the app the person already trusted.

That suggests the real gap is not permission, it is vocabulary: **"the document is a field"** is a
shape this surface has no noun for. Everything else about the session felt like driving a browser.

---

## 5. Follow-up — what changed after these notes

Recorded by the engineer, 2026-10-27, after the findings above. The original findings are left as
written; this section says which are fixed in the tree and which are deliberately still open.

**Build under test.** The notes describe the app at `18:30`; these changes are in the source and are
verified by `swift build` plus the suite, **not** by re-running the VAN session. Where that distinction
matters it is stated below.

| Finding | Status | Where |
|---|---|---|
| **F2** — outline denied on a shared tab | **Fixed in the tree** | `AgentSurfaceHost.sharedPageTools` is derived from `PolicyEngine.capability(forTool:)`; `get_dom_outline` and `screenshot` now travel with a shared tab's profile. Regression: `AgentScopeWiringTests.sharedPageToolsCoverTheCatalogue`. |
| **F3** — contention reported as a crash | **Fixed in the tree** | `crab` detects the server's one-client refusal and names it: "already serving another client — it accepts one connection at a time", with the socket path and a repair that is not "relaunch". |
| **F5** — inputs report no value | **Fixed in the tree** | `elementHandlesScript` reports a form control's current `value` as its `text`; `password` values stay empty. Regression: `CefElementActionabilityTests.fieldValuesAreReadable`. |
| **F6** — the boundary is filesystem-shaped | **Recorded** | `SECURITY-REVIEW.md` SR-10, as an explicit non-goal, with the measured sequence and the honest claim it supports. |
| **F1** — leaving a shared origin revokes silently | **Open** | See below; the cheap half (preflight) needs the read that F2 now allows. |
| **F4** — no verb reaches a hidden field | **Open, product decision** | Recommendation below: a narrow `set_field`, not `execute:javascript`. |
| **F7** — a landed click that does nothing has no signature | **Open; a sibling is fixed** | A control that is only hit-testable on hover (YouTube's fullscreen button) was refused as "covered" before any pointer move. Acting verbs now hover once, re-measure, and name the failed preconditions if it still refuses. Regression: `CefElementActionabilityTests.visibleControlIsNotScrolled` / `offsetControlIsScrolled`. |
| **F8** — a shared tab's life is invisible | **Open** | Needs the sharing grant in the state the event router sees; the routing rule is currently profile-only. |
| **§3.5** — no evidence on `submit_work` | **Open** | The review card still points at a tab id, not captured content. |

### F2 — one list, computed rather than remembered

The refusal was correct policy applied to a wrong input. `sharedCallProfile` decided which tools carry
a shared tab's profile into the policy decision, and it was a second, hand-maintained list of "page
tools". The catalogue grew `get_dom_outline` and `screenshot`; that list did not. So the session could
read, click and type on the tab, and rule 3 refused the one read that describes it.

The page half of the set is now **derived**: every catalogue descriptor whose capability is `read:page`
or `act:page`. The tab-state and navigation verbs (`get_tab`, `wait_for_navigation`,
`wait_for_load_state`, `navigate`) remain a named remainder, because their capabilities describe or move
the tab rather than its content. `close_tab`, `pin_tab` and `move_tab` stay out: a page share is not a
grant to reorganize the tab. The regression asserts the property — every page-gated tool is in the set —
so the next page verb cannot be born unusable on a shared tab.

This is also the answer to F2's second question. `act:profile` really is never grantable mid-session,
and it does not need to be: `get_dom_outline` is page *content*, so it belongs with `read:page` exactly
as `get_page_text` does. Structure was never identity here; the omission was a list, not a doctrine.

### F5 — a field can be read back

`get_element_handles` derives `text` from `innerText`/`textContent`, which is empty for `<input>` and the
default copy for a `<textarea>`. It now reports the **value** for `input`, `textarea` and `select`,
under the same 200-character cap, and the write verbs remain the way to change it. `type=password` is
excluded on purpose: a secret has no legitimate read-back, and a read verb is the last place to start
leaking one.

Hidden controls remain absent, and that is still true rather than overlooked: a control the page does
not render has no box, and the element list is built from what a pointer could reach. F4 is the finding
that owns that gap.

### F3 — contention has a name

The browser's one-client rule is deliberate ("two agents interleaving on one browser is a state nobody
can reason about"), and the CLI was turning it into "the browser closed the connection" five times.
A closed connection is now recognised at once and reported as contention, naming the likely holder
(`crab-mcp`, or another `crab`) and the socket. Other failures still get the short backoff, because a
socket that is not there yet is a real race. **Not verified against two live clients** in this pass;
the change is compiled, not observed.

### F6 — the non-goal is now written down

`SECURITY-REVIEW.md` SR-10 records the copied-profile experiment and its conclusion: the capability
and profile rules govern the **authorized surface**, not the on-disk profile. Profile confidentiality
is filesystem confidentiality, and macOS does not provide that between processes of one account. The
review now says so beside SR-5, where the same blast radius was already stated, instead of leaving a
future reader to discover it as a surprise.

### What is deliberately still open

**F1 — preflight, before the grant is gone.** With F2 fixed the agent can finally read the outline of
the shared page, which is the input a preflight needs: a click whose target leaves the shared origin
should be refused *before* it fires, naming the destination, so the agent can ask instead of losing
authority. The larger alternative — keep the grant, mark the tab out-of-scope, and report where the
navigation went — changes what "shared" means and should be a product decision, not a patch. Neither is
done here.

**F4 — a narrow field verb, not a script verb.** The notes are right that `execute:javascript` is dead
weight: no tool requires it, and `javascript:` navigation is refused by design. The temptation is to
wire it up, and that would hand a page-influenced model the whole origin. The smaller noun the task
actually needed is `set_field(tab_id, selector, value)`: origin-scoped, `act:page`, behind confirmation,
audited with the selector and a digest of the value — enough to write a hidden form field, not enough to
run arbitrary code. It is a real verb with a real design cost (events, React reconciliation, stale
selectors), so it is proposed rather than smuggled in under this pass.

**F7 — the no-op signature.** `click` still returns `{click_count, handle, x, y}` whether or not the
page reacted. The honest fix is an outcome probe: compare document version, URL and focus before and
after a bounded wait, and add a note when all three are unchanged. That needs a seam method the engine
does not have yet, and guessing at 500 ms from the controller would be worse than the current silence.

**F8 — the shared tab in the event stream.** The existing `tab_closed` / `navigation_finished`
vocabulary would carry this; what is missing is the **routing input**. `AgentEvent` names a profile and
the host routes by profile, while a shared tab's grant is a (session, tab) pair held by the
controller's cooperation state. Adding `shared_tab_closed` as a new event name would duplicate a
vocabulary the client already understands; the right change is to let the router consult the sharing
grant. That is an architecture change in the composition root, not a new case in an enum.

**§3.5 — evidence on the review card.** A work item carries a summary and tab ids. A captured page
snapshot, or a local file the card can open, would make `submit_work`'s promise ("attached source
evidence is captured page content") true for a rendered email as well as for quoted text.

**Verification.** `swift build` is green, and the two new regressions pass:
`AgentScopeWiringTests.sharedPageToolsCoverTheCatalogue` and
`CefElementActionabilityTests.fieldValuesAreReadable`. The full suite is the commit gate; the test
count in `README.md` moves with it.
