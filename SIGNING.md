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

- `com.apple.security.network.client`
- `com.apple.security.device.camera`, `com.apple.security.device.audio-input`
  (permission-gated, per-origin)
- `com.apple.security.personal-information.location`
- `keychain-access-groups`: `CGS99Q64W8.<bundle>.webauthn`, `CGS99Q64W8.<bundle>.auth` — passkeys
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
