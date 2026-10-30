# crab-browser — signing, entitlements, notarization

## Team

| | |
|---|---|
| Organisation | Chester Hill Solutions Inc. |
| Team ID | `CGS99Q64W8` |
| Program | Apple Developer Program — enrolled as **Organization** |
| Account Holder | Nathaniel Arfin |
| Role on this account | **Account Holder** |
| Membership renews | 2027-09-24 |

> No phone number or street address recorded here on purpose — neither is needed for signing,
> and they don't belong in a repository.

**Being Account Holder matters.** It means both certificate types below can be minted, and any
pending agreements accepted, without waiting on another person. So this blocker is purely
mechanical: *generate and install the certificate*. There is no organizational dependency left.

> ⚠️ **Select the team explicitly when creating it.** The expired cert on this machine is
> `Apple Development: Nathaniel Arfin (X54N4L2KEP)` — same person, but a **personal** team.
> Xcode defaults to the personal team, so it is easy to recreate the wrong-team certificate a
> second time. In **Manage Certificates…**, confirm the team selector reads
> *Chester Hill Solutions Inc. (CGS99Q64W8)* **before** pressing **+**.

## Current state on this machine (verified)

```
security find-identity -v -p codesigning   →  0 valid identities found
```

The *only* Apple Development certificate in the keychain is:

```
subject: CN=Apple Development: Nathaniel Arfin (X54N4L2KEP), O=Nathaniel Arfin
notBefore: 2025-06-02   notAfter: 2026-06-02   ← expired
```

That certificate is the wrong **team** (`X54N4L2KEP`), the wrong **entity** (an individual,
not Chester Hill Solutions Inc.), and it expired ~4 months ago. There are also no provisioning
profiles installed.

**So nothing can be signed for `CGS99Q64W8` yet** — which is why the spike fell back to ad-hoc
signing. Knowing the Team ID is necessary but not sufficient.

## What to install

Two different certificates for two different purposes:

| Certificate | Needed for | Team role required |
|---|---|---|
| **Apple Development** | local development, App Sandbox, keychain access groups, running on this Mac | Developer or Admin |
| **Developer ID Application** | distributing outside the App Store + notarization | Account Holder or Admin |

Steps:

1. Xcode → **Settings → Accounts** → sign in with the Apple ID for
   *Chester Hill Solutions Inc.* (Nathaniel Arfin). If a program agreement is pending, Xcode
   surfaces it here — the Account Holder can accept it directly.
2. Select the team **Chester Hill Solutions Inc. (CGS99Q64W8)** → **Manage Certificates…** →
   **+** → **Apple Development**. Add **Developer ID Application** in the same visit if you'd
   rather unblock distribution now than come back to it later — as Account Holder you can mint
   both.
3. Confirm it took:

```sh
security find-identity -v -p codesigning
```

> Apple Development certificates expire after roughly a year — the one above expired after
> exactly one. Budget for renewal; a lapse mid-development silently drops you back to ad-hoc.

## Why this is urgent, not cosmetic

This is not just "the keychain prompt reappears". Without a stable signing identity, an
**ad-hoc-signed release build cannot start**.

`cef bundle` builds in **release**, and CEF's `safeStorage = .automatic` resolves to the *real
keychain* for release builds. That produces the modal

> *"CrabApp wants to use your confidential information stored in 'Chromium Safe Storage'"*

dialog — which is drawn by `securityd` and therefore **blocks launch**: no window, no renderer
processes, no CDP endpoint. Nothing in the app's own logs says why.

Development works around it by using CEF's mock keychain (`--use-mock-keychain`), which is
correct for a dev build and **wrong for real browsing profiles** — the at-rest cookie
encryption becomes decorative. So the workaround cannot ship.

Two related traps worth knowing:

- **Killing the app does not dismiss that dialog.** It is owned by `SecurityAgent`, not by the
  app, so it survives the process and looks exactly like a live bug. Confirm by killing the app
  and checking the dialog is *still* on screen.
- **CEF applies the mock-keychain switch via `onBeforeCommandLineProcessing`**, so it does *not*
  appear in `ps`. Absence from the process command line is not evidence the policy was ignored.

## Daily-driver build: persistent logins and the keychain

The browser persists personal sessions by default (`BrowserSettings.persistSessionCookies`, read
at launch in `CrabMain`). Agent sessions are temporary unless the person enables **Remember agent
logins**; remembered agent cookies use a separate `crab-agent` profile directory.

| Build | Credential storage | Chromium sandbox | Distribution |
|---|---|---|---|
| `scripts/bundle.sh`, valid signing identity | System Keychain | Disabled | Identity-signed development build |
| `scripts/bundle.sh`, no identity | Mock keychain | Disabled | Ad-hoc signed for local testing |
| `scripts/release.sh --package` | System Keychain | Enabled | Developer ID signed candidate |
| `scripts/release.sh --notarize` | System Keychain | Enabled | Notarized and stapled candidate |

