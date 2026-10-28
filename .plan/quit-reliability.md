# Quit reliability — 2026-10-26

The reported symptom was a disappearing window followed by a browser that stayed running or
needed Force Quit. The person was using the usual `dist/CrabScape.app`, dated October 25,
rather than a newer preview. All reproductions used disposable profiles and local fixtures.

## Reproduction and cause

- The usual bundle reproduced the quit timeout twice after completing its browser checks.
  It lacked the existing embedded-view close and deferred-termination patches. Its sampled
  main thread was still processing the application event loop, waiting for browser closure.
  Evidence: `/private/tmp/crab-usual-quit.log`, `/private/tmp/crab-usual-quit-repeat.log`,
  `/private/tmp/crab-coop-handoff-e88yskxp/first-launch-quit-sample.txt`.
- The newer Connect preview exited after the first run, but hung inside `cef_shutdown` when
  quit immediately after relaunch. The sample placed shutdown inside the main dispatch queue's
  deferred-termination block. Chromium's nested native cleanup loop could not drain that queue.
  Evidence: `/private/tmp/crab-current-quit.log`,
  `/private/tmp/crab-coop-handoff-w5ov68nq/restored-launch-quit-sample.txt`.
- A regression reproduced the same queue dependency without loading Chromium: the termination
  action entered a bounded native loop and waited for main-queue cleanup. It failed before
  the scheduling change, then passed. Red log: `/private/tmp/crab-quit-regression-red.log`.

## Change

`CefDeferredTermination` schedules through the native run loop, allowing the CEF callback and
main dispatch queue to unwind. `CefRuntime` sends both final-browser and empty-registry quits
through that path, rechecking browser readiness before shutdown. Existing before-unload
behavior and popup isolation remain covered by their regression tests.

The packaged probe now requires natural process exit after every successful run. Previously,
only `--save-relaunch` asserted that; ordinary runs could hide a hang through final cleanup.
A timeout captures the test-owned process before cleanup and fails the run.

## Verification and delivery

- `./scripts/check.sh`: all gates pass, 1,367 tests (699 XCTest + 668 Swift Testing).
  Log: `/private/tmp/crab-quit-final-check.log`.
- Two packaged quit-and-relaunch runs pass, including quick quit after restart, passive archive
  restoration and the final draft edit. All four processes exit naturally, with observed waits
  of 3.82s/1.38s and 1.87s/0.29s. Logs: `/private/tmp/crab-fixed-quit.log` and
  `/private/tmp/crab-fixed-quit-repeat.log`.
- Packaged and verified `dist/CrabScape-QuitFix.app`; updated the usual `dist/CrabScape.app`
  from that verified package. Both have a valid deep, strict local ad-hoc signature.
- The updated usual bundle passes the ordinary probe and exits naturally (3.10s observed
  wait), confirming the default probe enforces shutdown at the delivered app's normal path.
  Log: `/private/tmp/crab-usual-fixed-quit.log`.
- Previous usual bundle retained at
  `/private/tmp/crab-quit-backup-rmtr7xnw/CrabScape-previous.app`.

Preventive measure: a browser interaction report is insufficient for a shutdown check. Require
natural exit of the exact delivered package; exercise immediate quit after a real restart.
