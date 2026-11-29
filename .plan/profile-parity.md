# Rust profile parity — identity, switcher and persistence

Status: implemented and accepted (merged on `main`; bookmarks/downloads and Library panel
subsequently landed too). Packaged evidence is
[profile-slice-validation.json](../evidence/profile-slice-validation.json).
Owner: profile slice (person identity), Rust product. Supporting design;
[MASTER-PLAN.md](../MASTER-PLAN.md) owns scheduling.
Supersedes: the disposable `--profiles` A/B preview harness.

## Why

The Swift product ships profiles: separate browsing identities with their own
cookies, sign-ins and history, created and switched from a Profile menu. The
Rust port called that "complete" in R2 while the product still ran a disposable
two-profile harness (`Profile A` / `Profile B`, fixed storage ids) behind a
launch flag. This slice replaces the harness with the shipped feature and
removes the flag-only path.

Bar: **as good as the Swift product, or better.** Section 6 lists where this
slice is deliberately better.

## 1. Swift behaviour this keeps (the parity bar)

| Area | Shipped behaviour |
| --- | --- |
| Model | `id`, `storageID` (durable, stable across relaunch), `name`, `isIncognito`, `isAgentProfile`; flags are required, never defaulted |
| Persistence | profiles live in the workspace document (`schemaVersion: 7`); private profiles/spaces are projected out before writing |
| Switch | selects a space in the target profile; creates the space when the profile has none; never relabels the current space |
| Create | trims the name, refuses empty (`A profile needs a name.`), refuses a case-insensitive duplicate (`A profile named X already exists.`), mints a durable storage identity, adds a space and selects it |
| List | every profile except the dedicated agent profile, in document order; current one marked |
| Private | one session-only private space per window, reused on repeat; nothing written to disk |
| Agent | dedicated non-enterprise profile, excluded from the person's list, grant-bound, tabs ephemeral unless retained |
| Engine | each profile gets its own request context; storage type follows `isIncognito` |
| Copy | "Each profile has its own cookies, history and sign-ins. Switching profiles changes which space is active; it does not move the tabs you already have." |

## 2. What the Rust product does now

- `crab-state::Profile` is a typed view over the stored record (unknown fields
  survive a round trip), with `read_and_validate`, `validated_name`,
  `name_in_use` and `is_switchable` (`!is_agent_profile`).
- `WorkspaceDocument::open_profile` adds a record and its first space with one
  tab, atomically; `open_space_for_profile` adds a space to a profile that has
  none; `rename_profile` keeps identity and storage and renames spaces that
  carry the old profile name.
- Profiles are the product topology, not a preview: first run mints one durable
  "Personal" profile (profile id and storage id both random, lower-case) and one
  space. `--profiles` is accepted and is now a no-op so packaging scripts keep
  working; `--private-profiles` still opens a private space at launch.
- Validation refuses only what would cost the person data or identity: an
  unreadable record, two profiles sharing one storage identity, a second agent
  profile, a saved private profile. A dangling space or a duplicate display name
  loads (the tab/two names refuse individually) instead of refusing the file.
- The switcher lives in the context column above the tab list, opened from the
  always-visible `Profile · <name>` control, `⌘⇧P`, or a press.
  - list with `Stored on this Mac` / `Private — storage is not kept`, `Current`,
    `Switch`
  - `New profile` name field + `Create`; Enter submits
  - `Rename current profile` field + `Rename`
  - `New private space` (`⌘⇧N`), `Close` (Escape)
  - errors use the shipped copy; name/duplicate rules are the shipped ones
- Switching closes the omnibox and organization editors, keeps per-space chat
  drafts, clears pending dialogs for the old profile, and re-focuses the page.
- Focus for the new-name field uses the same deferred handshake as Cmd-F:
  skip the first poll, then assert Rune focus once the row exists.

## 3. Better than the shipped version

- **Rename exists** (the Swift model has `var name` but nothing mutates it).
- **The switcher is always visible** (one press), not hidden behind a menu, and
  is keyboard reachable (`⌘⇧P`, Escape, Enter). It is also reachable from a
  native **Profile** menu (`Change Profile…` ⌘⇧P, `New Profile…`), appended to
  Rune's standard menus rather than replacing them.
- **Storage is keyed so a rename cannot move cookies**; the Rust engine id is
  durable, so no launch-time id remap or cross-store re-pointing is needed.
- **Creation is atomic**: the record and its space land together, so the Swift
  "engine profile without a space" orphan cannot happen here.
