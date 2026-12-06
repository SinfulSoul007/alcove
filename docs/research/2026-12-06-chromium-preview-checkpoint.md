# Chromium preview checkpoint — December 6, 2026

Production source checkpoint: `b5039283555eb9b1676741d1e968146ccedbca71`.
The complete optimized Apple silicon app compiles and links against the pinned
Ardia SDK. The [combined native verification run](https://github.com/SinfulSoul007/alcove/actions/runs/47612090309)
finished with all 20 jobs successful on this source.

This is an unsealed development app, not a release-qualified Chromium browser.
The public DMG remains the WebKit 0.24 preview. The native fixtures exercise real
Alcove controllers and AppKit with controlled engine boundaries; they do not
execute the vendor Chromium engine or establish uBlock compatibility.

## Implemented source

- Alcove windows, sidebar, tab and Space metadata, and native page/window adoption.
- Native navigation, Find, zoom, exact-tab Print and Save, and cached tab audio.
- Cmd-D bookmarks committed page metadata and pins the existing tab without
  reloading its document. Shifted menu shortcuts and native key reservations use
  AppKit’s shifted-character rules.
- Cmd-O selects HTML, PDF or plain-text files through a native chooser. The
  original window, profile, tab, binding and current user intent receive the
  selection. Normal metadata commits before dispatch; private state stays in
  memory. Generic address, incoming-link and restore paths still reject file URLs.
- File choices tolerate benign title changes and unrelated background commits.
  A changed target document cancels the old choice before dispatch; the accepted
  load can commit its own new document without producing a false stale-page error.
- Normal/private download list, progress, pause/resume/cancel and Finder reveal.
- Chrome Web Store browsing, reviewed CRX/unpacked extension installation and
  management, and separate product-specific signed update manifests.
- Welcome/customization with actual system Reduce Motion support, and composed
  sidebar rendering checks.

## Verification and limits

| Check | Result | Scope |
| --- | --- | --- |
| Complete optimized Chromium app | Core + owner compile/link passed | 308 Git-bound inputs, empty compiler logs, `-O`; all 531 vendor framework entries unchanged; 16 native images |
| Combined native verification | 20 successful jobs | Exact source above; 18 original fixture artifacts authenticated against GitHub digests and all 892 Git inputs before/after execution |
| Bookmark / shifted Split shortcut | 32/32 | Real menu dispatch and persisted bookmark/pin transaction; original native page and draft retained |
| Local file acceptance / actual chooser | 58/58 and 13/13 | Normal/private routing, durable ordering, cancellation, metadata changes, background/target document commits and immediate load callbacks |
| Selected local-file policy | 23/23 | Foundation URL-shape policy; generic file entry points remain restricted |
| Save / Print / tab audio | 27/27, 27/27, 15/15 | Exact-tab command requests and final context/ownership guards; no real printer, save result or audio engine qualification |
| Navigation / incoming links | 48/48 and 7/7 | Native controller and real transaction flow with controlled engine source |
| Find / zoom / stored-page integration | 23/23, 16/16, 363/363 | Includes native shortcut reservation and shared controller regressions |
| Native window adoption | 12/12 | Actual host/owner/writer composition, controlled native page surface |
| Extension install / CRX chooser | 15/15 and 7/7 | Controlled native installation boundary; actual extension execution unqualified |
| Download availability | 7/7 | Unsupported-SDK and host availability behavior; actual transfers unqualified |
| Welcome Reduce Motion off/on | 11/11 and 10/10 | Actual composed captures and system preference, without vendor engine execution |
| Static sidebar rendering | 20/20 across six cases | Controlled page surface; actual wide viewport 1260×674, plus 960×494 and 760×400 |
| Core XCTest / Linux package checks | 16/16 and 11/11 | Same combined source |
| Complete existing manual suite | 5,353 passing assertions, zero printed failures | [Earlier source d934e2b](https://github.com/SinfulSoul007/alcove/actions/runs/47601330258), before these final Bookmark/Save/Open changes |

Repeated policy runs are not additional unique coverage. The original/shared
fixture compilers also passed [native runtime equivalence](https://github.com/SinfulSoul007/alcove/actions/runs/47595737398).
The shared compiler remains optional. Reverse-DNS test-server startup was fixed
without relaxing its assertions or timeout budget.

The local compile artifact is retained at
`work/browser-delivery-20261206-open-save-bookmark-optimized/package/AlcoveChromiumPreview.app`
in the task workspace. Its owner SHA-256 is
`02d838ed77e2228324d44e7c467cfa0d9f933c8e33a960858dcb3924e34247eb`.
The neighboring source manifest, Git binding and delivery receipt record all
inputs. Strict seal verification fails as expected for this unsealed app. No
signing, vendor-byte modification, runtime-protection change or browser/engine
execution was performed by that build.

## Remaining release work

- Actual Chromium startup, committed sites, original uBlock filtering/popup/options,
  extension execution and installed-package behavior remain unqualified. Local
  protected testing needs a legitimate Apple Development identity on its test Mac;
  normal public signing/notarization and installed distribution require their own
  release checks. The existing identity setup question remains pending.
- The dedicated VM helper reports running and permission-ready, but its
  ScreenCaptureKit query returns no displays. This prevents current live VM UI
  verification; permission preflight is not capture readiness.
- The pinned engine uses the fixed `Ardia Safe Storage` / `Ardia` Keychain item.
  Alcove’s metadata key is separately named. Bundle ID and profile directories do
  not rename native Safe Storage. An Alcove-specific native namespace requires a
  reviewed engine source rebuild; prompt behavior and access refusal need runtime
  testing. [Storage scope and pinned source evidence](2026-12-05-chromium-delivery.md).
- Private Chrome extension inheritance is unavailable. Fresh private parent
  groups have separate extension registries; an incognito toggle alone cannot
  provision them. Private extension controls remain disabled.
- Native Reader, page capture to Easel, dedicated PDF export, downloaded-file Open
  and dangerous-download approval are not exposed by this target. Automatic
  restoration of user-selected local files is also unavailable under the current
  ephemeral selection policy.
- [Temporal WebKit resize checks](https://github.com/SinfulSoul007/alcove/actions/runs/47604608178)
  still fail four assertions on macOS 15 and five on macOS 26. The trace finds
  remote document presentation behind host geometry. Static geometry checks do
  not prove smooth Chromium painting; no unsupported layer patch or test waiver
  was applied.
- Actual child-process confinement, website/extension compatibility, performance,
  energy, minimum-OS and Intel coverage remain open. Safari-level speed, full Arc
  parity, arbitrary Chrome extension compatibility and complete security have
  not been established.

No new Chromium DMG, public release tag or main-branch merge was made. The full
releasable-browser goal remains open.
