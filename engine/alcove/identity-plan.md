# Verify engine product identity before opening a profile root

The current preview selects `Alcove Chromium Preview/Chromium` in `ChromiumPreviewConfiguration`. `ChromiumApplicationRuntime.run()` prepares that directory before calling the engine. The retained framework uses the Ardia Safe Storage item. The derived engine uses the Alcove item. Chromium’s guard denies automatic creation of a missing key for an existing recognized profile. If an Alcove key already exists, a browser can reach a foreign profile whose data was encrypted with a different key. The next host must match the selected engine and its storage namespace before touching the new root. [Pinned macOS guard](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/ardiacore/src/ardia/core/ac_safe_storage.mm)

## Public versioned engine query

The staged [identity source patch](patches/pre-start-engine-identity.patch) declares the public Mac C function `int32_t ac_engine_read_identity_v1(void *output, uint32_t output_size)`. It accepts a writable, nonnull buffer of exactly 24 bytes and writes six consecutive native-endian `uint32_t` fields.

| Field | Version 1 value |
| --- | --- |
| `struct_size` | `24` |
| `abi_version` | `1` |
| `product_id` | `0x414C4356` (Alcove) |
| `storage_namespace` | `0x4D4B5331` (Alcove macOS Safe Storage v1) |
| `profile_schema` | `1` |
| `reserved` | `0` |

Status `0` means success, `1` means invalid output or size, and `2` means the Google-branded branch. Every nonzero result leaves the buffer unchanged. The unbranded Keychain defaults and the query use the same low-level header. That derived build rejects runtime mutability of the Keychain namespace. The Google defaults stay in their existing branch. The query performs no UI, profile, Keychain or argv access and uses the existing Mac C export group. [Pinned public service declarations](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/chromium/src/chrome/browser/ardia/public/ac_engine.h)

A real `chrome_framework` build must confirm that the new symbol is exported and that the namespace and identity edits affect the derived macOS engine key. Record the product/namespace/schema identifiers in the new artifact receipt. Archive digests, release signatures and installed bundle validation remain the separate evidence for executable provenance.

## Launch order and directory ownership

1. Classify the process using the existing `EngineLaunchPlan`. Treat the identity check as a browser-process startup gate. Keep the existing helper argv route and avoid new helper profile I/O.
2. In the browser process, resolve the one new public entry point from the already-loaded, verified bundled framework. Check that the address belongs to the expected framework image. Require the exact product, namespace, schema and supported response layout before `EngineApplication.begin`, `EngineDataDirectory.prepare`, UI creation or `ArdiaCoreEngine.run`. Missing or malformed identity, an old Ardia package and a conflicting product/schema all fail without a launch or a directory write. The diagnostic reports the incompatibility without consulting the Keychain.
3. After verification, the opt-in host selects `Alcove Chromium Derived/alcove-safe-storage-v1/Chromium`, with metadata in the separate `Alcove Chromium Derived/Metadata` directory. This keeps the literal `Chromium` leaf required by `EngineDataDirectory` and leaves its owner, (0700), no-follow and ACL checks in place. Keep existing Alcove metadata and the old preview engine root separate. Avoid automatically copying, importing or opening Ardia or earlier preview engine profiles.
4. For ongoing ownership, bind the new root to nonsecret product/namespace/schema metadata. Claim only a newly created or verified empty owned directory and publish the marker exclusively under the verified directory descriptor. A nonempty unmarked directory, foreign schema, symlink, changed directory identity or conflicting marker blocks launch. Failed initialization must remain recoverable without replacing user data. A compatible matching root opens normally after restart and updates.

## Verification before a new package pin

- Compile the pure C ABI implementation and fake launch gate locally with SDK 26.5 if they remain isolated from the Chromium target. Test exact compatible values, missing export, foreign product, wrong namespace/schema, malformed sizes/return status, and helper argv preservation. Assert that directory, UI and engine callbacks have zero invocations for each rejected browser case.
- Build the real framework from the authenticated derived source and verify the export and receipt against that binary. In a qualified disposable signed environment, exercise one new owned browser root, repeated use under the same namespace, and rejection of an old framework or foreign root. Existing test fixtures can cover add-if-absent, races, denial and wrong/missing-key recovery without accessing a live user key. Preserve the signed-runtime and corresponding-source gates before changing the product pins.
- Keep the existing released preview tied to its original eight public inputs until the new framework, header/source receipts and launch gate can ship together.

The identity export is staged as source. The matching host gate is implemented behind the `ALCOVE_DERIVED_ENGINE_IDENTITY` compile flag in [the preview entry point](../../Sources/ChromiumPreview/main.swift), [runtime](../../Sources/Browser/ChromiumApplicationRuntime.swift), [image resolver](../../Sources/Browser/ChromiumDerivedEngineIdentity.swift) and [profile ownership model](../../Sources/BrowserCore/EngineDerivedProfileDirectory.swift). The ordinary retained-engine preview remains the default. Run the isolated model with `bash scripts/build.sh engine-derived-identity-test`; the Chromium policy group also includes it. SDK 26.5 typechecks and isolated models cover source behavior. The rebuilt framework, actual loaded identity query and signed native startup still need qualification.
