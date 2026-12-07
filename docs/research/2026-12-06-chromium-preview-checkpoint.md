# Chromium preview checkpoint — December 6, 2026

This records the earlier `5abcda2` milestone. For device choosers, address/card
prompts, casting, Options and newer evidence, see the
[next verified checkpoint](2026-12-07-native-chromium-workflows.md).

Production source: `5abcda257b85c93a4e985ace6cc066f4f3c21e35`.
The optimized Apple silicon app compiles and links against the pinned Ardia SDK
with empty compiler logs. Native browser workflows, PDF export, Easel captures,
extension side panels, script-permission controls and Developer Tools are
implemented. This remains an unsealed development app. The public DMG contains
the WebKit 0.24 preview; no Chromium download has been release-qualified.

## Implemented source

- Alcove windows, resizable sidebar, Favorites, pinned folders, Today, Spaces,
  themes/customization and first-launch motion with Reduce Motion support.
- Native page/window adoption, navigation, Find, zoom, exact-tab Print and Save,
  cached tab audio, committed-page bookmarking and explicit native file choices.
- Native Reader extracts the original Chromium document into a separate,
  nonpersistent, script/network-disabled reading view. Its search, appearance and
  links retain the original page/profile authority. The same Reader session now
  follows inspector dock changes without replacing the website mount.
- Dedicated PDF export uses bounded, validated immutable bytes, the native Save
  panel and the existing accepted-file writer/termination drain. Preparation is
  revoked by source document or mount replacement; an accepted write survives
  closing its source window.
- Save Page to Easel captures the original native viewport, or the displayed
  inert Reader, and reuses the existing preview/crop/destination/asset flow.
  Attribution stays with the source document; private captures do not save to
  normal metadata. Live native Chromium page capture is not implemented.
- Inline extension side panels resize beside the website. They follow the
  active tab's effective panel options within their original profile/window;
  changed or disabled options replace or close the old panel.
- Develop offers Developer Tools, Console and Close. The host preserves
  Chromium's full inspector viewport behind the inspected page, including
  hidden-page and fractional-size layouts, and defers work during callbacks.
- Available extensions expose an explicit, titled native **Allow user scripts**
  checkbox. Its current registry value remains authoritative while a request is
  pending. Policy, availability and original-profile revocation still apply.
- Settings and the final welcome step offer **Make Default Browser**. Only an
  explicit action requests the macOS change; both HTTP and HTTPS handlers must
  match before success is shown. Actual system consent remains untested.
- Downloads include pause/resume/cancel, identity-checked Open/Finder reveal and
  exact-row confirmation before keeping a flagged download.
- Chrome Web Store browsing, CRX/unpacked installation and management. **Install
  uBlock Origin…** reviews the official, hash-pinned, unmodified 1.77.0 Chromium
  ZIP and invokes the native unpacked installer. It updates manually and private
  access stays off. Actual filtering and general extension execution remain
  unqualified, despite the pinned engine's Manifest V2 support.
- Product-specific signed update manifests and separate WebKit/Chromium feeds.

## Verification

