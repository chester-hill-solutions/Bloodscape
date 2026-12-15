# CrabScape UX engagement

Brief: small, user-visible UX improvements to the Rune chrome in `rust/crab-app/src`.
Authority: routine merge for in-scope work; no dist/ rebuild or commit without asking.

## Team
- EM: subagent session `ses_dbd7616d4ffeeOVCd9qudJoS4J` (owns the queue, edits, verification)
- PM: `ses_dbd7616d3ffea3XsEJXjYX7JF0` (product taste)
- UX: `ses_dbd7616cdffeSKuBSAQEKjSg0m` (journey, states, wording, accessibility)
- UI: `ses_dbd7616ccffem3uYz9b5xyttQ2` (hierarchy, layout, polish)

## Landed (uncommitted)
- Wave 1: Settings Escape; Library/Settings exclusivity; space-rename error visibility; Library removal feedback.
- Wave 2: single 154 pt context width; chat yields before the page; hover Rename pencil; Settings confirm/cancel/report/zoom/focus; download rows and failure reasons; reserved 26 pt notice bar; dead harbour radius removed.
- Wave 3 (running): tab-row density, active-tab contrast if a token fits, copy pass.

## Verification
- After wave 2: `cargo test -p crab-app` -> 182 passed, independently re-run.
- Wave 3 evidence pending.

## Deferred
- Approval-card focus ownership (needs focus tracking).
- Page zoom controls and tab shortcuts; delete space; first-run start page; per-profile grouping in Spaces.
- Tab-row active contrast may need a rune-kit token change.

## Next
1. Review wave 3 report, run fmt/check/test.
2. Rebuild and relaunch `dist/`.
3. PM/UX/UI final pass over the integrated result if the user wants it.
4. Commit only with the user's go-ahead.