Two bundle flags, deliberately **not** one:

- `CrabDistribution` — written by `release.sh`. Enables the Chromium renderer sandbox.
- `CrabSystemKeychain` — written by `bundle.sh` when it signs with a real identity. Selects the
  system Keychain instead of CEF's mock one.

They used to be the same flag, which meant a development build could not use the real Keychain
without also claiming to be a distribution build (and turning on the sandbox). Now the Keychain
follows the *identity*, and the sandbox follows the *distribution decision*. A build with no valid
identity keeps the mock keychain, because an unstable ad-hoc identity blocks launch behind a
`securityd` prompt on every rebuild.

Development profile encryption with the mock keychain does not provide production credential
protection.

For distribution, install a valid **Developer ID Application** identity and configure a notarytool
Keychain profile. Supply `CRAB_SIGNING_IDENTITY`, `CRAB_NOTARY_PROFILE`, `CRAB_VERSION`, and
`CRAB_BUILD_NUMBER`, then run `./scripts/release.sh --preflight`. Use `--package` to build and sign,
and `--notarize` to also submit, staple and verify. `CRAB_UPDATE_FEED_URL` optionally configures the
HTTPS update feed, and `scripts/update-feed.sh` writes the manifest with the archive's SHA-256.
Installation remains a person action, and it only proceeds when the digest matches and the new bundle
is signed by the same Apple team as the running app.

### The CEF sandbox library is signed separately

A distribution bundle turns CEF's renderer sandbox on. `libcef_sandbox.dylib` is loaded **inside
each helper**, and macOS refuses to map it when the helper and the library have different Team IDs:

```
cef-helper: sandbox initialization failed: dlopen failed … different Team IDs
```

`codesign` on the framework bundle does **not** descend into `Versions/A/Libraries`, and
`bundle.sh`'s `--deep` leaves those libraries ad-hoc. `release.sh` signs every Mach-O file in
`Libraries/` before signing the framework; that order is what makes the distribution policy work.
Measured locally on 2026-10-29/30: with that order and `CrabDistribution=true`, the app launched
with **0** sandbox-init failures, no V8 OOM, **0** GL load failures, no GPU-process exits, read page
text, passed the full boundary smoke, and passed `install-page-smoke.sh` twice. The first attempt,
signed only with `bundle.sh --deep`, failed with the message above; signing only
`libcef_sandbox.dylib` fixed the sandbox but left `libGLESv2.dylib` ad-hoc, so the GPU process still
failed to initialize and rendering fell back to software. Sign **all** of `Libraries/`.

`release-boundary-smoke.sh` now refuses a `CrabDistribution` bundle whose sandbox library is not
signed by the app's team, so dropping the `Libraries/` loop from a future release script fails a
gate instead of shipping a browser whose renderer cannot start under sandbox.

### Rolling back a release

The app never installs a version that is not **newer** than the one on disk, so rollback is
supersession, not downgrade:

1. Build and notarize the fixed version. It must be higher than the bad one; that is what makes the
   feed offer it to people already on the bad build.
2. Publish the archive, then the feed that names it. `scripts/release.sh --notarize` writes
   `dist/update-feed.json` from the notarized zip when `CRAB_UPDATE_ARCHIVE_URL` is set.
3. If the bad build must stop being used, set `minimumSupportedVersion` to the first build that
   contains the fix. A build below the floor is told the update is **required** and is still shown
   the install button.
4. If the fix does not exist yet, leave the feed pointing at the last good release. Clients on the
   bad build are not offered a downgrade (deliberately: a served old-but-validly-signed release must
   not walk someone back to a known vulnerability), so they need the manual download from the
   support page. Say so in the release notes and the support runbook.

The release workflow verifies the nested signatures and requires the CEF sandbox library. Actual
sandbox startup and Keychain behavior still need validation with the publisher's certificate;
this development machine currently has no valid signing identity.

### Preflight fails closed — dry-run, 2026-10-29

`scripts/release.sh --preflight` was exercised against this machine (only an Apple Development
identity installed) to prove each gate stops before building. Every case failed with the intended
message rather than proceeding to a partially signed artifact:

| Input | Result |
|---|---|
| no environment | `CRAB_SIGNING_IDENTITY is required; ad-hoc signing cannot produce a release` |
| `CRAB_SIGNING_IDENTITY=-` | `ad-hoc signing cannot produce a release` |
| the installed Apple Development identity | `the requested valid Developer ID Application identity is not installed` |
| `CRAB_VERSION=v0.2` | `CRAB_VERSION must contain one to three numeric components` |
| `CRAB_BUILD_NUMBER=0` | `CRAB_BUILD_NUMBER must be a positive integer` |

`--package` and `--notarize` are still unexercised: they need the Developer ID certificate and a
real notarytool profile. That first run is A1, and `.github/workflows/release.yml` is the same path
on CI.

