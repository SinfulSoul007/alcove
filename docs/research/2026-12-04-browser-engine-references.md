# Browser references and Chromium direction

Reviewed 2026-12-04 in response to the user's three references. This is a
source/documentation comparison; it does not establish runtime parity or speed.

| Reference | What the inspected project uses | Useful lessons for Alcove |
| --- | --- | --- |
| [kanavdhanda/browser](https://github.com/kanavdhanda/browser) | Swift/AppKit and WebKit; separate lifecycle, persistence, extension and engine modules | Profile isolation, restoring sleeping tabs, explicit feature status and resource policies. Its status document records extension API gaps, so it does not demonstrate arbitrary Chrome-extension compatibility. |
| [Ardia](https://github.com/ardia-browser/ardia) | Patched Chromium framework, ArdiaCore bridge and a native GPUI interface | A full browser engine can retain native window ownership while hosting a separate native interface. Its documented full uBlock Origin support is the closest match to the requested extension behavior. |
| [Meridian](https://github.com/Undermove/meridian-browser) / [website](https://meridianbrowser.app/) | Chromium patches with its own interface; the earlier Electron implementation is archived | Spaces, pinned tabs, folders, split view, per-space themes and Arc import provide useful product references. It is a fork/build-maintenance approach, not a small WebKit extension service. |

## Inspected revisions

- Kanav browser: `3b0385d3909d4b826c0f5d005cf2e3e7b1eb320c`.
  [Package](https://github.com/kanavdhanda/browser/blob/3b0385d3909d4b826c0f5d005cf2e3e7b1eb320c/app/Package.swift),
  [engine decision](https://github.com/kanavdhanda/browser/blob/3b0385d3909d4b826c0f5d005cf2e3e7b1eb320c/docs/architecture/engine-decision.md),
  [feature status](https://github.com/kanavdhanda/browser/blob/3b0385d3909d4b826c0f5d005cf2e3e7b1eb320c/docs/STATUS.md).
- Meridian: `203109a2a97464bd349d28750b9dd0ec324a539d`.
  [README](https://github.com/Undermove/meridian-browser/blob/203109a2a97464bd349d28750b9dd0ec324a539d/README.md),
  [package metadata](https://github.com/Undermove/meridian-browser/blob/203109a2a97464bd349d28750b9dd0ec324a539d/package.json).
  Its README describes the Chromium implementation; the remaining Node package
  describes its separate tooling and must not be mistaken for the browser engine.
- Alcove's existing Ardia compile-only input remains pinned to
  `4a1798f6c0b6fed46834c88ca51e9c8c278074c2`. Reading current upstream references
  does not silently replace the reviewed engine or establish a supported update.

## Direction for Alcove

Proceed with one Chromium backend beneath Alcove's existing native interface.
The hard requirements are Chrome-style extensions and original uBlock Origin.
Retain the current WebKit preview while the native backend is integrated and
qualified; do not ship an unfinished engine switch or duplicate both complete
browser stacks in the first Chromium release.

Original uBlock Origin needs Manifest V2 and blocking request APIs. Stock Chrome
has removed MV2, so “uses Chromium” is insufficient. The maintained engine must
preserve those capabilities and we must test the unchanged extension, its popup,
options, filtering, persistence and updates in Alcove itself. Ordinary Chrome Web
Store installation requires its own permission, install, update and removal
flows; it is not granted automatically by embedding a rendering library.
See [uBlock's installation documentation](https://github.com/gorhill/uBlock#ublock-origin)
and [Chrome's MV2 timeline](https://developer.chrome.com/docs/extensions/develop/migrate/mv2-deprecation-timeline).
Original uBlock Origin is no longer in the Chrome Web Store. Its upstream
package and update source must therefore be handled separately from ordinary
store installs. Maintain MV2 on a current engine; freezing an old Chrome release
is not an acceptable update strategy.

Keep the interface independent of engine services: tabs, folders, favorites,
Spaces, themes and onboarding should survive the engine migration. Runtime
profiles, downloads, permissions, extension hosts and page lifecycle must use
their selected engine, including in private windows.

Chromium entails engine/helper packaging, prompt security updates, signing,
larger downloads and actual memory/energy measurements. Neither Chromium nor
WKWebView alone guarantees Safari performance. Assess the delivered application.

Current qualification is component-scoped: adapter and complete-consumer
compilation, model tests, and actual AppKit root tests on disposable CI. The
public DMG still uses WebKit. Native startup, restored-page command routing,
extension marketplace integration, signed runtime distribution and visual/site
qualification remain release gates. Upstream feature claims are references,
not claims that Alcove already implements them.
