# Native primary-window integration

Implementation `b7aabdbac47091e68a87ed03f0e14004a3861921` is pushed to
`feature/chromium-primary-windows`; its exact remote SHA was verified.
The public entry remains
WebKit. This component connects the existing AppDelegate's normal, private and
restored primary-window orchestration to an injected native-window provider.
The actual Chromium provider creates the already qualified profile-free startup
window and mounts Alcove's native UI without replacing the engine's NSWindow
delegate, content or physical close implementation.

Registration precedes UI mount. A registered failure retains its writer and
physical close handling; an unregistered failure releases its unpresented lease.
Physical ownership and usable presentation are separate, so reopen can create UI
after a failed mount. Native notifications leave event delivery before host
model cleanup, and validate the exact window/store/owner/lease. Unbound CmdW
closes the physical window. The application survives its last window.

A confirmed-closed placeholder can still hold its lease while cleanup is queued.
Reopen or metadata restoration now holds a temporary writer lease while retiring
that old registration, then restores the saved windows. Store-scoped cleanup
checks its physical primary registration so a replacement's source and extension
window reference survive stale callbacks.

## Reproductions and current verification

The initial production close handler was reproduced clearing engine-owned content
and leaving a source attached while a second writer lease survived: 128 passes,
two failures. Its minimal correction passed all 130 source checks in
[CI 47354974520](https://github.com/SinfulSoul007/alcove/actions/runs/47354974520).
The archive digest and all 647 worker source files matched Git before/after.

One fresh read-only whole-change review found three Important lifecycle races.
[Review RED 47359826112](https://github.com/SinfulSoul007/alcove/actions/runs/47359826112),
source `26e966ecceed1eb997826eb074b4252460250f7d`, reproduced them as eight
failed assertions among 163 checks. Those cover replacement registration/source,
saved window count/identity/frames/focus, and reopening after a failed mount.
All649 worker inputs matched before/after; artifact 15855610840 SHA256
`b0b46e4c97734f06689620daa6397c4361062782b998ae776469a5143c4c5ee9`.
The preceding expanded test attempt stopped at focusTimeout because its async
main never drove AppKit's event loop. The corrected harness runs its unchanged
baseline assertions on NSApp.run and records unbuffered output.

All three findings received one fix pass. The corrected complete source checks
compile locally. The actual pinned Chromium consumer also compiles and links in
all three stages, with 167 browser sources and 220 unchanged inputs. The new
provider symbol is present. No browser or engine was executed on the host; no
signing or runtime protection changed.

[Reviewed CI 47360807943](https://github.com/SinfulSoul007/alcove/actions/runs/47360807943),
source `6922511116f66f4978c938fb5b675f02a12a7281`, completed. Its two Core
jobs passed 325 assertions each; the actual native compiler job passed. Those
three archives and all 649 worker files were authenticated against Git before
and after execution. The overall run failed because each source job passed 162
of 163 assertions: the new frame fixture put saved coordinates under the Dock,
where the existing restore code intentionally constrains them onscreen. The VM
independently showed the same single failure; the other review regressions pass.

Corrected fixture `e3e9826dc4ec1ef32858af051d8f1b5491c63f45` uses distinct
saved frames entirely inside the actual visible screen, preserving all 163
assertions and deadlines. Its production Sources/Resources/Info.plist exactly
match `6922511`. The unaffected Core and native compiler checks are retained.
[Final source CI 47361732349](https://github.com/SinfulSoul007/alcove/actions/runs/47361732349)
finished successfully on both operating systems. Its two archives and all 649
worker files matched Git before/after. The final qualified component checks are:

| Check | macOS 15 | macOS 26 |
| --- | ---: | ---: |
| Core ownership and lifecycle | 325 passed | 325 passed |
| BrowserStore, root, primary window and menu integration | 163 passed | 163 passed |
| Actual WebKit routing | 15 passed | 15 passed |
| Actual native fullscreen and toolbar remounts | 15 passed | 15 passed |

The final source archives are artifact `15854847224`, SHA256
`41c3f8d1f21752fef9f7cb2dd539709aef588a112234220d3d8dfe4c5e194ea2`
on macOS 15, and artifact `15855836730`, SHA256
`fab38b815a6a054af0b40231144f17d0c07f11633a837a592a57c0c3538bf9a6`
on macOS 26. The actual native compiler archive from the unchanged production
source is `15855447710`, SHA256
`0277f6f3faa9882f3cf8c2c7d758f234005caeda479f318dad92e3eee68df1b4`.

TerminalMac independently passed all 163 source assertions from the final
fixture in `/Users/virtualmac/Programming/browser-native`. Its completed job
4573 and exact zero-failure summary were observed through guest screenshots;
temporary test windows closed. This is AppKit integration evidence using a test
provider, not actual Chromium runtime execution. All three material review
findings are addressed in one fix pass; no second review was dispatched.

## Remaining gates and review decisions

- Actual Chromium callback ordering, physical close behavior and UI appearance
  require genuine runtime evidence; an engine-only defect may remain despite
  these fixture and compiler checks. Keep the public entry WebKit.
- Profile binding, native application activation/quit cancellation, protected
  navigation, permissions, downloads, popups/Quick services, extension marketplace
  and original uBlock installation/update flows remain subsequent components.
  This delays public Chromium/uBlock availability.
- The diagnostic workflow is a disposable exact-source check driver; it does not
  activate or package native browsing. An input-identity mismatch would invalidate
  its qualification evidence.
- Running the source harness on AppKit's event loop changes test interleaving;
  retain all previous assertions while adding actual key-window/menu behavior.
- Use valid onscreen frames for exact-restoration assertions. This focused case
  does not test offscreen clamping; existing frame/Core checks retain that
  recovery contract.

No Minor review findings were deferred. Separate sidebar compositor-motion and
hosted child-document release gates remain unresolved. The older lifecycle run's
complete regression success does not qualify this newer implementation. Genuine
runtime signing, site compatibility, accessibility, performance, installed
package qualification and a new DMG remain release work. This document makes no
complete-browser or native runtime qualification claim.
