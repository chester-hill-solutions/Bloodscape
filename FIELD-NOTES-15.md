# FIELD NOTES 15 — Page text is mostly a phone-country dropdown, and capacity counts ghosts

Session: 2026-11-06. Marking pledge-form submitters as Lee #1 in Liberalist Quick Mark, 37
contacts. This note records only what the browser surface did and what it should do instead;
the VAN-side driver — including the survey copy change that silently broke it — belongs with
the skill (`.opencode/skills/liblist-lee-1/`).

Three things cost time. None of them was the site.

## 1. Two thirds of a page's text is one `<select>`'s option list

`get_page_text` on the Quick Mark screen returned **8,188 characters**. Of those, the span
from `Country Code` to `Phone` — the option list of a single phone-country `<select>` — is
**5,353 characters (65%)**, 238 options:

```
Country Code
US, +1 (United States)
CA, +1 (Canada)
GB, +44 (United Kingdom)
…
ZW, +263 (Zimbabwe)
Phone
```

The result grid the caller actually wants sits at the very end, past all of it. An agent
that reads page text to answer "did this search find anyone" is, by character count, mostly
reading a phone-country dropdown. In this session that is exactly how the driver decided
match/no-match, and the failure mode was silent: it looked at the wrong end of the document
and reported a false negative rather than an error.

Long option lists are not rare — country codes, provinces, saved-list pickers, time zones.
Collapse any `<select>` with more than ~20 options into a single line
(`<select name="country"> … 238 options …`), behind an opt-in
(`include_option_lists=true`) for callers that genuinely need the values. A `mode=content`
that omits option lists and hidden inputs would cover the common case.

## 2. `selector` reads as a scope, behaves as a match

The catalogue says: *"Pass selector to scope the read to one CSS selector's matches."* Read
as "return the interactive elements inside this container", which is how I used it — and it
returned almost nothing:

```
get_element_handles selector="#…gvList"        → 1 element  (role=passage: the table itself)
get_element_handles selector="#…gvList a"      → 22 links
get_element_handles selector="#…gvList select" → 12 comboboxes
```

The tool is right; the sentence is ambiguous. A container matches, so you get the container.
I concluded "scoping is broken" and went looking for a bug that did not exist. One clause
would have prevented it: *"returns the matching elements themselves; append a descendant
selector (`#grid a`) to reach their children."*

The second half is the more interesting one: even scoped, **22 links against 12 selects**.
The grid is rows, but the surface hands back cells, so row boundaries have to be inferred
from document order (select, link, select, link …). That inference is where this session's
near-miss came from — a nav link containing a comma was counted as a person, which shifted
every name onto the previous row's select. On a surname search the driver would then have
written the same survey response to every relative. It was caught only because a verification
read printed the sidebar title `My List (2,659 People)` where a person's name belonged.

This is FIELD NOTES 12 §2 again, from the other side: a `read_table(selector)` that returns
row arrays would remove the whole class. Until then, callers should be told plainly that
handles are cells and row grouping is their problem.

## 3. Capacity counts dead clients, and the two verbs disagree about whether the browser is up

`crab doctor` reported **`clients: 4/4`**, listing four clients that had connected 23 hours
earlier. Every one of their pids was gone:

```
$ for p in 314 1472 24471 76211; do ps -p $p -o comm= || echo dead; done
dead
dead
dead
dead
```

FIELD NOTES 12 §1 covers *idle but alive* clients holding slots. This is the worse variant:
registrations for processes that no longer exist. They do not evict, so the count stays full
across a crash until the app itself is relaunched — which is what happened here (relaunch →
`clients: 1/4`). A session that crashed with four registered clients can come back to a
surface that refuses every new one, and the error names the deadline, not the cause.

Drop registrations whose pid is gone when the file is read, and have `doctor` print
`4/4 (4 stale)` rather than implying four live agents.

The same moment produced contradictory guidance from the two CLI verbs:

```
crab status  → health: no_browser … Relaunch crab-browser.
crab doctor  → status: schema 1, listener listening
               clients: 4/4 …
```

Both were true — no browser process, socket still bound — but a reader cannot tell whether
the socket is usable. `status` should distinguish "socket up, browser down" from "no
surface at all", and say which one to fix.

## 4. Minor: the bundle the CLI expects is not discoverable

The documented path `dist/CrabScape.app` does not exist in a source tree that has not been
bundled; what is there is `dist/CrabScape-W1.app` and `dist/CrabScape-Capacity.app`. A
maxdepth-6 search of `$HOME` finds no `CrabScape.app` anywhere on the machine, so the
documented path is not merely stale in this checkout — it does not exist. All three bundles
share the bundle id, so any of them is the right thing to launch, but nothing says so.
`crab doctor` already reads the discovery file; it could also print the bundle path it last
ran from, and `status` could name a bundle that exists on disk.

## What this asks of the browser

- Collapse long `<select>` option lists in `get_page_text`, opt-in to include them.
- Say in the catalogue that `selector` returns matches, not descendants — or return a
  `descendants` count alongside so the caller can tell the difference.
- Provide `read_table(selector)` returning rows; cell handles are the wrong shape for grids.
- Expire client registrations whose pid is gone, and label them stale in `doctor`.
- Make `status` and `doctor` agree on "socket up, browser down".
