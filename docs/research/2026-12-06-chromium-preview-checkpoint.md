# Chromium preview checkpoint — December 6, 2026

Production source: `e925fb6ad292bff02d49f8cc25f8832f9a46f314`.
The optimized Apple silicon app compiles and links against the pinned Ardia SDK.
Native Reader, download Open/Keep controls, and direct original-uBlock installation
are implemented. This is an unsealed development app. The public DMG remains the
WebKit 0.24 preview; no Chromium download has been release-qualified.

## Implemented source

- Alcove windows, resizable sidebar, Favorites, pinned folders, Today, Spaces,
  themes/customization and first-launch motion with system Reduce Motion support.
- Native page/window adoption, navigation, Find, zoom, exact-tab Print and Save,
  cached tab audio, committed-page bookmarking and explicit native file choices.
- Native Reader extracts from the captured Chromium document and renders a bounded
  article in a separate, nonpersistent, script/network-disabled Reader view. It
  shares the existing reading appearance/search UI. Cmd-L can cover Reader without
  discarding it; fresh links keep the original page/profile authority. Document,
  binding, window and physical mount changes revoke the old session.
- Downloads expose progress, pause/resume/cancel, identity-checked Open and Finder
  reveal. Keeping a flagged download requires an explicit, one-shot confirmation
  for its exact current row. Confirmation overlays the actual Library sheet;
  periodic polling pauses while consent is pending, and owner revocation still
  cancels it. Normal macOS file-opening/quarantine behavior remains in place.
- Native Chrome Web Store browsing, CRX/unpacked installation and management.
  **Install uBlock Origin…** fetches the official, hash-pinned, unmodified 1.77.0
  Chromium ZIP, reviews the original profile and permissions, publishes stable
  native-profile resources and invokes the native unpacked installer. Private
  access stays off and this unpacked installation updates manually.
- Product-specific signed update manifests and separate WebKit/Chromium feeds.

The pinned engine retains Manifest V2 support and includes the Web Store install
flow. These source contracts support the integration design; actual Chromium
installation, original-uBlock filtering, popup/options and general extension
compatibility remain unqualified.

## Verification

The [grouped run](https://github.com/SinfulSoul007/alcove/actions/runs/47631040820)
uses source `01bfeeb332aebce1624f4b449a7f099f4354a07b`. Its six other selected jobs
passed. Reader exposed a Find-menu validation defect: its own search was gated on
source-page Find support. The minimal correction above passes the same unchanged
26 assertions in the [isolated Reader run](https://github.com/SinfulSoul007/alcove/actions/runs/47631638011),
which also verifies the existing WebKit Reader presentation.

| Check | Result | Scope |
| --- | --- | --- |
| Optimized Chromium app | Core + owner compile/link passed | Latest source; 314 Git-bound inputs, empty compiler logs, `-O`; 531 vendor entries unchanged; 16 native images |
| Native Reader | 26/26 | Latest source; real menus, Cmd-F/Cmd-L/Escape, inert renderer, links, private context, stale callbacks and actual mount cleanup; controlled extraction boundary |
| Existing WebKit Reader | 50/50; owned-store cleanup passed | Latest source; actual loopback website and shared Reader presentation |
| Native Downloads UI | 21/21 | Grouped source; actual SwiftUI Library sheet, Open routing, critical Keep confirmation, cancellation and revocation |
| CRX / original-uBlock manager actions | 11/11 | Grouped source; exact manager window, installation exclusivity, acknowledgement and close cleanup |
| Native installer / stored-page integration | 15/15 and 363/363 | Grouped source; controlled vendor boundary and actual native controllers |
| Reader markup / downloads / private downloads | 21/21, 68/68, 18/18 | Pure model policies; Unicode syntax, exact-row approval, polling and file identity |
| Original-uBlock installation model | 25/25 in CI; 31/31 with the official ZIP locally | Explicit review/cancellation plus actual archive hash, tamper rejection, byte-preserved resources and stable publication; no extension execution |
| Core XCTest / Linux package checks | 16/16 and 11/11 | Grouped source |

All five successful native fixture artifacts were authenticated against GitHub
ZIP digests and all 902 tracked inputs before/after execution. Repeated policy
runs are not extra unique coverage. Native controller fixtures use controlled
engine boundaries; they do not execute the vendor Chromium engine.

The earlier [20-job command baseline](https://github.com/SinfulSoul007/alcove/actions/runs/47612090309)
at `b5039283555eb9b1676741d1e968146ccedbca71` covers Bookmark/Save/Open, navigation,
Find/zoom, audio, window adoption, welcome and static sidebar checks. The earlier
[complete manual suite](https://github.com/SinfulSoul007/alcove/actions/runs/47601330258)
passed 5,353 printed assertions and 16 XCTest cases before these later changes.
Neither is a rerun of the complete suite at the latest source.

The current local app is retained in the task workspace at
`work/browser-delivery-20261206-reader-find-optimized/package/AlcoveChromiumPreview.app`.
Its owner SHA-256 is `ec02b4fb1e5ff6e0758aa0991b513dd7f9a86dc7a14f7c9b96d0847a901cecf6`.
Neighboring manifests bind its inputs to the production commit. Strict seal
verification fails as expected for the unsealed app. The build performed no
signing, vendor-byte modification, protection change or browser/engine execution.

## Remaining release work

- Actual Chromium startup, committed sites, original-uBlock filtering and extension
  execution; child-process confinement; performance/energy; minimum-OS and Intel
  coverage; signed installed-app and public distribution validation.
- A legitimate Apple Development identity is needed for the planned protected
  local engine test. Public Developer ID signing/notarization requires the normal
  release setup. No signing credential was inspected or created by this sprint.
- The dedicated VM is running and permission preflight succeeds, but its helper
  still returns no guest display. Live VM verification remains unavailable.
- The pinned engine uses the fixed `Ardia Safe Storage` / `Ardia` Keychain item.
  Separate Alcove metadata/profile directories do not rename it. An Alcove native
  namespace requires a reviewed source rebuild; prompt behavior remains untested.
- Private Chrome extensions, native page capture to Easel, dedicated PDF export
  and automatic restoration of explicitly selected local files remain unavailable.
- [Temporal WebKit resize checks](https://github.com/SinfulSoul007/alcove/actions/runs/47604608178)
  still fail four assertions on macOS 15 and five on macOS 26. Static sidebar
  checks do not establish smooth Chromium painting. No release gate was waived.

Safari-level speed, full Arc parity, arbitrary Chrome-extension compatibility and
complete security have not been established. The full browser goal remains open.
