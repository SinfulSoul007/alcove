# Chromium preview packaging checks

Run the filesystem-only checks from the repository root:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 diagnostics/chromium-delivery/checks.py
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

Build the complete native Chromium preview using the retained authenticated
engine inputs; this command compiles and packages but never launches or signs:

```sh
python3 scripts/prepare-chromium-preview.py \
  --engine-inputs /absolute/path/to/work/chromium-engine-spike \
  --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
```

The default destination is `.build/chromium-preview`, which must not already
exist. Use `--output /absolute/fresh/directory` for another build. Input archives,
public header, notice and upstream role policies must match the script's pins;
the script performs no download and runs no retained upstream build scripts.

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
