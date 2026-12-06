# Chromium preview checkpoint — December 6, 2026

The Chromium development target compiles as an optimized Apple silicon Mac app.
Production source checkpoint: `d934e2b9223ae4477ee4c0665a6df8b9849843e6`.
The public download remains the WebKit 0.24 preview; this checkpoint is not a
signed, installed or release-qualified Chromium browser.

## Implemented in the Chromium target

- Native Alcove windows, sidebar and existing tab/Space metadata workflows.
- Engine-backed navigation, Find, page zoom, exact-tab Print and cached tab mute controls.
- Native window/page adoption, including script-written blank pages, retained
  normal writers, private child ownership and cancelled-close recovery.
- Normal/private download list, progress, pause/resume/cancel and Finder reveal.
  Private groups use fresh reserved parent directories and explicitly scoped rows.
- Chrome Web Store browsing, reviewed CRX/unpacked installation controls,
  extension management, and a separate signed-manifest update product.
- Improved welcome/customization and sidebar mounting. The original greeting
  respects the actual system Reduce Motion preference.

These statements describe implemented source and compiled interfaces. They do
not establish actual Chromium engine behavior or arbitrary extension compatibility.

## Verification

| Check | Result | Scope |
| --- | --- | --- |
| Optimized complete Chromium app | Core + owner compile/link passed | 304 immutable source inputs; 531 vendor framework entries preserved; Print/mute/native-navigation selectors linked |
| Complete existing manual suite | 5,353 passing assertions; 16 Core XCTest tests | [Source d934e2b](https://github.com/SinfulSoul007/alcove/actions/runs/47601330258); includes the new Print/audio production code |
| Native Print | 27/27 | [Source d934e2b](https://github.com/SinfulSoul007/alcove/actions/runs/47601030636); real AppDelegate/menu/store with controlled engine boundary |
| Native tab audio | 15/15 | Same qualified native run; cached sidebar state and original binding/lifecycle fences |
| Native window adoption | 12/12 | [Reviewed window source](https://github.com/SinfulSoul007/alcove/actions/runs/47594620298); real owner, writer and host with controlled native surface |
| Find / zoom / stored-page regressions | 23/23, 16/16, 363/363 | [Combined source](https://github.com/SinfulSoul007/alcove/actions/runs/47593492483) |
| Welcome with Reduce Motion off/on | 11/11 and 10/10 | [Actual composed captures](https://github.com/SinfulSoul007/alcove/actions/runs/47591344486); inspected opening, pen and setup frames |
| Sidebar composed rendering | 20/20 across six cases | Same run; actual 1260×674 available wide viewport, 960×494 and 760×400; controlled page surface |
| Original vs shared fixture compiler | Matching 67 + 23 + 12 assertions in both modes | [Runtime equivalence](https://github.com/SinfulSoul007/alcove/actions/runs/47595737398) |

The complete manual-suite artifact was authenticated against all 881 Git-tracked
inputs before and after execution. The separate native Print and audio fixtures
cover the new commands; they are not part of the legacy manual-suite assertion count.

The legacy test-server startup failure was traced in a real macOS runner to a
reverse hostname lookup before publishing its port. The fixture now binds its
numeric loopback address without that lookup; the unchanged native media/window
batch [passes](https://github.com/SinfulSoul007/alcove/actions/runs/47597163039).

## Remaining qualification

A legitimate Apple Development identity on the test Mac is needed for local
Chromium launch with normal code-signing protections. Public distribution also
needs the appropriate signing/notarization and installed-package checks.

Actual Alcove Chromium startup, original uBlock filtering/popup/options,
private extension behavior, site and download/Print behavior, child sandboxing,
performance/energy, minimum-OS and Intel coverage remain unqualified. Full Arc
parity and arbitrary Chrome extension compatibility remain open. Native Open and
dangerous-download approval are not exposed by this download UI. Known WebKit
temporal sidebar-resize failures remain tracked separately; static geometry
checks do not prove smooth Chromium painting.

No new public Chromium DMG, release tag or main-branch merge was performed.
