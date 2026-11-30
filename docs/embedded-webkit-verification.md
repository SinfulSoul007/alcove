# Embedded WebKit work in progress

The original full uBlock Origin 1.76.4 passed the unchanged ZIP and CRX witness in [run 45539376893](https://github.com/SinfulSoul007/alcove/actions/runs/45539376893), with 24 native assertions and successful owned cleanup. The independently read-back result qualifies that test executable and pinned engine. **The ordinary downloadable app does not embed this engine yet.** The current public 0.23.0 preview remains on system WebKit; the developing 0.24.0 preview is being qualified separately.

## Engine alternatives checked on 2026-11-30

The user asked whether a separate service or Chromium could provide full uBlock,
and supplied three browser references. This is a source-level feasibility
assessment; no third-party browser was installed or executed, and no engine
switch is implemented by this document.

| Reference | What the inspected source establishes | Useful direction for Alcove |
| --- | --- | --- |
| [kanavdhanda/browser](https://github.com/kanavdhanda/browser) | Swift modules separate `EngineCore` from `EngineWebKit`, with a tab factory and engine-owned lifecycle. Its extension spike explicitly leaves full MV2 uBlock and blocking webRequest unresolved. | Keep browser state/lifecycle separate from the rendering backend; do not treat its MV3 examples as full-uBlock evidence. |
| [Ardia](https://github.com/ardia-browser/ardia) | Its native core embeds a modified Chromium framework based on pinned Helium sources. The uBlock build script verifies an upstream ZIP then modifies the extension, including its private-mode declaration and dashboard behavior, before loading its own per-profile copy. | Study a complete Chrome extension runtime and native-view bridge. Preserve an explicit distinction between a modified bundled blocker and Alcove's original-extension acceptance gate. |
| [Meridian](https://github.com/Undermove/meridian-browser) | Its current `chromium/` implementation patches Chromium directly, using a WebUI browser window and Chromium tab services. Electron is historical. The inspected ad-block patch implements EasyList/EasyPrivacy filtering. | Study Arc-style workflow, imports and engine release maintenance. A built-in filter-list blocker alone does not establish support for the original uBlock extension. |

The inspected Git trees were `3b0385d3909d4b826c0f5d005cf2e3e7b1eb320c`
(kanav), `01e54382d1d670ca96b42c8adacf17a99b13de37` (Ardia) and
`c6f4d12e0a5de411b64f0f8dec70ee342e8b5a51` (Meridian). Selected source
blobs were authenticated against each tree. Repository descriptions and test
claims are not independent runtime qualification. Ardia's NOTICE describes the
combined distribution as GPL-3.0 and its own source as Apache-2.0; no reference
code, asset or build output has been incorporated into Alcove.

Original uBlock needs an extension runtime with its background page, storage,
tab/frame identity and messaging, page scripts/CSS, and blocking request events.
Its [Chromium manifest](https://github.com/gorhill/uBlock/blob/master/platform/chromium/manifest.json)
still declares Manifest V2 and `webRequestBlocking`. A standalone DNS/proxy
service cannot supply that whole browser-facing interface. The filtering
extension must be integrated with the browser's request lifecycle and page
execution contexts. WebKit already has network/content service processes;
adding another generic service does not fill missing extension APIs.

[Current Chrome removed MV2 support](https://developer.chrome.com/docs/extensions/develop/migrate/mv2-deprecation-timeline),
and the full extension is no longer in the Chrome Web Store. Moving to stock
Chromium therefore does not automatically restore original uBlock. A Chromium
candidate must deliberately retain the necessary extension support and provide
an authenticated route to the official upstream package, independently of store
support for other extensions.

The retained-MV2 mechanism is concrete in Ardia's pinned Helium base. Its
`helium-pins.ini` selects Helium `41a32da3ed31e0c4a550b7f317f5ab095deee1c9`
and Chromium `158.0.8127.88`. The authenticated
[`extensions-manifestv2.patch`](https://github.com/imputnet/helium-chromium/blob/41a32da3ed31e0c4a550b7f317f5ab095deee1c9/patches/ungoogled-chromium/extensions-manifestv2.patch)
makes `ManifestV2Handler`'s legacy-disable decision return false and changes
deprecation UI. This supports evaluating a maintained current Chromium fork,
rather than freezing the browser on Chrome 138. It is source evidence, not proof
that the original extension installs or works in Alcove. The UI edits are not
required acceptance behavior and have not been copied into this project.

Helium's separately authenticated uBlock patches package a built-in component
extension, including manifest/public-key resource changes. That built-in path
does not establish the requested user-installed, unchanged upstream ZIP/CRX
flow. A candidate must qualify that flow separately, retain explicit site and
private-mode permissions, and update its engine and extension through maintained
authenticated inputs. No Helium source or binary has been executed or added to
the app. The four inspected upstream blobs, including `chromium_version.txt`,
were verified by Git blob hash and SHA-256 against the pinned tree.

Ardia's authenticated public `ArdiaCore.h` exports Objective-C engine lifecycle,
native `NSView` tab surfaces, ordinary/off-the-record profiles, extension-install
prompt delegates and extension actions/side panels. Inference: these are useful
seams for preserving Alcove's native interface without adopting the reference's
React Native shell. This is not a drop-in `WKWebView` replacement: its engine
owns startup/shutdown and profile contexts, and Alcove's existing page ownership,
navigation, permissions, capture, media and private-window behavior must all be
ported and qualified. No bridge implementation has been copied or executed.

The inspected source entitlement declarations differ from Alcove's current
policy: Ardia's main-app file does not declare App Sandbox, while its renderer
and GPU files declare JIT permission. Those files alone do not establish the
effective signed-process policy or Chromium's renderer sandbox. A prototype
needs a deliberate per-process policy and actual signed-package verification;
these declarations must not silently replace Alcove's entitlements. Existing
WebKit site-data stores also cannot be treated as Chromium profile directories.
Keep candidate data separate and qualify any user-selected migration explicitly.

Engineering recommendation: evaluate a complete Chromium backend in an isolated
development candidate because broad Chrome extension compatibility is a stated
priority. Keep Alcove's browser UI and owned window/profile model where practical.
Require actual original-uBlock installation/dashboard/network/cosmetic/lifecycle
checks, normal/private isolation, ordinary-app packaging, and balanced
performance/energy measurements before selecting a shipping engine. WebKit does
not automatically establish Safari performance, and Chromium does not establish
compatibility with every extension.

Shipping two equally supported engines immediately would add separate live-page
contexts, cookie/profile stores, extension runtimes, permissions and update/test
matrices. A Chromium extension would not automatically run in a WebKit tab.
Prefer one primary engine after the comparison; any later fallback needs a
specific user benefit and explicit behavior for logins, extensions and page
reloads. The existing system-WebKit preview continues qualification unchanged.

The patched-WebKit route remains technically viable: the unchanged original
1.76.4 ZIP/CRX witness already passed 24 assertions in the linked experiment.
That executable used development framework search paths and is not the ordinary
self-contained app. Its current prepared engine is arm64/macOS 26.5 only.
Legitimate matching-identity signing, public per-role service policy, actual
sandboxed packaged execution, updated vendor-version qualification and wider
platform support remain open. Both bundled-engine routes also need maintained
engine security updates; a new backend does not remove distribution/signing
work. The user has chosen to finish the unsigned preview before account/signing
work, so this assessment makes no new account or credential request.

## Verified packaging components

`scripts/engine/qualified-runtime.json` pins wrapper `1fc08bd2013efe318f3d7b7914a24dcf9af07916`, WebKit source `26695efdefc6076049ec50713a2c4e54b90b4d47` and source artifact `14965369072`. The input verifier freshly extracted and authenticated the exact original archive, all 18 patches, 27 roots, 10,568 members, link graph and three framework hashes. It preserves existing destinations and publishes no partially verified extraction.

All 21 actual regular Mach-O images were inspected. Developer-environment command removal was tested in memory with unchanged section bytes/offsets, platform fields and all other commands; the retained engine was untouched. The layout/dependency planner mapped all 10,568 members and all 21 images, with 26 owned dependency rewrites and seven explicit XPC alias replacements planned. The complete graph was copied into its normalized layout and all original file bytes/modes verified again after moving the prepared tree. The seven development XPC aliases now have actual service bundles at the framework lookup locations; an explicit resource alias and empty canonical framework directory preserve the other required lookup paths. Dynamic-library metadata relocation, signing and service execution are still required; this prepared tree is not a runnable app package.

The complete focused Python suite passes 32 tests, including malformed metadata, section/code/data/platform changes, unsafe or omitted dependencies, duplicate IDs, escaping members, the canonical optional input link, atomic staged output, bad service aliases, resource tampering/omission, unexpected extra output and verification after relocation. Test-only qualification journal derivation passes 14 actual Foundation checks and both ordinary and qualification helper variants typecheck without warnings. Qualification journals derive from an explicit run UUID under the app's writable container cache, rather than writing beside the executable in a signed bundle. Actual packaged sandbox recovery remains to be run.

## Metadata-relocation checkpoint

The focused component suite now passes45 tests with zero failures. Nine new
verifier tests first failed because relocation verification was absent; four
real-tool/filesystem tests then exposed the missing copy operation. The
implemented operation preserves authenticated input bytes/modes, rejects an
existing destination, uses Apple tooling on a temporary copy, verifies exact
allowed changes and atomically publishes a new file without replacement.
Insufficient header space and bad input publish nothing.

All21 actual images from the authenticated engine were independently relocated
through this operation. Every code/data section byte and offset, platform/OS
metadata, dylib version and unrelated command remains unchanged; only planned
install names/dependencies/rpaths and approved developer-search metadata changed.
Input files retain their original hashes. This qualifies these static image
copies only. Complete transformed-bundle assembly, signing, resources/notices,
native service execution and original-uBlock/ordinary-app/package gates remain
open. The original copied signatures are not valid after relocation and are not
used as native qualification evidence. See [component usage](../scripts/engine/README.md).

## Complete relocated engine tree

The component suite passes53 tests after complete-tree assembly and verification
were added. The new cases exercise full resource/service preservation, a moved
tree, unmapped dependencies, staging failure cleanup, existing destinations,
changed input/output/resources, unexpected code and missing/duplicated proofs.

The actual authenticated10,568-member engine graph was assembled with all21
metadata-relocated images. Full resource provenance and relative dependency
closure passed. The resulting tree was moved and independently verified again
against the immutable input; every original input member/hash remained unchanged.
This is a complete prepared engine fragment, without an app entry point or valid
post-transform signatures. `nativeAppQualified` and `ordinaryAppQualified` remain
false, and `signingPending` remains true. It is not a downloadable browser.

The dedicated VM's current public identity inventory reports zero valid
code-signing identities and no full Xcode installation. No private key was read,
exported or used. Signing/native service execution, licensing/source notices,
the frozen original-uBlock witness, ordinary app integration and distribution
qualification remain open.

## Unsealed frozen-witness app template

The component suite passes73 tests with the actual pinned vendor archives.
The frozen witness retains SHA-256
`2155d8b27904ca8105f3debee0d3f30242fa387c13d39d0072ed3fcdfea7b725`.
It compiles with the exact app-source baselineefeedfd8 and the scoped ownership
journal helpers; no test assertion or vendor code was edited. BrowserCore is
statically linked, and the complete engine plus original ZIP/CRX are packaged
with the qualification bundle ID and the26.5 deployment floor.

The actual optimized entry compiled with selected SDK metadata26.5, linked
SDK27.0.0 and deployment26.5. A too-strict initial SDK-equality guard was corrected
to preserve the actual SDK label while requiring the deployment floor and a
compatible SDK. Apple tooling's automatic rewrite of linker ad-hoc signatures
then triggered the strict file-length guard. The entry is now linked unsealed,
with normal reserved header space, and all code/data/platform derivation checks
remain intact. The prepared app was moved and reverified successfully, including
through the terminal command. It has never been launched.

This is static template evidence only. Its results explicitly retain native,
ordinary-app and sandbox qualification as false, with signing pending. The six
public app entitlements are signing intent. A legitimate identity, per-role
public signing policy, source/license notices, actual signed sandbox/service
execution, the unchanged native full-uBlock proof and cleanup/recovery remain
required. Public tags, updater compatibility and the default browser are unchanged.

## Concrete signing gate

VM `job-956-engine-library-validation` built an owned C app and bundled C library. Both were ad hoc signed with Hardened Runtime, and the app retained exactly the existing six sandbox entitlements. `codesign --verify --deep --strict` passed. Launch with developer variables absent failed before `main` (exit -6): dyld rejected the bundled library because the process and mapped non-platform image had different Team IDs. No library-validation exception, sandbox removal or private entitlement was added.

The available code-signing identity check reports zero valid identities. Apple's [library-validation documentation](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.disable-library-validation) explains the Apple-or-matching-Team requirement. A legitimate suitable signing identity is therefore a native qualification prerequisite for this package under the preserved policy. Static package preparation can continue; it must not be represented as a runnable or publicly qualified engine app.

The current source engine also requires arm64 and macOS 26.5 according to every actual image's minimum-OS metadata. Lowering a plist or binary minimum would not establish compatibility. Preserve the existing macOS 14+/Intel system-WebKit path and retain wider engine portability in the full objective.

## Remaining gates

Integrate the prepared source material and applicable notices into the final candidate, derive the public per-role signing policy, sign with a suitable matching identity, then run the frozen full-uBlock witness in the genuinely sandboxed self-contained app. The complete layout, relative dependency closure and metadata derivation have passed static checks; service execution and effective sandbox permissions remain unproved. Next verify the ordinary optimized entry point and its real manager/install/permission/dashboard/filtering/disable/relaunch/removal behavior after relocation and installation. Keep test-app, ordinary-app, downloadable-package and public-update results separate.

No engine-capability/private-support/public-release claim is widened by this work. Reader, Arc feature parity, live visuals/accessibility, media/fullscreen/PiP, broader extensions/sites and hardware/performance/security checks remain part of the active browser goal. The implementation plan is `docs/superpowers/plans/2026-11-24-embedded-webkit.md`.

## Authenticated source material

The component suite passes90 tests with genuine frozen uBlock archives and no
skips. New source cases cover byte/mode/link changes, missing/duplicate/escaping
members, hardlinks, preserved destinations, export/EOL attributes, ordered
patch application and source reconstruction from a bare Git cache.

The actual source package authenticates all455,345 files/links at WebKit revision
`26695efdefc6076049ec50713a2c4e54b90b4d47`:4,896,167,859 uncompressed regular-file
bytes and a1,905,087,245-byte archive with SHA-256
`14557f9636c3b68978da69d82716cbae34d3b0aad7e5a119ac8f8b7bf0b15ea6`.
The complete original tree, including source comments, is retained. A separate
index preserves281 filename-selected notice candidates unchanged; it can include
test/tool notices and does not classify what is linked or legally applicable.

All18 exact patches, their order, the pinned build workflow and original engine
manifest are supplied. Applying them in an isolated index reproduces the exact
recorded producer diff SHA-256
`206841ff15632f71f2972f8f530500b00de48b1b4adc71c35a6c5a8d799d6be8`.
The original engine and wrapper worktrees remain unchanged.

Two preparation assumptions were corrected without weakening verification:
`git archive` exports can change modes/EOLs or omit source, so the source writer
now streams raw Git blobs; bare Git diff needs explicit pinned attributes to
reproduce the producer's Objective-C hunk headers. Both have regression cases.
This source material is not yet integrated into a signed candidate and makes
no license-compliance, rebuilding, native, sandbox or ordinary-app claim.

## Source-bearing qualification template

The current component suite passes100 checks with genuine vendor archives and
no skips. New cases cover independent source rechecks after moving, tampered
notices with edited receipts, missing/extra/symbolic files, absent/changed actual
frameworks, incomplete source contexts, input-tree output protection and partial
CLI flags. A copied build manifest without the actual framework images was
observed to pass the initial new verifier; the actual three pinned binary
digests are now mandatory. This was verified RED to GREEN and retained as a
focused boundary check.

The complete unsealed frozen-witness app now includes281 notice candidates and
verified source metadata:288 declared additional files total, including its
existing entry, Info, frozen witness and original ZIP/CRX resources. Assembly
reuses the previously verified unsealed entry, with no source recompilation or
code/data changes. The app was moved and reverified independently, including
through `verify-template` with all three source options. Omitting the source
context is rejected. The full companion source archive remains separate from
the app, and its SHA-256 is bound in the app's metadata; no source publication
is claimed. The source factory also completed a fresh actual preparation with
its independent prepublication check.

`sourceNoticesIntegrated` is true for this prepared app. All21 engine images
and the unchanged witness are still statically verified. Native, sandbox and
ordinary-app qualification remain false, and the app has never been launched or
signed. Applicable notice classification, public source distribution, public
per-role signing policy, legitimate signing and native witness/cleanup remain
required.

The pinned WebKit entitlement script gives normal WebContent the public JIT
permission, while development helper signatures also contain permissions that
this candidate forbids. Those input signatures are not copied as policy.
Apple documents [public JIT permission](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.allow-jit)
and distinguishes [spawned-child sandbox inheritance from XPC services](https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/EnablingAppSandbox.html).
A spawned-child inheritance recipe is therefore not proof of a valid policy
for these XPC services. Helper permissions still need actual native evidence.
