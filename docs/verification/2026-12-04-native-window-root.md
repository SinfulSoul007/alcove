# Native window root qualification — 2026-12-04

Implementation: `d53077e9402f9198e7eacaf5ff9c652e278d8624`.
Diagnostic: `f8dca4750c3aea14a59786308f0166065f193271`.
Run: [47307963288](https://github.com/SinfulSoul007/alcove/actions/runs/47307963288).

## Scope

BrowserStore selects its immutable engine before private storage and services.
Native stores reject WebKit services, profile erasure and extension edits before
side effects; grouped stores inherit the same engine. The complete BrowserUI can
mount inside the native window's actual host while retaining the engine's window
and delegate. This is component qualification; the native application entry is
still disabled and the public preview still uses WebKit.

Root ownership covers startup before metadata, exact source owner, resizing,
confirmed close, shutdown, stale teardown and reparented owned views. Explicit
window-chrome lifetime and shared toolbar leases preserve remounts and foreign
window controls. Shutdown refuses new attachments before cleanup callbacks.

## Verification

All five focused jobs completed successfully on the exact diagnostic revision.

| Check | macOS 15 | macOS 26 |
| --- | --- | --- |
| Foundation engine models | 267 passed | 267 passed |
| Actual BrowserStore, page host and full UI root | 101 passed | 101 passed |
| Actual WebKit routing/regressions | 15 passed | 15 passed |
| Real native fullscreen and toolbar remounts | 15 passed | 15 passed |

The native compiler job passed all three compiler/linker stages, including all
164 complete-consumer source files against the pinned real engine module. All
216 compiler inputs matched; the original framework bytes were unchanged.
The diagnostic differs from the functional commit only in the CI workflow used
to run these focused jobs. All 629 tracked worker files matched the tested Git
source before and after each job. The full browser suite was not rerun here.

Authenticated artifacts (SHA-256 of the downloaded ZIP):

| Artifact ID | Scope | SHA-256 |
| --- | --- | --- |
| 15828521533 | Native compiler | `369c312d3e1c29a0b571e17dbb8484f7cacfdbb4e528064a0e3c2debb9a0b266` |
| 15828220818 | Engine models / macOS 15 | `c07eab9e4daf70b6e82ad0a9f0c4e1540c8796c88c2eec3b300d2d6dd7463dab` |
| 15828136161 | Engine models / macOS 26 | `5c53ae2d0179c095e3e04f5794f0095e9368e711027dad7092727adf560c41e8` |
| 15827882181 | Source, WebKit and fullscreen / macOS 15 | `2390da5e6da430c2c5c17499d2590580282299b3d4b1b53168852522b85fa1e8` |
| 15827741464 | Source, WebKit and fullscreen / macOS 26 | `e075ca598a2646775281f216afc31a2a377e09bf14e3db7ac629f9642b033196` |


Local checks: 281 Foundation assertions, source compile-only, standalone
fullscreen compile-only and three actual engine compiler/linker stages passed.
Shell/Python syntax and whitespace checks passed. No host GUI or engine executed.

Regression evidence: initial source CI found two private-service boundary errors;
the review reproduction contained ten failures across 101 assertions, including
source reentry, shutdown, foreign service/token side effects, reparented root
cleanup and toolbar ownership. The final run tests those paths after the fixes.
A separate compile reproduction caught the missing toolbar-lease dependency in
both standalone fullscreen build recipes; both now include that production file.

## Remaining release gates

No native browser runtime or downloadable Chromium build is qualified by these
checks. Native startup/UI ownership, restored tab creation and retirement,
selection/focus/splits/close/archive/reopen, navigation protection, downloads,
permissions, extension marketplace/popups/options/update and unchanged uBlock
Origin must work in Alcove's actual runtime. Genuine signing/service identity,
site compatibility, visual correctness, accessibility, performance and release
update qualification remain required. Earlier full-suite results apply to their
original source; this focused run does not transfer them to new code.
