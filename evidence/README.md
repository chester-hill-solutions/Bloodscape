# Evidence receipts

Machine-written receipts from the browser's acceptance runs: `*-validation.json` and
`gate-ledger.json` record, per feature, what was launched, driven and observed on
which date, with the tool output that decided it. They are cited from
[`MASTER-PLAN.md`](../MASTER-PLAN.md), [`README.md`](../README.md),
[`ARCHITECTURE.md`](../ARCHITECTURE.md) and [`rust/README.md`](../rust/README.md).

These files used to sit beside the scripts that produced them in `spike/rune-cef/`
(the Rune/CEF spike). That spike is retired: the product is `rust/crab-app`, and its
build, test and package flow is `rust/` plus `.github/workflows/rust.yml`. The
receipts are kept here because the plan's claims should stay checkable, not because
anything still reads them at runtime.

Provenance, for anyone re-running a claim:

- The generators (`verify-rust-profiles.py`, `verify-gate-ledger.py`,
  `package-rust-browser.py`, `run.sh`) and the spike they belonged to remain in git
  history at `d4b29067`, under `spike/rune-cef/`.
- Receipt paths inside the receipts themselves still name `spike/rune-cef/...`; that
  is where they were written, and they are not rewritten.
- Dated notes in `.plan/` and `FIELD-NOTES-*.md` predate the move and may link to the
  old location; the content they describe is here.

Receipts dated after the Rust port describe `rust/crab-app` runs. The current
verification surface is `cargo +1.99.1 test --workspace` plus the unfocused
`scripts/shell-control.py` channel described in [`AGENT-SURFACE.md`](../AGENT-SURFACE.md).
