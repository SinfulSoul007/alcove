# Native Chromium workflows — December 7, 2026

This records the earlier native-workflow milestone. The [private uBlock checkpoint](2026-12-07-private-chromium-extensions.md) adds pre-website preparation, exact publication/profile ownership and later verification.

Alcove now hosts device selection, address/card-save prompts, casting and
installed-extension Options in its native interface. This is development source,
not a release-qualified Chromium download. The public DMG remains WebKit 0.24.

## Behavior

- Device requests show an unselected native table. Live engine snapshots clear
  selection; confirmation uses the original request and current revision. Scan,
  adapter settings, Cancel and external sheet dismissal use the same scoped
  action path. Button accessibility roles are explicit.
- Supported address saves, address updates and local-card saves display the
  original engine summary. Accept, decline and dismissal resolve its exact
  request ID. Replaced documents, mounts, profiles or windows revoke the old UI.
  Private browsing does not offer persistent storage writes. Password-save UI
  remains unavailable; it is not covered by these autofill checks.
- View → Cast opens the original page's live dialog with sinks, issues and
  supported modes. Start/Stop use that dialog's sink/route IDs and revision;
  the host never reports success before the engine does. Actions and source
  selection have explicit native accessibility roles. Hardware casting and
  global route management are not qualified.
- Available installed extensions offer Options. Only canonical resources of
  that exact extension are accepted. The typed URL bypasses the address bar's
  web-only parser and uses the original profile's durable navigation transaction.
- Native consent also keeps the original mounted-page lease, preventing a
  remount from reviving old request authority.

## Evidence

Production source: `df653c3a8d521a2b65707e4f135b98ca0e128a95`.
The new workflows first ran at `5f38f325`; focused follow-ups corrected the
extension URL path and chooser/Cast accessibility. The initial failed runs are
retained, and the following results have exact-source authenticated artifacts.

| Check | Result | Evidence source |
| --- | --- | --- |
| Native device chooser | 14/14 | `b1f47af` — [native UI and cancellation](https://github.com/SinfulSoul007/alcove/actions/runs/47748332487) |
| Address/card prompt UI | 27/27 | `5f38f325` — [native alerts](https://github.com/SinfulSoul007/alcove/actions/runs/47645864505/job/146070534980) |
| Cast UI and accessibility | 13/13 | `df653c3` — [native Cast and accessibility](https://github.com/SinfulSoul007/alcove/actions/runs/47749238213) |
| Extension permissions / Options / manager regression | 19/19 + 36/36 | `5f38f325` — [native manager controls](https://github.com/SinfulSoul007/alcove/actions/runs/47645864505/job/146070534997) |
| Exact native URL and profile routing | 50/50 | `c410426` — [Options navigation fix](https://github.com/SinfulSoul007/alcove/actions/runs/47747887614) |
| Native stored-page ownership regression | 363/363 | `5f38f325` — [actual store/host](https://github.com/SinfulSoul007/alcove/actions/runs/47645864505/job/146070535049) |
| Device / autofill / Cast pure models | 31/31 + 36/36 + 51/51 | Authenticated policy logs within the native artifacts |

Seven successful native artifacts each bind all 942 tracked inputs before/after
their individual run to its stated source. Their different source identities
are preserved; these are not a claim that a full release suite passed at HEAD.
The follow-up accessibility tests preserve all original functional checks.

These tests run real AppKit controllers with controlled engine boundaries in
disposable macOS 26 ARM / Xcode 26.5 CI. Artifact digests and tracked source hashes
are authenticated before/after execution. They do not establish vendor engine,
Bluetooth/USB/HID/serial hardware, cast receivers, credential-storage behavior,
original-uBlock filtering or arbitrary extension compatibility.

The optimized Apple silicon app compiles and links against the pinned actual
Ardia SDK at the production source above: 337 Git-bound inputs, two successful
compiler exits and empty compiler logs. All 531 vendor framework entries remain
unchanged; the package contains 16 native images. No browser or vendor engine
was executed, no signatures were changed, and runtime protections were not
relaxed. Strict seal verification still fails for this unsealed development app.

The retained local package is
`work/browser-delivery-20261207-native-workflows-final-optimized/package/AlcoveChromiumPreview.app`.
Its owner SHA-256 is `805a9f36c2a1d76fd80db640c568cae4098bc133e31cede5a361eb1a607eaed9`. Adjacent source manifests
bind the compiled files to the Git commit; this is build evidence, not an
installed-app or public-download qualification.

## Work required before a Chromium release

- Qualify real Chromium startup, websites, extension installation/execution,
  original-uBlock filtering, private browsing, child-process confinement,
  performance, supported OS/architecture coverage and installed distribution.
- Complete legitimate development signing for the planned engine tests, then
  public signing/notarization and update/install qualification. The development
  app's unsealed build is not a public Chromium DMG.
- Restore the dedicated VM display. Its official helper still reports no guest
  display despite a running VM and granted capture/input permissions.
- Rebuild the reviewed engine source with Alcove's own safe-storage namespace;
  its current fixed Ardia Keychain identifiers are unchanged. Repeated-prompt
  behavior has not been qualified.
- Add atomic engine request identity and invalidation for password-save consent.
  Source auditing of the pinned engine shows that public password metadata
  cannot distinguish an underlying same-length
  credential replacement; a host-generated ID cannot repair that boundary.
  See [the pinned engine resolver](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/ardiacore/src/ardia/core/ac_password_prompt.mm)
  and [Chromium's model replacement](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.88/chrome/browser/ui/passwords/manage_passwords_ui_controller.cc).
- Export real extension file-access applicability/preference state before
  presenting its control. Private extensions need explicit provisioning of the
  exact transient parent and end-to-end ownership tests; the current private
  parent does not inherit the persistent account's extensions.
- Complete live native-page Easel capture and selected-local-file restoration.
- Resolve temporal WebKit sidebar painting failures: four on macOS 15 and five
  on macOS 26 in [the retained failing run](https://github.com/SinfulSoul007/alcove/actions/runs/47604608178).
  Static/native host geometry does not prove smooth website painting. No gate
  was removed or waived.

The [previous checkpoint](2026-12-06-chromium-preview-checkpoint.md) retains PDF,
Reader, Developer Tools, Easel, sidebar and other earlier verification. Safari
speed, full Arc parity and a completely releasable Chromium browser remain open.
