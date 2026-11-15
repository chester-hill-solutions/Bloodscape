# CEF 150 persistent-profile clear-data assessment

**Status:** No complete, safely verifiable profile-data clear operation is exposed by the pinned CEF API. Do not add a partial “clear data” button or promote `AUTH-05`. The user has explicitly approved a gate exception; `AUTH-05` remains Not run.

**Gate decision (2026-11-14):** The user approved the explicit exception recorded in [`auth05-gate-exception.json`](auth05-gate-exception.json). `AUTH-05` remains **Not run** and is excluded from this candidate gate's exit criteria only; this is not a pass and does not authorize a partial clear action. The remaining 74 cases and all other exit checks still apply.

## Scope and evidence

The isolated candidate is pinned to CEF `150.0.9+g81b0088+chromium-150.0.7871.46` (CEF commit `81b0088fd5b9e56fdf0f3c45a33f7a40a755013e`). Its persistent profile cache roots are `<CRAB_RUNE_SUPPORT>/cef/{persistent,left,right}`; the host refuses the live browser support directory and symlink escapes.

The pinned CEF 150 C API headers expose these scoped deletion operations:

| Store | Available operation | Pinned header |
|---|---|---|
| Cookies | Delete cookies by URL/name or all cookies; async completion reports number deleted | `include/capi/cef_cookie_capi.h:105-119,193-204` |
| HTTP authentication credentials | Clear credentials added through auth callbacks; async completion | `include/capi/cef_request_context_capi.h:217-224` |
| Certificate exceptions | Clear exceptions; async completion | `include/capi/cef_request_context_capi.h:205-215` |
| HTTP cache | Clear HTTP cache; async completion (API 14400+) | `include/capi/cef_request_context_capi.h:363-371` |
| Active/idle connections | Close connections; this is not a data deletion API | `include/capi/cef_request_context_capi.h:227-234` |

The pinned `cef_request_context_capi.h` and `cef_cookie_capi.h` expose no complete remove-site-data/clear-storage operation for localStorage, IndexedDB, CacheStorage, service-worker registrations, or all origin-bound data. `CefProfile` creates a persistent request context at the profile path (`Vendor/CefSwift/Sources/CefKit/CefProfile.swift:61-65,120-137`); its public API does not provide a context-destroyed callback or a verified “all stores flushed and closed” barrier that would make deleting that directory while the process remains alive demonstrably safe.

## Decision

- Do not ship a partial clear operation and describe it as “clear profile data.” Clearing cookies/cache/auth while leaving origin storage would be misleading and could leave sign-in state behind.
- Do not delete a persistent profile directory after merely closing browsers or releasing the Swift wrapper; the available CEF API evidence does not prove all storage backends have released the files.
- Keep `AUTH-05` **Not run** under the explicit exception above. Reopen it if a complete CEF API or separately reviewed and proven profile-retirement contract becomes available.

No browser was launched and no profile directory was read, cleared, or removed for this assessment.
