# Signing in with CrabScape

| What you want to do | Where to start | What it changes |
|---|---|---|
| Lock the browser | **CrabScape → Account & Security… → Require Mac authentication** | Access to all windows and profiles in this workspace |
| Sign in to a website | The site's own sign-in page | The site's session in the current WebKit profile |
| Link a Google identity | **Account & Security… → Check Google Link** | A local Keychain entry for one regular profile |

Each works independently. Linking Google leaves your website cookies and browser
lock alone. You can browse without linking an account.

## Browser lock

Turn protection on with a fresh macOS check. Use Touch ID where available or
your Mac login password. CrabScape receives the result of the check. It has
no separate PIN and stores no biometric data. New workspaces start with the
lock off. Turning it off requires another check.

Press **⌥⌘L** to lock. Sleep, display sleep and switching users also lock a
protected workspace. CrabScape hides the windows, suspends playback, stops
camera and microphone capture, cancels outstanding site requests and ends
agent sessions. On launch or wake, choose **Unlock** when you're ready.
Cancellation keeps the browser locked. Reconnect agents and share tabs again
after unlocking.

Protection gates the browser, CLI and local agent connections. An unlocked
browser holds a lease on an empty private `browser-lock` file. Quitting or a
crash releases it. Resetting preferences leaves protection in place. The
support folder remains unencrypted and accessible to other programs running
as your Mac user.

## Website sign-in and passkeys

Use the website's form and redirects as usual. A browser-managed HTTP
authentication challenge waits under **View → Review Page Requests…** (⌥⌘R).
Check the origin before entering credentials. The password is submitted to
WebKit for that challenge only. Cancel if the connection is insecure or the
origin is unexpected. A different tab can keep working while a page waits.
Finish composing text before opening the review. If the sign-in window is
minimized or another window is active when the sheet returns, CrabScape
cancels the request and clears both fields. Reload the site to try again.

**Account & Security… → Website passkeys** reports this build's access.
Browser-wide platform passkeys require [Apple's managed browser
entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.web-browser.public-key-credential).
Local builds without that entitlement cannot request access. On eligible
builds, choose **Allow Passkeys…** if offered. Individual sites still depend
on WebKit, macOS configuration and the credential provider.

Some providers reject embedded browsers or depend on a scripting connection
to the opening tab. CrabScape opens managed tabs without that connection.
In a regular profile, **View → Open Site in Default Browser…** shows the
HTTPS home address for review. Choose **Open Site** in that window to open
just the origin, including a nondefault port. Changing the page or profile
invalidates the review. Paths, query parameters, fragments and cookies stay behind.
Start the sign-in again there. The resulting session stays in that browser.

### Sessions and privacy

- Tabs in the same regular profile share its WebKit store. Site cookies can
  survive relaunch according to site policy. Private browsing uses temporary
  storage. Each newly initialized workspace gets independent storage IDs.
