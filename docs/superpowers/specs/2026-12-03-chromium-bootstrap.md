# Native Chromium startup and engine lifetime

The full Arc-like browser, visual, customization, animation, extension marketplace
and update goal remains unchanged. Page/profile/window components are qualified
by their recorded checks. This phase adds the actual native run-loop bridge and
engine ownership. Consumer UI mounting and activation remain later gates.

## Source and decision

Use the pinned public ArdiaCoreEngine run API. Chromium must initialize its own
BrowserCrApplication; do not initialize NSApplication.shared or start a second
application loop first. The current WebKit entry remains unchanged until the
native UI/security/features are ready together.

Authenticated source4a1798f6 shows the public run method passes helper processes
directly to ChromeMain, recognizes --type=, retains its browser delegate, and
returns after ChromeMain exits. PostBrowserStart posts engineDidStart;
PostMainMessageLoopRun calls engineWillShutDown. That callback is terminal, not
the start of a cancellable quit. The engine's app keep-alive distinguishes closing
a window from quitting. The engine itself supplies ordinary no-startup-window,
no-first-run and no-default-browser-check behavior.

## Launch contract

A Foundation launch plan validates the local data root and argument strings.
The browser passes only its executable and the owned --user-data-dir argument
to Chromium. Original application arguments remain available to the UI bridge
for routing through the browser's security flow; they are not loaded by startup.
Helpers retain their original arguments exactly and never construct the UI sink
or acquire app profile/window ownership. The C argument buffer is UTF-8, bounded
by argc, null-terminated and retained for the entire blocking native run call.

Prepare the browser's dedicated Chromium directory with private permissions,
current-user ownership and canonical paths. Check macOS extended ACLs too: refuse
access-granting entries, including inherited entries on newly created storage;
restrictive deny-only ACLs remain acceptable. ACL inspection errors fail closed. Do not replace or change permissions
on an existing unsafe directory, follow a data-root symlink, share a WebKit
directory, or prepare browser storage in a helper process. Tests use only owned
temporary directories. No private engine flags, mock Keychain, disabled runtime
protections, signature bypass or host engine execution are permitted.

## Runtime ownership

A production Foundation EngineApplication owns readiness, process role,
registered/suspended storage, the exact profile pool and live window sessions.
Before browser startup it grants no engine authority. Only engineDidStart may
create the profile pool and enter running state. Pool identity/root must match
the application's authority and launch root. Unknown storage stays unavailable;
there is no defaultProfile or last-used-profile fallback.

Quit requested by the app suspends new profile/window operations but keeps the
engine alive for native confirmation. Cancellation restores readiness without
recreating windows, profiles or contexts, and reconciles incomplete private
cleanup. Terminal shutdown first revokes readiness/liveness, then shuts down the
profile pool and invalidates every window without native close calls. Returning
from the native run loop performs the same final cleanup even after early exit.
The runtime cannot restart or revive after terminal shutdown.

Window creation revalidates readiness, pool/lifetime and cancellation after
profile acquisition. A window created during a reentrant quit is retained until
its normal native close completes; one completed after engine exit is invalidated
without calling the dead engine. Session observation for coordinator cleanup is
independent of the UI's existing onChange callback. Closed windows leave the
coordinator's ownership map promptly.

## Actual delegate bridge

The Browser-layer runtime calls the real blocking API, binds ArdiaCoreEngine.shared,
uses the actual profile provider/window surface, and forwards the complete public
engine delegate interface to a required UI sink. No optional empty UI adapter
stands in for permissions, extension prompts/popups/shortcuts, devices or casting.
Every callback enters EngineNativeEvents so UI-triggered native commands respect
the engine-wide notification scope. Foreign engine instances and late callbacks
cannot regain authority.

The UI-sink factory is browser-only and must construct a deferred UI bridge
without touching NSApplication before ChromeMain. A guard detects premature
application initialization. The sink receives the real start/shutdown/cancel
events and preserves early browser callbacks. The future native app delegate
must mount the existing interface, initialize UI once on engine start, route
launch targets only after security readiness, and use normal termination.

## Qualification

Meaningful checks cover launch roles/arguments, UTF-8/pointer lifetime, private
directory ownership/modes, readiness and storage changes, once-only start,
pool mismatch/failure, cancelled quit, terminal/early exit, window acquisition
races, private cleanup order and independent lifecycle observation. Existing
profile/window checks must continue to pass. Actual native compilation/linkage
must include the complete delegate and run method against the pinned header/image.

These checks do not execute the custom host or qualify a downloadable Chromium
consumer. Legitimate matching-Team signing, UI mounting, URL/security, media,
permissions/download/extension UI migration, visual and broader release gates
remain required. The public download remains WebKit.
