# Native startup-window development checkpoint

The engine can now create and retain an empty native window before saved profile
metadata is known. It creates no profile or page. Later exact bindings preserve
that window and its owner UUID. Privacy, close cancellation, quit cancellation,
last-window behavior and terminal shutdown use the existing ownership machinery.

This adds a prerequisite for the native application bridge. Public `main.swift`
still enters WebKit; it does not select the unfinished Chromium browser.

## Local verification

Foundation checks on the development Mac, with no host GUI or engine execution:

| Group | Passed assertions |
| --- | ---: |
| Application/startup | 87 |
| Window ownership | 43 |
| Profile ownership | 44 |
| Presentation | 41 |
| Stored pages | 39 |
| Native window requests | 48 |
| Page retirement | 23 |
| Total | 325 |

All seven modes exited zero with no failures. The new-factory tests initially
failed compilation against the old source because that factory did not exist.
This is a compilation RED, not a claimed runtime reproduction.

A fresh read-only review found two Important issues. Added behavior checks
reproduced three failed assertions out of 87: metadata registration during
construction invalidated a healthy empty window, and an unavailable nonclosed
surface lost its owner and admitted no confirmed-close lifecycle. The first fix
left two failures; the final source passed all 87. Construction now checks the
same live pool/readiness without coupling an empty window to storage-registration
revisions. Failed unavailable surfaces retain a closing session and native handler
until confirmed close or actual engine shutdown, rejecting late metadata binding.
Both findings were addressed in one executor fix pass; no second review is claimed.

The default consumer/source checks compiled with warnings as errors using
`stored-page-source-test --compile-only`. The actual pinned ArdiaCore adapter and
complete native consumer also compiled and linked: three compiler stages exited
zero, all 218 compiler inputs and 165 consumer Swift sources stayed unchanged,
and the new startup-window method appears in the linked adapter's symbols.
The compiler used the authenticated public header and framework at engine source
`4a1798f6c0b6fed46834c88ca51e9c8c278074c2`.

The dedicated TerminalMac checkout was updated to the functional checkpoint. Its
independent `engine-application-test` job completed with 87 checks and zero
failures. This was a Foundation lifecycle run; it opened no browser windows and
did not execute the Chromium engine.

## Cross-OS component verification

Functional checkpoint `5d048540392b50bab209a125c2ce050866b44f13` is pushed on
`feature/chromium-startup-window`. Its exact-source diagnostic
`491ea0991b71646c56df2f826cfeaf20c4ee69e3` changes only the workflow.
[Focused macOS 15/26 CI 47341323967](https://github.com/SinfulSoul007/alcove/actions/runs/47341323967)
completed successfully. All five focused jobs passed; the full suite was
deliberately not requested in this run because its existing run is still active.
Each OS passed 325 Core assertions, 127 actual browser-source checks, 15 real
WebKit checks and 15 actual native fullscreen checks. All five archive digests
and all 643 tracked worker files per job were verified against exact Git content
before and after execution. The native provider compiled all 165 consumer Swift
sources against the authenticated framework, matching all 218 compiler inputs.

| Evidence | Artifact | SHA256 |
| --- | ---: | --- |
| Core, macOS 15 | 15847515256 | `7b8a0b9b910e89911cffa747444d428389de3edbcb28ddd97bc55b31c7521fc3` |
| Core, macOS 26 | 15845312047 | `4e8749fc6a02343571de482c8679ec709a0bd9a5f1edda04df0078c71defe57d` |
| Browser source, macOS 15 | 15846361516 | `95eee7b3bb204d3f5fd09c5c4868d50524678e47a22e7d4e76136d3e92303d9c` |
| Browser source, macOS 26 | 15845336382 | `fbf211c71df233d0fe148a1ca4234b7ebbf4298af10fa6d2a401496cf3cce6c0` |
| Actual native provider | 15846766279 | `5976c5a115579d77914fa70d616f618f7e44fa2abe83a86eeb41638f1ab5ce40` |

## Remaining gates

Actual native constructor,
visible UI, close/download decisions and runtime behavior have not been qualified
by these model/compile results. A factory that allocates then throws retains
responsibility for that allocation; the current native factory throws before
allocation. The application/menu bridge, protected navigation, native services,
extension marketplace/uBlock, genuine runtime signing and installed/release checks
remain separate work.

Existing motion failures are retained: automatic branch CI
[47329306940](https://github.com/SinfulSoul007/alcove/actions/runs/47329306940)
completed with five page-edge/content alignment failures on each OS, and packaging
was skipped. The independent full tab-lifecycle run
[47324115804](https://github.com/SinfulSoul007/alcove/actions/runs/47324115804)
remains pending for its own source. No new Chromium DMG, native runtime, complete
browser or release qualification is claimed.

The later ordinary sidebar branch CI
[47334906365](https://github.com/SinfulSoul007/alcove/actions/runs/47334906365)
also completed with release blockers: motion passed 36 of 40 checks on each OS,
and the live shared-preview group timed out preparing its next actual child
documents in the fullscreen lifecycle fixture. Its preceding private pinned
survivor case passed nine assertions. This setup timeout does not establish a
cause in the folder change; it needs investigation. Packaging was skipped.