- Existing profiles keep their storage IDs and saved logins. Two older
  workspaces with the same `personal` or `agent` storage ID can still share
  data under the same application identity. You can [separate older
  profiles](#separate-older-profiles). Copying `workspace.json` also copies
  its IDs, even for a new profile. Start a fresh workspace for an independent
  copy.
- WebKit receives the full live redirect. Recognized OAuth, SAML and
  credential-bearing addresses are excluded from history, bookmarks,
  retained Agent results, download source addresses and saved page metadata.
  Those tabs restore as `about:blank`. Shell snapshots suppress the address
  and title. If the site removes a callback from its address but leaves that
  URL in the page title, CrabScape shows **Sign in** in place of the title.
  Finish signing in before sharing the page. Ordinary query strings, `state`
  filters and anchors are preserved.
- These checks recognize URL fields. A site can still display sensitive
  information in its content. Check excerpts, screenshots and notes before
  sending them. Existing backups are left intact.

### Manage website data

Open **Settings → Website Data…** or **View → Website Data…** in the profile
you want to manage. Search for a site, select its row and choose **Remove…**.
WebKit groups sites by domain, so removing `example.org` can also sign you
out of `mail.example.org`. Clear the search to enable **Remove All…** for
the whole profile. Confirm removal in the same Website Data window. If you
switch to another window before removal starts, review the site again.

Choose **Cookies** in this sheet or **View → Cookies…** to inspect cookies
for the same profile. Search by domain or name. Each row shows whether the
cookie requires a secure connection (**Secure**), is hidden from page scripts
(**HttpOnly**) and when it expires. **Session** means there is no persistent
expiry. The list omits cookie values and paths. Switch to **Websites** for
removal. A search stays in place when you switch views.

Removal clears cookies, including HttpOnly cookies, caches and local website
storage. Save offline work first. An open page can store data again. Close
its tabs and choose **Refresh** to check. In a private profile, the list
combines the temporary stores of its open tabs. History, bookmarks, saved
passwords, Google links and site permissions stay intact.

### Separate older profiles

If two workspaces use the same storage ID, clearing a site in either affects
both. **Separate Storage…** gives older profiles fresh storage IDs without
clearing their shared data. It appears only for workspaces with legacy IDs.

1. Save work in open forms and private tabs. Disconnect agents and finish
   any `crab credentials` commands.
2. In a regular profile, open **Website Data… → Check Google Links**. This
   checks Keychain for links on the affected regular profiles. If one is
   linked, [unlink it](#link-a-google-account) and check again.
3. Choose **Separate Storage…**. Review the names, including the Agent
   profile if listed. **Cancel** keeps the current IDs. **Separate & Quit**
   saves your windows and closes the browser, including private tabs.
4. Reopen the workspace. Regular tabs, history and bookmarks stay with their
   profiles. Sign in again, review new permission requests, and add any
   saved logins you still need.

The old website data, Keychain entries and permission decisions stay under
their old IDs. Nothing imports or deletes them. Browser lock keeps its
setting. If the workspace is busy or the reviewed profiles have changed,
the browser leaves their IDs alone. Reopen Website Data to try again.
Recovering a pending window save never retries a storage change.

## Link a Google account

1. Select a regular profile. Choose **CrabScape → Account & Security…**.
2. Choose **Check Google Link** to authorize a Keychain lookup. Opening the
   panel alone does not read the saved identity.
3. Choose **Link Google Account…** and complete sign-in in the system
   authentication window. Verify the email shown in CrabScape, then choose
   **Link Account**. Cancel to discard the pending identity.
4. To remove a link, choose **Check Google Link → Unlink… → Unlink Account**.
   This removes the local association and leaves your Google account intact.
   Unlink before deleting a profile or moving its support folder.

Keep **Account & Security** in front until the system sign-in window opens.
If you switch away while CrabScape prepares sign-in, choose **Link Google
Account…** again when ready.

The five-minute limit includes confirmation. Switching profiles, closing the
panel, sleeping or locking cancels an unfinished attempt. Private and Agent
profiles cannot link Google. If Keychain is unavailable, profile deletion
waits until CrabScape can verify that no link exists.

CrabScape requests `openid email`. It stores only the Google subject ID and
verified email in Keychain under `com.crabscape.profile-google.v1`, scoped to
the resolved support path, profile ID and WebKit profile UUID. No Google
access or refresh token is saved. Linking does not enable sync, Gmail access
or Google-based browser unlock.

### Configure a local build

Build on Apple Silicon with macOS 15 or later. Follow [Build and run](README.md#build-and-run).
For Google linking, set up the consent screen and register an
[iOS-type public OAuth client](https://developers.google.com/identity/sign-in/ios/start-integrating)
for bundle ID `com.chesterhillsolutions.crabscape.blood`. Allow your test user
if the OAuth project is in testing. Supply the client ID, never a client secret.

```sh
CRAB_GOOGLE_CLIENT_ID='YOUR_CLIENT_ID.apps.googleusercontent.com' ./crab ui
```

For a local application bundle, run this from the repository root with the
registered client ID in `CRAB_GOOGLE_CLIENT_ID`:

```sh
app=./CrabScape.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
cp blood/ui/Info.plist "$app/Info.plist"
iconutil -c icns output/imagegen/Crab.iconset -o "$app/Resources/crab-navigator.icns"
plutil -insert GIDClientID -string "${CRAB_GOOGLE_CLIENT_ID:?Set the public client ID}" "$app/Info.plist"
blood build crab.app.main -o "$app/MacOS/crab"
```

The bundle launches the UI with no arguments. The standalone `crab` prints
help with no arguments. For a bundle without Google linking, skip the `plutil`
line. An environment override takes precedence over `GIDClientID`, including
an empty or invalid value, which disables new links. You can still check and
remove a previously saved link.

The [Blood sign-in flow](app/signin.blood) uses the [native authorization
code flow](https://developers.google.com/identity/protocols/oauth2/native-app)
with S256 PKCE, single-use state and the reversed client ID as the callback
scheme. For example, `123-example.apps.googleusercontent.com` uses
`com.googleusercontent.apps.123-example:/oauth2redirect`. The system
`ASWebAuthenticationSession` handles the callback. Token exchange and
userinfo requests are limited to their fixed HTTPS endpoints. Redirects,
unexpected responses and unverified email addresses end the attempt.

## Save a login for an agent

Use a dedicated website account. Select the Agent profile explicitly; the
default is the first regular profile. Example for macOS zsh:

```zsh
(
  read -rs 'password?Website password: ' || exit 1
  echo
  printf '%s\n' "$password" | ./crab credentials set https://example.org reader --profile pf_agent --password-stdin
)
./crab credentials list --profile pf_agent
```

`set` accepts one nonempty UTF-8 line up to 65,536 bytes. Use an HTTPS origin
without credentials, path, query or fragment. Local development also permits
HTTP on `localhost`, `127.0.0.1` or `[::1]`. `list` prints origin and username
only. To remove this example, run
`./crab credentials delete https://example.org reader --profile pf_agent`.
For an older entry, use its exact listed origin and username. There is no
command to print the password.

New profiles use Keychain service `com.crabscape.agent-secrets.v2.<storageID>`;
older profiles retain `com.crabscape.agent-secrets.v1.<profileID>`. The account
key is the JSON pair `[origin, username]`. `--user-presence` requires a new
item and a build with [Data Protection Keychain access](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains).
An ordinary local build refuses that flag before storing anything. Existing
entries retain their original protection. There is no plaintext fallback.

`fill_secret` requires `use:secret` and a separate **Allow Once** decision
for every fill. Choose **Agent → Review Request…** and check the agent and
site. The default grant omits `use:secret`. A person-enabled session can
request it, or obtain it through `--person`. A grant alone never approves a fill.

Only a visible, editable password field in the top document of an owned
Agent tab qualifies. Use a fresh element handle and, if multiple entries
match, the exact username. Each approval expires after two minutes. The
browser checks the live field before listing accounts, before reading the
password and at delivery. Pausing agents invalidates an approval even if
you resume them. The result reports delivery and the account name. It omits
the password. The website receives the value and can run its own scripts
when the field changes. Approve only sites you trust.
