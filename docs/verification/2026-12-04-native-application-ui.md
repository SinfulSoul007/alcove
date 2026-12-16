# Native application UI verification

This development component connects the engine-owned application lifecycle to
Alcove’s existing window host. Public `main` remains WebKit. This is neither a
Chromium release nor a claim that the complete browser goal is finished.

## Behavior

`BrowserApplicationUI` waits for browser-engine readiness and leaves native event
delivery before creating stores, menus and primary UI. Helpers remain inert.
Launch is idempotent; deferred links, original launch arguments and reopen requests
wait for readiness. Links have bounded queues and require explicit navigation
services. Menu reservation classifies owned shortcuts without executing them or
claiming page-editing keys.

Quit requests continue through NSApplication’s host/output decisions and then the
engine’s own checks. Engine cancellation revokes late output replies, preserves
accepted IO and retires held, confirmed-closed window leases. Final termination
flushes the original window snapshot before dropping those leases. Run-loop return
also cleans the host when a native shutdown notification is missing. Cleanup
restores only the delegate and menu identities still owned by this component.
Saved Quick Browse records remain metadata in Chromium mode, with native primary
UI and no WebKit Quick fallback. Native Quick Browse remains unavailable pending
its proper service.

`ChromiumApplicationUIEvents` composes these actions with a required real service
delegate; it supplies no silent permission, extension or popup stubs. Runtime
run-return notification follows engine authority revocation. UI startup failures
use the existing fatal-startup path; ordinary UI quit never calls engine.quit.

## Observed checks

