# Open the existing Web client

The first screen accepts a bare host (HTTPS is implied) or an HTTPS root
address. Check the site and port shown on **Open**. A setup link such as
`codexmobile://connect?origin=https%3A%2F%2Fexample.org` only suggests a
destination. It cannot sign in, authorize a device, submit a message, or
switch the host without a tap. Never put an enrollment token in this link.
An address with a query, password, fragment, or application subpath is
rejected.

After confirmation the app opens the remote site itself in WKWebView,
without copying a build of the Web frontend or modifying its styles and
scripts. Its own login, device approval, history, workspace and model
settings apply. No Bridge, model API key, token import or Safari cookie
transfer is required by the shell. Like another browser, an unpaired app
may need one Web login and device approval. Existing Safari/native
sessions do not imply this authorization. The app opens the confirmed
origin directly on subsequent launches; whether login is still valid is
decided by the site. For the same installation, keep the signing identity
and bundle identifier stable across updates.

Touch and hold with **two fingers**, or use the **Website Options**
accessibility action, to reload, edit the site, forget its local browser
data or switch to native mode. The native mode has a **Back to Web** action.
Changing sites on iOS 17+ keeps independent persistent WebKit profiles.
On iOS 16 the old site's records in the app's default store are cleared
before switching, after confirmation. Explicitly forgetting a site clears
local browser data including drafts and sign-in, not the host's authorization
record; revoke the device separately on the host when necessary. The app's
offline HTML/diagram previews use a separate, nonpersistent store.

The shell does not add a JS bridge, credentials, scripts, TLS exceptions or
permission grants. Same-origin links (including GET popups) stay in the
current view. A tapped external HTTPS link opens outside the app after confirmation. Automatic
cross-origin navigation is blocked; use the final Web URL rather than a
redirector. Login flows requiring another origin are not supported by this
shell. File inputs, keyboard and Web media use normal WebKit support and
system permission prompts. Native dictation and native attachment controls
remain separate features of native mode.

## Focused checks

- `swift test --package-path ios --filter WebLaunchTests` checks origin,
  setup-link, external route and legacy website-record bounds.
- With the existing loopback UI fixture running, run
  `OnboardingTests/testWebLaunchAndPairedRelaunch` on a fresh simulator.
  The fixture uses isolated keys in the regular app defaults, the exact localhost
  port and explicit Debug simulator switches. Production builds and
  external links cannot select HTTP. Verify that a cold start asks for the
  address, an authorized browser retains the HttpOnly cookie and localStorage
  through relaunch, an authenticated Socket.IO model catalog is returned,
  an editable draft survives rotation, and the same-origin
  popup opens. The long page also allows checking scroll, file/photo input
  and the two-finger site menu without a live account.

The loopback Web test serves the initial page publicly. Like the hosted
client, the page checks the Strict HttpOnly session on a same-origin
`GET /health`, not on an initial navigation that might omit a Strict cookie.
Only a manual tap can enroll the fixture device. Neither a credential
refresh nor a second pairing is allowed to satisfy the restart test.
The cold WebKit navigation gets its own request deadline; readiness of
the same-origin script, health check, and authorized model catalog are
separate assertions. The hosted fixture records timestamped counts for
those stages. An XCTest failure includes a WEB_STAGE summary in the log
and a text attachment in the result bundle. These fields use only fixed
phase names and flags, not credentials, URL values or drafts.
