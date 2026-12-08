# Alcove Chromium engine source patches

These source deltas target Ardia `4a1798f6c0b6fed46834c88ca51e9c8c278074c2` with Chromium `158.0.8127.88`. The public WebKit preview and the current eight pinned Chromium preview inputs stay unchanged.

| Patch | Change |
| --- | --- |
| [Alcove Safe Storage](patches/alcove-safe-storage-namespace.patch) | Give Alcove’s macOS engine the `Alcove Safe Storage` service and `Alcove` account. Keep the protected Keychain lookup, no-reset behavior, one-key provider and tracked-preference policy. Match the recovery text to the new item. |
| [Extension grant eligibility](patches/extension-grant-eligibility.patch) | Export Chromium’s file URL and private-access eligibility as `fileAccessAvailable` and `incognitoAccessAvailable`. The existing active-state fields and configure behavior stay in place. |
| [Pre-start engine identity](patches/pre-start-engine-identity.patch) | Add the public macOS C query `ac_engine_read_identity_v1` and derive its product and storage constants from the same build header as the Keychain namespace. The query uses compile-time data and can run before browser startup. |

Eligibility describes Chromium’s applicable controls. Future grant UI must still require user consent, current modifiable policy and exact profile authority. The current app continues to support its existing behavior until a matching engine and decoder are available. [Pinned Ardia catalogue](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/chromium/src/chrome/browser/ardia/ac_extensions.cc) · [Chromium eligibility calculation](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.88/chrome/browser/extensions/api/developer_private/extension_info_generator.cc#708)

## Verify source

Run from the repository root with Git and Python 3.9 or newer on macOS or Linux. A local source tree uses offline reads.

```sh
python3 scripts/check-engine-source.py --source-tree /path/to/pinned/ardia
```

The explicit fetch mode reads the 19 exact public Git blobs. This mode honors configured anonymous proxies, rejects redirects, and bounds each response and the overall fetch. It sends no account credentials or authorization headers.

```sh
python3 scripts/check-engine-source.py --fetch
```

Either mode accepts `--engine-inputs /path/to/current/preview-inputs-cache` to verify all eight already-downloaded preview files. Without that flag, the committed preview manifest’s locked SHA-256 is still checked.

The verifier checks source sizes, Git blob SHA-1 and SHA-256, then copies the authenticated inputs into a temporary tree. It checks and applies the three patches, checks their reviewed postimages and source contracts, and reverses them exactly. The source tree and preview cache are read-only. Use a `TMPDIR` outside the repository and the supplied source/cache directories. [Source and patch lock](source-lock.json) · [Current preview input manifest](../../scripts/chromium-preview-inputs.json)

To run the verifier’s input boundary regressions offline:

```sh
python3 diagnostics/chromium-delivery/engine_source_checks.py
```

These checks establish source reproducibility. Chromium C++ compilation, macOS Keychain behavior, extension grants and release runtime qualification require separate evidence.

## Build and launch boundary

A new framework requires the full pinned Chromium tree and synced dependencies, the pinned Helium and Helium macOS overlays, Chromium’s build tools and PGO data, and the approved macOS compiler/SDK and Metal toolchain. The upstream source bundle accompanying the public framework contains the corresponding Helium source archives and points to the full Chromium source. Preparing a consumer against the existing SDK cannot build the modified engine. [Pinned Ardia build guide](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/docs/engine-build.md) · [Corresponding source bundle](https://github.com/ardia-browser/ardia/releases/download/engine-659b17962c65/ArdiaCore-659b17962c65-source.tar.xz)

For a future build, apply these deltas in an isolated derived checkout, reproduce the post-Helium base, apply and check the ordered source series, generate the release GN configuration and build `chrome_framework`. The pinned `scripts/agent/engine-build` is the incremental entry point after preparing the tree. Record the derived engine key, framework and matching SDK/source digests separately from the current preview inputs. [Pinned build entry point](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/scripts/agent/engine-build)

Use a fresh Alcove-only engine profile root and verify the engine product and storage namespace before opening that root. The new Keychain item cannot decrypt older Ardia data. Preserve older engine roots and the separate Alcove metadata store. The [pre-profile identity plan](identity-plan.md) covers old-framework rejection, the new storage boundary and rollback. A real framework build and export verification, matching host integration, and native qualification are prerequisites for a new shipping pin.

## Verify a derived artifact

The separate `scripts/verify-derived-chromium-inputs.py` checks a reviewed full-build bundle without changing the retained preview inputs. Supply a manifest and its independently recorded SHA-256 after authenticating the original hosted artifact and source inputs:

```sh
python3 scripts/verify-derived-chromium-inputs.py \
  --derived-inputs /path/to/authenticated/bundle \
  --approval-manifest /path/to/reviewed-inputs.json \
  --approval-sha256 REVIEWED_MANIFEST_SHA256 \
  --inspect-macho
```

The verifier copies bounded authenticated files into an owned temporary directory, joins the successful build receipt to its source lock, headers and corresponding source, and checks the framework inventory and helper layout. The optional macOS inspection checks ARM64 images, the framework install name and concrete host service exports. It runs no engine, signing command or app build. Without `--inspect-macho`, its report explicitly leaves native image inspection open. No derived input manifest or shipping pin is published before a successful full build is authenticated.

The explicit app packager consumes the same authenticated bundle and records the exact app source commit:

```sh
python3 scripts/prepare-derived-chromium-preview.py \
  --derived-inputs /path/to/authenticated/bundle \
  --approval-manifest /path/to/reviewed-inputs.json \
  --approval-sha256 REVIEWED_MANIFEST_SHA256 \
  --app-source-commit REVIEWED_APP_COMMIT \
  --sdk /path/to/MacOSX26.5.sdk \
  --output /path/to/fresh/derived-build
```

It snapshots Git blobs, keeps verified engine inputs alive through compilation, and checks the linked owner imports against actual framework exports. The output is an unsealed `Alcove Chromium Derived` development app and a build receipt. Runtime, signature, installed distribution and update qualification remain separate gates. The retained preview builder and its eight input pins stay unchanged.

## Source and support

Alcove maintains this verifier and these derived changes. The verifier and this documentation are covered by the repository’s [MIT license](../../LICENSE). The patch contexts retain upstream attribution. Keep Ardia’s license and notices, Chromium’s license and component notices, and the matching Helium source and notices in any derived engine distribution. [Ardia license](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/LICENSE) · [Ardia notice](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/NOTICE) · [Chromium license](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.88/LICENSE)
