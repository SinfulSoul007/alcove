# Chromium preview packaging checks

Run the filesystem-only checks from the repository root:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 diagnostics/chromium-delivery/checks.py
PYTHONDONTWRITEBYTECODE=1 python3 diagnostics/chromium-delivery/fetch_checks.py
```

The checks exercise real tar archives and temporary directories. They reject
path traversal, escaping links, duplicate entries, writes through non-directory
parents, input tampering and overwriting an existing destination. A valid copy
retains original engine bytes, executable modes and internal symlinks.

The separate configuration checks execute Foundation-only code, with no browser
or engine loading:

```sh
xcrun swiftc -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
  -target arm64-apple-macosx14.0 -parse-as-library -warnings-as-errors \
  -module-cache-path /private/tmp/alcove-preview-configuration-cache \
  Sources/Browser/ChromiumPreviewConfiguration.swift \
  diagnostics/chromium-delivery/PreviewConfigurationChecks.swift \
  -o /private/tmp/alcove-preview-configuration-checks
/private/tmp/alcove-preview-configuration-checks
```

The configuration behavior RED had 14 failures in 15 assertions with empty
implementation bodies. Fresh implementation then passed all 15. These checks
cover preview directory separation, bounded web argument routing, and original
native dialog IDs; they do not execute the native delegate/application code.

From a fresh clone on an ARM64 Mac with a matching Swift compiler/macOS SDK,
fetch the fixed public inputs and build the complete native Chromium preview:

```sh
python3 scripts/fetch-chromium-preview-inputs.py
python3 scripts/prepare-chromium-preview.py \
  --engine-inputs .build/chromium-preview-inputs
```

The fetcher obtains eight public files listed with exact URLs, sizes and SHA256
digests in `scripts/chromium-preview-inputs.json`. It reuses only valid cached
files, rejects corrupt existing files, bounds each response, and publishes only
fully authenticated bytes. Total cold-cache downloads are about 111 MB. No
account, credentials, private workspace, upstream script execution or signing
identity is needed to obtain these build inputs. `--verify-only --destination
/absolute/cache` authenticates a populated cache without network or writes.

All reviewed signing-role provenance is public: pinned `embed.sh`, upstream
Info.plist and GPU/renderer entitlement files are fetched as data. The committed
builder derives and verifies the role inventory; no private signing manifest
is required. These policies are not applied by the build.

Use `--destination /absolute/cache` for another input cache and pass that path
to the builder's `--engine-inputs`. If necessary, select an installed matching
SDK explicitly, for example `--sdk
/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk` in this workspace.

The default destination is `.build/chromium-preview`, which must not already
exist. Use `--output /absolute/fresh/directory` for another build. Input archives,
public header, notice and upstream role policies must match the script's pins;
the build script performs no download and runs no upstream build scripts.

The output contains `AlcoveChromiumPreview.app`, compiler logs, a source/engine
hash receipt and an inventory of every native image's signing role. BrowserCore
is linked into the owner executable. The complete original framework and all
its helpers/resources are staged without changing vendor bytes or signatures.
The existing WebKit `main.swift` is excluded in favor of the Chromium preview
entry. Production build and release commands are separate.
The iteration build defaults to `-Onone -whole-module-optimization`; add
`--optimize` for `-O`. No performance or release qualification is implied.

An expected strict-signature failure is recorded in `receipt.json`: the bundle
is unsealed, its owner sandbox compatibility is unqualified, and legitimate
matching-Team signing remains deferred. Do not treat the staged app as a
runtime-tested or distributable browser. No library-validation, sandbox or
hardened-runtime exception is added or applied by this route.

Bootstrap tests use a tiny local HTTP server. Their stub behavior RED had six
assertion failures across four tests; implementation passed all four. The
sandbox here required a narrowly approved loopback test execution. Six real
immutable upstream metadata files (32,167 bytes total) were downloaded and
authenticated separately; both archive bodies were reused from the existing
verified cache rather than downloaded again.