- Initial startup regression, unchanged production: source
  `201bbad2760686023518918feb12d9df1de5525f`,
  [CI47373896213](https://github.com/SinfulSoul007/alcove/actions/runs/47373896213).
  167 checks:165 passed,2 failed as expected (Quick-only native startup selected
  the wrong UI). All653 worker tracked inputs matched Git before/after checks.
- First application proxy run, source
  `933921dcfdc7d05444d3303653483d2c406b28e0`,
  [CI47376151312](https://github.com/SinfulSoul007/alcove/actions/runs/47376151312).
  Both macOS 15/26:194 checks,193 passed,1 failed. The original Quick regressions
  and other lifecycle cases passed. All654 inputs per worker authenticated.
- Menu trace, source `fe80305866c3cfacb010f13df1396d7e61619c58`,
  [CI47377647069](https://github.com/SinfulSoul007/alcove/actions/runs/47377647069):
  before and after cleanup, foreign delegate/main matched but windows-menu did
  not. The empty foreign main-menu fixture never installed its expected windows
  menu. The corrected fixture attaches app/Window submenus and asserts all three
  identities before retaining the original after-cleanup assertion. No production
  cleanup adjustment or weakened assertion was made for that invalid fixture.
- Source `6f22ea3ed75f51f56667d4fcd3748eb578420bf0`,
  [CI47376843572](https://github.com/SinfulSoul007/alcove/actions/runs/47376843572):
  both systems passed325 Core engine ownership,50 output lifetime and58 output
  checks. Actual pinned Chromium adapter/complete-consumer compilation passed all
  three stages,169 Browser sources and222 input hashes, including UI composition.
  All655 tracked worker files matched Git before/after. Overall CI remains failed
  because its source fixture was still invalid (196/197); WK/fullscreen steps were
  skipped, not counted as passed.
- Final candidate source `a38390e82f6e1c45b6789e69e23238217d831717`,
  [CI47378535104](https://github.com/SinfulSoul007/alcove/actions/runs/47378535104):
  both systems passed198 source,15 WK and15 fullscreen checks; actual compiler
  passed all3 stages,169 sources222 input hashes. All655 tracked worker files
  per job authenticated before/after. The VM independently passed198/198.

The only production difference between6f22 and a383 is the human-readable native
Quick availability message. Core and output checks are not repeated on unchanged
components. Host checks were compile-only; actual AppKit behavior ran on
disposable CI Macs or the dedicated TerminalMac VM. No Chromium engine executed,
signature changed or runtime protection weakened.

## Whole-change review and fix pass

One fresh read-only review identified7 Important issues and2 Minor issues after
initial qualification. The seven accepted findings concern actual delegate
ingress, a launch-time quit and reentrant ownership query, cancellation of the
next quit, aged Quick data loss, a reachable WK extension manager, foreign menus
installed during launch, and missing link rejection feedback after closing the
last normal window.

Source `e7740699d377379f6ea54da0de3060f9218c7add`,
[CI47381508208](https://github.com/SinfulSoul007/alcove/actions/runs/47381508208),
retains exactly a383 production and reproduces all seven with213 checks,
200 passes and13 failures. All656 tracked worker files authenticated before/after.
The earlier de094 harness compile warning is retained as setup failure, not a
behavioral regression result.

The single fix pass binds the inert proxy using AppKit’s public launch
notification, while stores and UI still wait for engine readiness. Apple documents
[the launch notification and early event order](https://developer.apple.com/documentation/appkit/nsapplication/finishlaunching()).
Initialized startup waits through a cancellable quit and rechecks its generation
after ownership queries. Cancellation immediately detaches its own reply,
presenter and held-close snapshot; deferred cleanup finishes only that identity.
The host supplies the exact menus it built, so foreign replacements during launch
are preserved. A rejected link batch keeps its feedback until there is a visible
normal presenter. Native mode preserves aged Quick metadata and gates the WK
extension manager at its common settings/sidebar entry and eligibility check.

Reviewed-fix source `b6bd3eb5bc95b29cab3ccffd2c23559be95e8d86`,
[CI47383276340](https://github.com/SinfulSoul007/alcove/actions/runs/47383276340):
terminal SUCCESS for all seven jobs. Each macOS 15/26 worker group passed 213 source,
15 actual WK navigation, 15 native fullscreen, 50 output lifetime, 58 output,
30 Quick Store and 58 WK extension UI checks: 439 focused assertions per OS.
The actual pinned-engine compiler passed all three stages, 169 Browser sources and 222
unchanged input hashes. All seven archives and each job’s 656 tracked source files
matched Git before/after; regression exit files are 0. The 213 source checks exercise AppKit through fixture windows. The VM
independently passed 213/213 on b6bd3eb, including all 13 formerly failing assertions. Temporary test
windows closed. There is no second review seat: the material findings are
verified by their observed RED→GREEN tests and regression suite.

| Artifact | ID | SHA256 |
| --- | --- | --- |
| quick-extensions-macos-26 | 15867205871 | `511838d776244d7b27744a71e567fd4bd8ec8ba1f459bd5e53b96cbb8fda1d71` |
| quick-extensions-macos-15 | 15867100612 | `773e280917c1b6e468863c2be103a81dc2ad5f279043da2847a72f079cc076b4` |
| compiler | 15866455282 | `b9d0dda9b1529b1a34bfdf0b362601a155ec36e88447b8e04f87219cbfe80ed7` |
| application-macos-15 | 15866440381 | `7dc32d237edbfdf19a0c360a63ec2fee1e406cf1eb38fc14c62b622fb8002ca1` |
| output-macos-26 | 15866366081 | `3a5226a0af3de3ad09f0b5f6d0248bf3eff78ef01b2a4a4d4ef485c0c5a64930` |
| application-macos-26 | 15865194066 | `5c3ba132955e344b6b757a000049b94da70743bb283f3f9cb8b3c43983ab75b1` |
| output-macos-15 | 15864969416 | `125fb5701700f845f9b646fb426daf77c9d6023ddf9f2836ff4d89e80f1b2f53` |

Deferred minors: reservation includes unavailable native Quick and marked-text
Close Peek shortcuts; oversized batches are measured before the 64-item count
check. These remain follow-up work, not completed features.

Review rulings: the reply helper retains the old output-only API while revoking
stale host replies; native Quick remains visibly unavailable until its service
qualifies; an invalid empty-menu fixture is corrected with a setup assertion,
without weakening its original cleanup assertion. If wrong, users could lose a
later quit, create hidden Quick records or have a foreign menu replaced; the
accepted-IO, saved-Quick and exact-menu tests cover those effects. Existing
partial-window provider recovery retains its qualified regressions; native
services/runtime/signing/Intel/package/paint/performance keep
their separate activation gates; diagnostic workflows never enter the production
checkpoint. The bootstrap registration uses a public notification rather than a
private hook or another NSApplication. Attempt-specific cleanup changes only
cached state inside native delivery. If either lifecycle ruling is wrong, launch
events or a later quit may be lost; the new ingress, two-quit and reentrancy tests
must pass. Separate runtime and release gates below still apply.

## Remaining browser gates

Real profile binding and erasure, enforceable navigation protection for every
initiator, permissions/downloads/popups/Quick services, extension-marketplace and
original-uBlock installation/update, a genuine signed installed engine runtime,
Intel support and release packaging remain separate work. The sidebar compositor
paint gate is still failing; this application lifecycle component does not fix or
requalify it. No new DMG is produced by these checks.

The development checkpoint retains the repository’s production CI workflow.
Sources, Resources, Info.plist and scripts match qualified b6bd3eb exactly;
only plan/spec and this verification record add documentation after qualification.
