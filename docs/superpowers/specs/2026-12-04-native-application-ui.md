# Native browser application UI

Continue the user's complete Arc-style macOS browser goal by connecting the
qualified Chromium startup/primary windows to the application lifecycle. The
user authorized autonomous implementation and opted out of repeated design
approval questions. Public main remains WebKit until native profiles, navigation
protection, services and genuine installed runtime qualify.

## Approach

Use one main-actor NSApplicationDelegate proxy, BrowserApplicationUI, that creates
the existing AppDelegate only after the real browser engine is ready and native
delivery has returned. A ChromiumApplicationUIEvents adapter composes that proxy
with a required engine-services delegate and explicit URL/launch-argument
handlers. Reusing AppDelegate retains menus, native primary registration, saved
metadata, themes/onboarding and private windows. A second full AppDelegate would
duplicate those; activating an empty native public shell would misrepresent
browsing. This is an implementation choice, not a selected user API design.

## Requirements

- macOS14 minimum; actual engine adapter remains under canImport(ArdiaCore).
- Helper role never creates the UI host or mutates app/menu/window state.
- Construct no NSApplication, AppDelegate, BrowserStore or view before engine
  readiness. Schedule creation outside EngineNativeEvents; revalidate lifecycle
  token/readiness before and after a potentially reentrant host factory.
- Initialize the existing host exactly once, including duplicate native launch
  notification. Native startup always presents native primary UI even when only
  saved Quick pages exist. Preserve those records and never mount WK Quick UI.
- Preserve previous app delegate/main menu/windows menu; restore only identities
  owned by this proxy. Never replace an engine-owned NSWindow delegate/content.
- Host quit decisions go through NSApplication, including asynchronous output
  draining, before the engine's before-unload/download checks. Notify the runtime
  when considering quit. Never call engine.quit for ordinary UI termination.
- Engine cancellation clears the host terminating flag, invalidates stale output
  replies/presentations without cancelling accepted IO, and releases confirmed-
  closed leases held during the cancelled quit exactly once. Complete termination
  preserves the original saved-window snapshot before dropping held leases.
- Reopen and URL events leave native delivery and wait for running readiness.
  Preserve URL order and original deferred arguments. Bound pending URLs to64,
  16384UTF8 bytes each and1048576 total; reject an oversized batch visibly.
  Explicit required service callbacks own actual navigation; no raw engine URL
  loads, invented profiles or WK fallback in this component.
- Reserve only this host's actual menu equivalents, without executing actions or
  swallowing page editing shortcuts. Respect shift/control/option/command.
- Startup errors are inspectable and forwarded to the existing runtime failure
  path; partially registered hosts retain ownership until engine shutdown.
- Shutdown invalidates scheduled work immediately, cleans UI outside native
  delivery and is idempotent. Actual run-return must synchronously finish pending
  cleanup when the native run loop has ended, even without a shutdown callback.
- No host GUI/app/engine execution or capture; AppKit behavior runs on disposable
  Macs/TerminalMac, host compile-only. No signing/runtime/sandbox weakening.

## Verification and remaining gates

Meaningful actual AppKit integration covers helper/start deferral and reentrancy,
normal/private/menu/reopen/URL ordering, saved Quick isolation, quit cancellation
with closed windows and accepted output, stale callbacks, identity restoration
and missing-shutdown run return. Initial Quick restoration regressions can use
existing APIs and must fail as behavior before production edits; new controller
API RED must be labeled compile RED. Compile the actual complete Chromium
consumer against authenticated pinned inputs. One fresh whole-change review,
then focused macOS15/26 source/WK/fullscreen/output/Core qualification.

The actual service adapter is required, rather than silent permission/popup
stubs. This component does not qualify profile binding, native page permissions,
downloads, Quick/popups, enforceable all-initiator URL policy, extension marketplace
or original uBlock install/update. It does not claim native rendering, correct
sidebar compositor paint, physical performance, genuine signing or a newDMG.