The [combined run](https://github.com/SinfulSoul007/alcove/actions/runs/47640341420)
uses source `e7fadb8`. Eight selected jobs passed. The script-permission checkbox
lane exposed missing native accessibility identity; the minimal standard-checkbox
correction passes its real-control checks and existing manager regression in the
[focused follow-up](https://github.com/SinfulSoul007/alcove/actions/runs/47640873393)
at production source `5abcda2`. The original combined run remains failed.

| Check | Result | Scope |
| --- | --- | --- |
| Optimized Chromium app | Core + owner compile/link passed | Production source; 326 Git-bound inputs, `-O`, empty logs; 531 vendor entries unchanged; 16 native images |
| Native PDF export | 25/25 | Combined source; real menu/panel display, cancellation, revocation, document/mount fences and write drain; controlled engine and chooser acceptance |
| Native Easel capture | 24/24 | Combined source; real preview/publication, original-window ownership, private/Reader paths; controlled native screenshot boundary |
| Existing WebKit capture | 23/23 + 14/14 + 9/9 | Combined source; source/coordinator and actual website/Reader captures |
| Extension side panel | 21/21 | Combined source; actual host/resizing, toolbar replacement, active-tab options and stale action refusal |
| Native Developer Tools | 18/18 | Combined source; actual menu/host, docking, zero/fractional layouts, callback deferral, ownership and close; controlled vendor boundary |
| Native Reader / WebKit regression | 27/27 + 50/50 | Combined source; same-session inspector resize plus existing actual WebKit Reader |
| Script-permission control / manager | 11/11 + 36/36 | Production source; real native checkbox identity/role/actions, confirmed-state UI, revocation and existing manager behavior |
| Default browser / management / inspector geometry models | 13/13 + 58/58 + 14/14 | Production source; controlled system mutation and pure models |
| Static sidebar | 20/20 | Combined source; does not qualify temporal website painting |
| Core XCTest / package integrity | 16/16 + 11/11 | Combined source |

All seven successful native artifacts were authenticated against GitHub ZIP
digests and all 924 tracked inputs before/after execution. Repeated policy runs
are not extra unique coverage. These fixtures exercise the actual native
controllers with controlled engine boundaries; they do not run vendor Chromium.

Apple does not support programmatically activating
[`NSSavePanel.ok(_:)`](https://developer.apple.com/documentation/appkit/nssavepanel/ok(_:)).
The PDF fixture therefore tests actual panel display/cancel/revocation and uses
the existing controlled chooser seam for acceptance. A real user's Save action
remains unverified.

Earlier download Open/Keep and original-uBlock installer checks remain recorded
in [run 47631040820](https://github.com/SinfulSoul007/alcove/actions/runs/47631040820)
at `01bfeeb`, with Reader's earlier correction at `e925fb6`. The historical full
manual suite passed 5,353 printed assertions and 16 XCTest cases before these
later changes. The complete release suite has not passed at this latest source.

The local app is retained at
`work/browser-delivery-20261206-native-accessibility-optimized/package/AlcoveChromiumPreview.app`.
Its owner SHA-256 is `b4ca58e27c0b5174f0ae189bb640f7d2c835050f328847b436561abdb4b97f1c`.
Neighboring manifests bind the compiled inputs to the production commit. Strict
seal verification fails as expected for the unsealed app. No signing, vendor
byte modification, protection change or browser/engine execution was performed.

## Remaining release work

- Actual Chromium startup/sites, original-uBlock filtering and extension
  execution; child-process confinement; performance/energy; minimum-OS/Intel
  coverage; signed installed-app and public distribution validation.
- Legitimate Apple Development identity setup for the planned protected local
  engine test remains unresolved. Normal Developer ID/notarization setup is
  separate public-release work. No signing credential was inspected or created.
- The dedicated VM is running and permission preflight succeeds, but its helper
  still returns no guest display. Live VM verification remains unavailable.
- The pinned engine uses fixed `Ardia Safe Storage` / `Ardia` Keychain names.
  Alcove metadata/profile directories do not rename them; an Alcove namespace
  requires a reviewed source rebuild. Prompt behavior remains untested.
- Private Chrome extensions, extension file-access controls, live native-page
  captures and automatic restoration of explicitly selected local files remain
  unavailable. Device/cast and password/autofill host workflows need further audit.
- [Temporal WebKit resize checks](https://github.com/SinfulSoul007/alcove/actions/runs/47604608178)
  still fail four assertions on macOS 15 and five on macOS 26. Static sidebar
  checks do not establish smooth Chromium painting. No release gate was waived.

Safari-level speed, full Arc parity, arbitrary Chrome-extension compatibility and
complete security have not been established. The full browser goal remains open.
