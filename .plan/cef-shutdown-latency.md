# Intermittent CEF shutdown latency

Discovered while verifying pane focus on 2026-10-26. This remains open; pane focus is not established
as the cause. The Mac was locked during these comparisons. Every run used a fresh loopback fixture
and disposable profile; the person's normal app/profile were not used.

## Reproduction and evidence

Run `spike/tools/pane-workspace-probe.py --app <debug app> --focus-qa` and create the printed finish
marker immediately after ready. Compare `--native-qa` with the same procedure. The runner requires
natural exit within ten seconds and reports failure if it misses that deadline. Diagnostic sampling
uses `-mayDie` and retains errors; a sampler failure must not be mistaken for a missing process.

Temporary timestamped CEF tracing established that DoClose, native detach, OnBeforeClose and registry
cleanup all finish within about twelve milliseconds in both modes. Final termination runs outside the
main dispatch queue through the existing native RunLoop deferral. Slow runs spend their time inside
`cef_shutdown`, after the last browser is gone. Temporary tracing has been removed from the sources.

- Three focused repeats exited naturally with observed waits of 0.36, 0.02 and 9.51 seconds:
  `/private/tmp/crab-focus-instrumented-repeat-summary.json`.
- A subsequent focused run took 13.8 seconds in `cef_shutdown`, then exited zero naturally during
  diagnostics. Its main thread waited in a native Mach receive inside stripped CEF frames:
  `/private/tmp/crab-pane-workspace-5tzik_44/early-shutdown-sample.txt`.
- The matching focus-off run also exceeded the deadline, with its main thread sleeping inside CEF.
  It remained alive through diagnostics and required cleanup of that test-owned process. This is
  correctly recorded as a failure:
  `/private/tmp/crab-pane-workspace-byjyqbhb/early-shutdown-sample.txt`.

Export-nearest CEF symbols do not identify the internal waiter. There is no evidence of a Swift or
main-dispatch self-wait in these traces. The exact engine/subprocess cleanup cause remains unknown.

## Next investigation

- [ ] Reproduce on an unlocked idle desktop and compare with the same CEF runtime without the
  browser's feature layer.
- [ ] Obtain matching internal CEF symbols or capture the specific waited subprocess/cleanup task.
- [ ] Make a targeted fix and verify it against repeated focus-on and focus-off natural exits.

Do not change the quit deadline, force successful process exits, or describe this issue as fixed
because a later run passes. Keep this separate from the verified pane-placement and live-page behavior.


## Cooperation smoke, 2026-10-31

The final agent-workspace preview passed all cooperation interactions and saved the last draft,
then missed the10-second natural-quit gate in `/private/tmp/crab-coop-handoff-77realvq`.
The old cooperation sampler produced no file and discarded its error, so this run cannot identify
an internal CEF waiter or establish the same cause. Its diagnostics now match the pane probe's
bounded `-mayDie` capture and retain return code, output, elapsed time and post-sample process state.
The quit deadline stays10 seconds.

An identical retry passed actual quit/relaunch and last-edit restoration, exiting naturally in0.44s
and0.18s (`/private/tmp/crab-coop-handoff-yg_95azp`). This does **not** close the intermittent issue.
