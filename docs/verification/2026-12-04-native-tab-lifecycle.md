# Native tab lifecycle verification

Implementation: `dec706b0047f144d0c45f987675d6dcc95bf29f7`, pushed to
`feature/chromium-tab-lifecycle` on 2026-12-04.

BrowserStore now prepares and selects native pages through its attached source.
Closing a page retains its tab, pin and favorite metadata until the source
confirms physical removal. Cancellation preserves that metadata, including
Remove from Sidebar and favorites not currently assigned to a Space.

The actual adapter asks the engine whether it may leave the current document,
revalidates ownership and then requests close. The engine's early `closed`
property alone cannot prove removal: the adapter also checks actual native
window membership. Source replacement, a changed document and engine shutdown
invalidate pending work. Consent, close and completion stay outside native event
delivery stacks, including synchronous replies and reentrant invalidation.

## Verified scope

[CI run 47324115804](https://github.com/SinfulSoul007/alcove/actions/runs/47324115804)
tests diagnostic source `025bfe3d274ef8bb331d00ab9d889cd68ecb02b1`.
Its tracked tree differs from the implementation checkpoint only in the
diagnostic CI workflow. All seven jobs finished successfully. Their
artifact archive digests and all 636 worker source files were verified against
Git before and after the jobs.

| Check | macOS 15 | macOS 26 |
| --- | ---: | ---: |
| Foundation engine models, including retirement | 290 passed | 290 passed |
| Real BrowserStore, root and source boundary | 127 passed | 127 passed |
| Actual WebKit page routing | 15 passed | 15 passed |
| Actual native window fullscreen lifecycle | 15 passed | 15 passed |
| Existing complete browser regression suite | 4,854 passed | 4,851 passed |

The actual pinned Chromium framework also compiled and linked with all 165
browser consumer source files. All three compiler/link stages exited zero and
all 218 compiler inputs remained unchanged. This job did not execute the engine
or change signatures, hardened runtime, library validation or sandbox settings.

Local Foundation checks passed 304 assertions. The dedicated TerminalMac VM
independently ran the 23 retirement checks with zero failures and built the
current WebKit preview. Live GUI checks exercised onboarding, selecting a theme,
closing an empty window with Command-W while retaining the app, reopening with
Command-N, real page loading, pinning, a separate favorite shelf, folder creation
and drag/drop, folder collapse, sidebar resizing, hover reveal and window resize.
These manual observations do not establish frame-by-frame animation quality.

Reproductions preceded the fixes: the initial store lifecycle checks exposed 12
failures; the creation/close race exposed one; review checks exposed four early
pin/favorite mutations and two native-delivery completion failures. The final
focused jobs pass those cases. Both material review findings were fixed.

The two complete regression jobs subsequently finished with zero failures.
Their archives were verified against Git and unchanged worker inputs:
macOS 15 artifact `15848403174`, SHA-256
`b5a92e0b1f33f29ebc893d9330903015fc8883a8dcd7c247aa681e2cf956db7c`;
macOS 26 artifact `15847339314`, SHA-256
`2cfc94c2b974a76c2099b0e09a0188b5ddc13b75e60a214b70348a2b3fe47ef8`.
These results qualify this lifecycle checkpoint's existing regression suite.
They precede the later folder, startup-window and primary-window changes and do
not include the separate motion or hosted shared-preview release gates. The
superseded pre-review run `47320220229` was cancelled and supplies no full-suite
success evidence.

## Pending qualification

The public preview still uses WebKit. Native startup and application menus, URL
loading with enforceable website protection, downloads, permissions, extension
marketplace and original uBlock installation/update flows, genuine runtime
signing, restored-session runtime behavior, site compatibility, accessibility,
sidebar paint/motion, performance and distributable packaging remain release
gates. Compiling the actual adapter and testing its model boundaries does not
qualify the Chromium browser runtime or the complete browser.