A **private space** always uses an in-memory profile. Its URLs, history, archive entries, download
rows and work results are not written to disk.

## Bundle identifier — decided, and worth confirming

**`com.chesterhillsolutions.crabscape`**, set in `Sources/CrabApp/cefapp.json` — which is the single
place the `cef bundle` plugin reads it from. Until now it was that plugin's own default,
`com.cefswift.crabapp`, which is nobody's identity, so every build was carrying someone else's.

Two things to be deliberate about, which is why this is written down rather than just changed:

- **The domain is inferred from the repository's org name.** An earlier note here suggested
  `in.chesterhill.crabbrowser` — a *different* domain, and a name from before the app was called
  CrabScape. If the right domain is `chesterhill.in`, change `bundleIdentifier` in `cefapp.json`:
  it is one line, and this is the cheap moment for it, because nothing persists under the current
  identity yet.
- **It is the prefix for the keychain access groups** (`CGS99Q64W8.<bundle>.webauthn`, `…auth`) and
  the identity the agent surface reports (`AGENT-SURFACE.md` §6). Changing it *after* entitlements
  harden invalidates keychain groups and passkey credentials — which is exactly why it was decided
  before them rather than alongside them.

Deliberately **not** set here: `minimumSystemVersion`. The deployment target belongs to `Package.swift`,
and two places to change one version is how the two drift.

## Entitlements we will need

Mirroring what Arc requests (see `re/REPORT.md` §1), but only as actually needed:

> As built, the App Sandbox is **off**, so none of the sandbox-scoped device entitlements below are
> applied: `scripts/entitlements/app.plist` is deliberately empty and TCC gates on the
> `NS*UsageDescription` strings instead. The list records what turning the sandbox on would require.

- `com.apple.security.network.client`
- `com.apple.security.device.camera`, `com.apple.security.device.audio-input`
  (permission-gated, per-origin)
- `com.apple.security.personal-information.location`
- `keychain-access-groups`: `CGS99Q64W8.org.chromium.Chromium.webauthn` — passkeys. Two details here
  fail *silently* if wrong, so both are worth stating:
  - The group must end in **`.org.chromium.Chromium.webauthn`**. That is the suffix Chromium's Touch
    ID backend checks (`touch_id_context.mm`); a group named after our own bundle id is accepted by
    macOS and then ignored by Chromium, leaving passkeys switched off with no error a person sees.
  - The `CGS99Q64W8` prefix must equal the **Team ID (OU)** of the certificate that signs the app.
    It is therefore not hand-written into the checked-in plist: `scripts/render-entitlements.sh
    <identity>` reads the OU from the certificate and emits the plist to sign with, and both
    `bundle.sh` and `release.sh` go through it. Signing ad-hoc cannot carry this entitlement at all.
  - It also requires an **embedded provisioning profile**, not just a certificate. Measured on this
    machine: signed with a valid Apple Development identity and the group, but no
    `Contents/embedded.provisionprofile`, the process is **SIGKILLed at exec** (exit 137, nothing on
    stderr, "Launch failed … launchd job spawn failed"). So `render-entitlements.sh` emits the group
    only when the bundle actually carries a profile, and otherwise reports `passkeys: off`. Closing
    that gap means an explicit App ID for the bundle in the developer portal and a Mac Development
    profile matching it — a deliberate step, not an accident of signing.
- later, if we do sidebar sync: iCloud/CloudKit — **one** provider only, per
  `ARCHITECTURE.md` §4

### The App Sandbox: **off**, like Arc

**Decided: no App Sandbox.** Arc ships without it — the RE found no `com.apple.security.app-sandbox` in
its entitlements — and no Mac App Store goal has been stated, which is the only thing the sandbox is
*required* for. Turning it on constrains filesystem and process access in ways that are awkward for a
browser and would need real entitlement work for the things this app actually does (downloads, the
agent's own Unix socket and loopback port, profile storage outside a container).

Note this is separate from Chromium's own renderer sandbox, which CEF configures independently
(`CefSwift` wires it; off by default for ad-hoc dev builds, and a different decision from this one —
that one is about untrusted *page* code, this one about the app's own filesystem reach).

Revisit only if the App Store becomes a goal; the entitlement set above is written for the sandboxed
case so that the work is scoped if the answer changes.

Turning the App Sandbox **on** constrains filesystem and process access in ways that are awkward
for a browser, but is required for the Mac App Store. Leaving it **off** is what Arc does.

Decide this before entitlements harden — it changes the file-access story across downloads,
imports, and profiles.

## Verification commands

```sh
security find-identity -v -p codesigning                 # identity exists
codesign -d --entitlements - dist/CrabSpike.app          # what got baked in
codesign --verify --deep --strict --verbose=2 dist/CrabSpike.app
spctl -a -vvv -t exec dist/CrabSpike.app                 # after notarization
```
