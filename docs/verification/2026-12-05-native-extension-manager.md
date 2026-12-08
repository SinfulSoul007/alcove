# Native extension manager verification — 2026-12-05

The development Chromium backend now has an installed-extension manager for one named normal profile. It supports refresh/search, enable/disable, pin/unpin, reload, removal confirmation and permission/site/error details. Its profile stays fixed while changing tabs or Spaces; source teardown and authority withdrawal retire pending work. The toolbar still offers management on a selected blank tab/Easel or when page-action data fails. The app’s Close and Extensions commands recognize the manager and its removal sheet.

Qualified product source: c8c6c84ba9771cb0d6bbfab065b765e6a215a228. Final test-driver source: be51987f2298aba7ef9877c226a406a6cd257742 (only a QA pin-availability timing correction afterward; production inputs match).

- Actual pinned SDK: all three compile/link stages exited 0; 185 Browser sources and 256 unchanged compiler inputs; fixed service exports and manager/lifetime/action/factory composition verified. Engine `4a1798f6c0b6fed46834c88ca51e9c8c278074c2`. No vendor engine or host GUI executed.
- Dedicated VM: manager 36/0, management 45/0, live minimum 560×400 resize, details/search/no-match/list restoration, actual named removal sheet and cancellation passed. Sole layout QA window closed afterward. All eleven focused modes total 849 passing assertions, 0 failures and compiler errors; every mode exited 0.
- Hosted [run 47503387887](https://github.com/SinfulSoul007/alcove/actions/runs/47503387887): all six workers succeeded, 2,022 PASS assertions / 0 failures; all six original ZIP digests authenticated, 753 tracked files matched the exact source before and after each worker, every individual mode exited 0.
- Full canonical manual suite `bash scripts/build.sh test`: 5,120 PASS lines, 0 failures, 0 compiler errors, exit 0. The guest source was exact `be51987f2298aba7ef9877c226a406a6cd257742`, with a clean working tree. Host SwiftPM failed before tests with the installed CLT swift-package/BuildServerProtocol dynamic-library mismatch; host tools were not modified.

One fresh review found no Critical, five Important findings and one deferred Minor. Toolbar/app-menu failures reproduced in the real request coordinator/AppDelegate: 35 checks, 11 failures; corrected driver adds the outstanding-confirmation history case and passes 36/0. The compiling history/pin baseline failed 4 of 45 Core checks, then passed 45/0 after the corrections. The newly added cancellation-handle reentry cases passed against the existing token order; that finding was missing coverage rather than a demonstrated implementation bug. No second review was dispatched.

## Rulings I made

1. Continue authorized inline work on the existing isolated worktree and a separate feature branch. Repeated design/integration menus were already waived. Cost: the user may prefer a different UI; the changes remain reviewable on the branch.
2. Give the private-profile test its required registered normal parent instead of bypassing the real pool’s authority. Cost: this test verifies manager denial, while separate profile tests cover private-family isolation.
3. Use an opt-in layout QA window with controlled registry data; its actions return unavailable rather than pretend the vendor engine ran. Cost: it proves UI behavior only.
4. Genuine native service effects and runtime remain unqualified. Actual SDK compilation proves linkage and API composition. Cost: native activation and full-uBlock claims remain blocked on their separate qualification.
5. Require hosted and live appearance evidence before completion. Keyboard routing and the live window were checked; a dedicated assistive-technology audit remains open. Cost: these results cannot establish full accessibility.
6. Installation/marketplace, updater, signing and public release remain work under the broader browser goal. Cost: this manager does not finish the browser.
7. Preserve profile-wide consent for the exact normal profile and the SDK’s presentation-tab semantics. Cost: approval may be presented through another visible same-profile window; no unsupported request-time document claim is made.
8. Do not guess or auto-acquire a profile for a never-bound startup window. Cost: management waits until a real profile binding is ready.
9. Close the manager when the captured profile name changes. Cost: the user reopens it after renaming, and confirmations avoid outdated names.
10. Expand QA to the actual toolbar coordinator and AppDelegate with a real application event loop and bounded focus prerequisites. Cost: these checks require a GUI runner.
11. Keep the original request fixture’s manager capability absent by default, and supply it explicitly for the new management cases. Cost: fixtures remain boundary tests; the genuine producer still requires runtime qualification. The original 20 assertion bodies are unchanged.
12. Latch original-profile revocation synchronously using only host caches, while deferring SDK validation and window cleanup. Cost: availability changes must remain observable; unrelated profiles must not revoke the original manager. Every transport uses the wrapped permanent capability.

## Deferred minor

An initial catalog failure can display “No matching extensions” before a successful snapshot. The error and Refresh remain actionable.

The public main browser remains WebKit. This component creates no new DMG and makes no native-runtime, marketplace, full-uBlock, perfect-UI or release-readiness claim.
