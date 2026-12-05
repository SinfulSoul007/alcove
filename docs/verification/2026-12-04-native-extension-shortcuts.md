# Native extension keyboard actions

Alcove’s Chromium development branch routes registered extension action shortcuts through its original-window action and popup controller. The engine continues to own shortcut matching, repeat suppression, named commands and browser-reserved keys. The public app still uses WebKit.

Each callback captures its original page, profile, window, selection and physical mount generation before deferred delivery. Unmounting, changing the view owner, hiding the view, or moving it away and back revokes the request. A pending shortcut also retires when its window or app loses foreground. An action’s own popup keeps its independent lifetime when it takes focus. Programmatic `openPopup` requests execute no action and retain their separate pending-promise identity.

The native root owns a transparent, noninteractive, accessibility-excluded 1×1 popup anchor, inset 24 points from its top/right edges. It survives sidebar collapse, follows resizing and cancels its exact hosted requests at root teardown. Eligibility uses an eight-second deadline sampled after cached source capture; that sampling detail remains a minor below.

## Verification

The tested source is `16c0d90cdc4d3f8823e139fcc1eab040abcc57fa`. All nine VM modes passed **614 assertions**, with zero failures and every individual exit code 0:

| Mode | Assertions |
| --- | ---: |
| Shortcut and physical mount ownership | 64 |
| Original popup requests | 20 |
| Browser source and application lifecycle | 361 |
| Popup presenter | 22 |
| Native control routing | 18 |
| Native menu | 11 |
| Action, deadline and resource lifetime | 73 |
| Catalog invocation authority | 5 |
| Original WebKit extension actions | 40 |

The real window-switch probe observed a departure and zero delayed actions. The harness runs AppKit’s application loop, activates its owned windows, and waits for the original key window, an actual departure and the returned key window. An earlier hosted candidate reported 3,139 passes and two failed focus prerequisites. Those failures were preserved; the corrected full qualification was run again without skipping or relaxing the departure assertion.

[Final qualification run 47496278833](https://github.com/SinfulSoul007/alcove/actions/runs/47496278833) passed **all 11 workers and 3,141 assertions** across macOS 15 and 26. All 11 original artifact ZIP digests match GitHub metadata. Each worker’s 746 tracked inputs matched the exact Git source before and after execution, and every individual regression exit was 0. The normal workflow was restored byte-for-byte after dispatch.

The actual pinned SDK (`4a1798f6c0b6fed46834c88ca51e9c8c278074c2`) passed all three compile/link stages: 183 browser sources, 253 unchanged compiler inputs, and verified shortcut/mount-snapshot symbols. This check executed no vendor engine or browser. The original 20- and 361-assertion bodies and the extracted shared source fixture remain byte-identical to the previous checkpoint.

One independent whole-branch review found two Important issues. Both reproduced before their fixes: foreground history went from 55 checks/six failures to 55/0; physical mount receipt went from 64/seven failures to 64/0. The final VM suite is 614/0 and the final hosted suite is 3,141/0. There was one material fix pass and no second review.

The permanent native-extension workflow includes the shortcut mode on macOS 15 and 26. This component’s host, fixture and compiler evidence does not qualify genuine installed Chromium/uBlock behavior. That still needs a real matching signing identity and installed-engine testing. Marketplace management, side panels, shortcut configuration/global commands, remaining browser services and URL policy, Arc-style UI/performance, Intel support and release qualification remain part of the active full-browser goal. Public downloads remain the unsigned WebKit preview.

## Rulings I made

1. Reuse the production request controller with a distinct shortcut case and the engine’s existing matcher. A duplicate matcher could dispatch twice; aliasing programmatic popups would omit the user action.
2. Use the existing eight-second eligibility period and an injectable clock, keeping the global programmatic promise separate. An incorrect boundary could execute expired work or cancel another window’s request.
3. Give callbacks an original window anchor independent of the sidebar, while menu clicks retain their toolbar anchor. A wrong binding could disable hidden-sidebar actions or present them in another window.
4. Test the real window host and request controller together in the focused anchor checks. An isolated fixture could miss the actual producer; the unchanged browser-source suite also runs.
5. Temporarily replace only this branch’s CI workflow with the affected-lifecycle qualifier, then restore it exactly. This avoids duplicated unrelated jobs; missing broader coverage remains a whole-browser gate.
6. Start the single whole-branch review after implementation and VM/SDK checks while broader qualification continues. Changed product bytes require fresh final evidence; otherwise environment-specific defects could be missed.
7. Keep genuine installed dispatch, full uBlock and interoperability behind the matching-Team runtime gate. Fixture or compiler success alone could overstate native readiness.
8. Keep public activation, DMG distribution, signing, Intel support and release readiness separate. Shipping from this component’s evidence would release an unqualified native browser.
9. Leave marketplace installation, updates, pins, icons and incognito management to their native registry and UX integration. Otherwise the app would advertise incomplete extension support.
10. Preserve explicit feedback for the currently unavailable native side panel. Treating it as a working popup would hide a missing action outcome.
11. Keep shortcut settings, rebinding and OS-wide registration with their engine contracts. This change routes local action callbacks; claiming more would imply nonexistent configuration or global behavior.
12. Retain the documented profile-wide consent contract for the named exact normal profile. Other services and all-initiator URL policy remain integration gates; changing them here could weaken authorization or hide missing services.
13. Preserve the previously deferred URL dot-path canonicalization and post-menu observer lifetime minors. They have no new material effect here; unrelated fixes would broaden the change without their own verification.
14. Keep onboarding, sidebar painting, themes and performance in the active full-browser goal. The rejected display-clock width candidates remain rejected; popup tests cannot establish visual perfection.
15. Exercise the actual cached mount-token API inside engine delivery with a real host and request queue, then compile the real native producer against it. A copied state machine or fake SDK would miss integration effects; genuine installed testing remains required.
16. Gate the remaining nine qualification workers behind the two affected popup workers on the same immutable source. Every worker, input hash, assertion and exit remains required; the VM batch also covers the modes independently.
17. Revalidate authenticated hosted/VM results, exact product bytes, original assertions and restored CI at task completion instead of executing AppKit/vendor code on the host. Platform-specific behavior still requires both macOS versions, the VM and the genuine-engine gate.
18. Preserve and push the verified isolated development branch under the standing autonomous/skip-menu authorization. The full browser remains in progress; keeping work on the branch delays public availability but avoids treating fixture proof as release approval.

## Deferred minors

- The clock starts after synchronous cached source capture. A suspension during capture can extend eligibility beyond eight seconds from callback entry.
- The SDK verifier lacks an explicit `receiveShortcut` named-symbol assertion. Its concrete facade compile probe already requires that method, so the current composition is covered.
- Direct shortcut-to-new-callback reentrancy cases during execution/create are not separate regressions yet. Entry identity, orphan cleanup, existing popup reentry and stop checks cover the underlying paths.