- **Delete exists** with a two-step confirm: its tabs are closed, its spaces,
  archived copies and drafts leave the document, and its cache directory is
  removed immediately when Chromium has released the files. A startup purge
  removes any profile directory the workspace no longer names, which is the
  reliable point after a delete, a crash or a replaced workspace. The last
  profile and the agent profile are refused.
- **Loading is tolerant**: cosmetic damage (dangling space, duplicate name) no
  longer blocks the whole workspace; only identity/privacy damage does.
- **Creation rules are enforced on load too** (unique storage identity, single
  agent profile), which the Swift decoder does not check.

## 4. Deliberately not in this slice

| Item | Why | Where |
| --- | --- | --- |
| Per-profile bookmarks/downloads scoping | **Done since this slice** — `bookmarks.json`, `downloads.json`, toolbar star (`⌘D`) and Library panel (`⌘Y`) are implemented and profile-scoped on `main` | Done |
| Per-site permission memory keyed by storage id | Permission memory persistence is not ported yet | R4 |
| Agent per-session spaces (`Agent — <client>`) | R5 agent service work, independent of person profiles | R5 |
| Importing a Swift `workspace.json` | Deliberately out of scope per [MASTER-PLAN.md](../MASTER-PLAN.md) §4 | Out of scope |

## 5. History (per-profile attribution)

`crab-state::History` is a bounded, newest-first visit log written to
`history.json` next to the workspace. It keeps the shipped snapshot shape
(`{entries:[{id,url,title,visitedAt,visitCount,profileID?}]}`, dates as seconds
since 2001) and preserves unported fields. Rules:

- Only settled `http(s)` pages with a host are recorded; repeats of
  `(url, profile)` update their row and move it to the front, and a real title
  upgrades a placeholder.
- Attribution is the tab's own space profile. Agent and private profiles are
  never recorded.
- A scoped reader (`recent_in_profile` / `search_in_profile`) never returns
  unattributed or foreign rows; the person's unscoped view keeps every row.
- Ranking matches the shipped one: title prefix > title contains > address
  prefix > address contains, with recency as the tie-break.
- Deleting a profile removes its rows, so its visits cannot resurface in
  another profile's suggestions.
- The omnibox adds history rows for the current space's profile, after open
  tabs, skipping URLs already open in the space. `Target::History` revalidates
  profile + candidate membership before navigating.
- A malformed `history.json` is moved aside as `.corrupt-<n>` and an empty log
  starts; history is convenience state and must not block startup. Writes are
  atomic (temp + fsync + rename) and independent of the workspace write.

Limits: only the active tab's settle is observed, so a background tab records
when it is next active and settles again. (History UI, `bookmarks.json` and
`downloads.json` have since landed in the Library panel on `main`.)

## 6. Evidence

Automated: `crab-state` profile contract tests (typed record, round trip,
storage/name rules, tolerant load, space-per-profile, rename coherence, delete
with archive purge and last-profile refusal) and `crab-app` tests (first-run
topology, create/duplicate/empty copy, switch with draft retention,
space-on-switch, rename, private reuse, restart projection, duplicate-storage
refusal, engine context kind, Escape routing, delete selection and refusals).
`crab-cef` tests cover cache-directory removal, symlink refusal and orphan
purging.

Native: [profile-slice validation receipt](../evidence/profile-slice-validation.json)
(create → rename → private → switch → restart, then delete → confirm → startup
purge, with the workspace projection and clean exits).

## 7. Open risks

- The switcher is constrained to the 164 pt context column, so a long profile
  list scrolls in a bounded region rather than opening a sheet. The list, create,
  rename and private controls stay reachable; a wider surface needs the Rune
  overlay work.
- The history store has one writer in the app and no cross-process lock; a
  second instance on the same support directory would interleave writes (the
  workspace store already refuses that case).
- Profile directories are named from the engine profile id, not `storageID`.
  Both are durable in Rust, so a rename cannot move data; if ids are ever
  reminted, storage must move to `storageID`.
- A saved workspace from the Swift product is refused, not migrated (see
  Section 4). Nothing writes to a real profile directory yet.
- The native journey is reproducible:
  `../evidence/verify-rust-profiles.py` drives the app through the
  accessibility API (press and value actions) and window-id captures, so it
  does not depend on the window being frontmost. Key events target the
  frontmost app and are never used. The verifier requires an executable name no
  other running crabscape build uses, because macOS accessibility resolves by
  name.
