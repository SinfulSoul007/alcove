# Chromium preview entry and package route

The [current checkpoint and verification scope](2026-12-06-chromium-preview-checkpoint.md)
track subsequent command and interface work. The older package below is retained
as historical evidence.

That earlier package is retained at the task workspace's
`work/chromium-review-fix-integration/final-package/AlcoveChromiumPreview.app`.
It contains the material review fixes from that earlier stage and is bound to source
`cd1c71694fecf2dbdd84dbba7146738617a8ee75`. This is compile/link/package evidence;
the actual Chromium app remains unexecuted and unsealed.

The Chromium backend now has a dedicated executable entry and an offline app
packaging route. `Sources/ChromiumPreview/main.swift` composes the existing
`ChromiumApplicationRuntime`, real `ChromiumApplicationUIEvents`, and
`ChromiumPrimaryWindows`. The ordinary WebKit entry remains separate.

The preview uses `Application Support/Alcove Chromium Preview/Metadata` for
Alcove metadata and the sibling `Chromium` directory for engine storage. The
preview bundle identifier also gives the existing MetadataKey implementation a
separate service name (`dev.openbrowser.chromium-preview.metadata`, account
`local-v1`). This applies to Alcove metadata. The pinned native engine instead
uses the fixed `Ardia Safe Storage` service and `Ardia` account, independent of
`CFBundleIdentifier`, `CFBundleName` and the user-data directory. Sharing a product
key across normal profiles is expected; this does not create separate Safe
Storage names for different embedding products. Removing vendor Keychain access
groups does not rename that item. Its actual macOS ACL, startup authorization,
access-refusal handling and prompt behavior across restart/update remain runtime
qualification gates. There is no automatic import of public profiles.

The pinned [Safe Storage name patch](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/patches/chromium-safe-storage-name.patch)
and [one-key policy](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/patches/chromium-safe-storage-one-key-for-every-data-dir.patch)
define that engine behavior. The public ArdiaCore SDK exposes no Safe Storage
namespace setter. Alcove-specific native names require a reviewed engine-source
change and rebuilt authenticated engine artifact, preserving the no-silent-reset
policy and updating its recovery text. No vendor binary or existing key has been
changed by this source assessment.
EngineLaunchPlan still owns process-role classification and argv handling;
helpers retain their engine arguments and do not construct the UI.

`ChromiumPreviewServices` supplies the remaining delegate callbacks. Existing
UIEvents continues to own permission/install consent and extension popup and
shortcut routing. Open device choosers and cast dialogs are cancelled/closed
through their actual SDK IDs after native callback delivery, with visible
unsupported-state messages. Extension side panels are reported unavailable;
the public SDK exposes no side-panel cancellation method, and the host opens no
panel. The supplied-profile native-window adoption path now composes Alcove’s
host with the existing page and exact profile ownership. Unsupported cases can
still use Chromium’s supplied-profile window fallback: returning nil requests
that fallback rather than denying creation. Actual engine-created window
behavior remains part of native runtime qualification.

## Reproduce without launching

From a fresh clone on an ARM64 Mac with a matching Swift compiler/macOS SDK:

```sh
python3 scripts/fetch-chromium-preview-inputs.py
python3 scripts/prepare-chromium-preview.py \
  --engine-inputs .build/chromium-preview-inputs
```

The committed public-input manifest records the immutable release/source URLs,
exact sizes and digests for all eight prerequisites. The bootstrap cross-checks
those entries against the builder's pins, bounds downloads, rejects corrupt
cache entries and publishes only fully verified files. It runs no upstream
code and needs no account, credentials or private workspace. Cold-cache input
downloads total about 111 MB. Existing authenticated caches remain usable via
`--destination` and `--engine-inputs`; `--verify-only` performs no network or
writes.

Signing-role provenance is independently reproducible from public pinned
`embed.sh`, upstream Info.plist and GPU/renderer entitlement data. These source
files are downloaded as data and never executed or applied. No private signing
manifest must be committed. Commit the bootstrap, manifest and builder together;
vendor archives remain fetched/cache inputs, outside Git.

The fresh output directory defaults to `.build/chromium-preview`; `--output`
selects a different fresh directory. The builder authenticates the complete
archive, public header, corresponding-source archive, upstream notice and
reviewed signing-role policies. It runs no upstream scripts or downloads.

BrowserCore is linked into the owner executable. All browser sources except
the ordinary WebKit main are compiled together with the preview main and linked
against the actual pinned Chromium framework. The package contains all 531
framework members, including eight helper apps and the original resources and
internal links. Every vendor byte and signature is preserved. Notices and the
corresponding-source archive accompany the staged app.

The receipt records compiler commands/exits, source/header/module hashes,
bundle-relative engine linkage, complete vendor inventory, native image signing
roles and strict-signature inspection. Changed compiler inputs or source-list
membership reject the build receipt. No app, browser, engine or model is run by
this command.
The experimental iteration defaults to `-Onone -whole-module-optimization`;
`--optimize` selects `-O`. The receipt explicitly records the build as
unqualified for performance and release.

## Earlier compiled package and qualified checks

At that earlier source, both compiler/link commands exited 0 with empty logs. Independent
binding matched all 285 frozen inputs and the complete membership of 259 Swift
files to source `cd1c71694fecf2dbdd84dbba7146738617a8ee75`. The package preserves
all 531 original framework members and the inventory for 16 native images.
Its owner SHA256 is
`64ed65e9591df88c72ff78c36fed64b928a82461a8bba39ae59864592821844f`.
The local `receipt.json`, neighboring `delivery-check.json`,
`final-source-git-binding.json` and `parent-independent-binding.json` retain
the exact build/source linkage. The owner hash was independently rechecked
against the actual executable.

[Qualified CI run 47579189399](https://github.com/SinfulSoul007/alcove/actions/runs/47579189399)
finished with all seven jobs successful. Its authenticated results are:

| Verification | Result |
| --- | --- |
| Native URL navigation controller | 48 checks, 0 failures |
| Incoming-link controller | 7 checks, 0 failures |
| Native extension installation controls | 15 checks, 0 failures |
| Native extension manager | 36 checks, 0 failures |
| Stored-page/application integration | 361 checks, 0 failures |
| Four Foundation policy modes | 65 assertions, 0 failures |
| BrowserCore XCTest | 16 tests, 0 failures |
| Required Linux packaging/bootstrap | 11 tests, 0 failures |

The Foundation modes cover configuration 15, updater 5, installation 30 and
initial navigation 15. Repeated policy jobs are not additional coverage, and no
cumulative unique-coverage total is asserted. All five native fixtures matched
source `cd1c71694fecf2dbdd84dbba7146738617a8ee75` and all 841 tracked inputs
before and after execution. Their external boundaries are controlled; the
vendor Chromium engine is absent from these runs.

The incoming artifact 15956994811 was authenticated with ZIP SHA256
`488cefc50f15db1b71f04ca62b08013612b3b4bece1a24002587b571e468723f`;
URL navigation artifact 15956929176 has ZIP SHA256
`ea9037b240bf1955527f3888f2753db19fe69c169da7dc9ca1c6eb2d46436e4a`.
These fixture, source and packaging results do not close the remaining engine
runtime, original-uBlock, signing or release gates below.

Strict bundle verification still exits 1/unsealed as expected. The build uses
`-Onone`, and no signatures, runtime protections or vendor bytes were changed.
No Chromium executable was launched.

## Earlier verification checkpoints

The initial four Python checks exercise real temporary tar archives and files. They
cover unchanged bytes/modes/internal links, traversal and escaping-link
rejection, duplicate entries and non-directory parents, existing-destination
protection, and equal-size input tampering. They first failed because the
builder implementation was absent and then passed with the implementation.
Actual safe extraction was also exercised against the complete authenticated
engine: all 531 members and the original image digest matched.

Fifteen Foundation-only configuration checks passed for isolated metadata and
engine directories, bounded HTTP(S) argument routing, rejection of engine
switches/other schemes, and exact cancellation ID parsing including malformed
IDs. Empty implementation bodies produced a real behavior RED with 14 failures
in 15 assertions (exit1). Fresh implementation from those assertions produced
15 passes (exit0); the earlier bodies were not restored/copied. Native
application and service behavior is compile/link-only evidence on the host.

The selected host SDK27.0 is incompatible with its Swift6.3.3 compiler. Explicit
SDK26.5 selection is required in this environment: append
`--sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk` to its build
command. Other contributors may omit the option when xcrun selects a matching
installed compiler/SDK.

Bootstrap verification used four real local-HTTP tests. Empty implementation
bodies produced six behavioral assertion failures; the implementation passed
all four tests. Actual download verification fetched/authenticated the six
small immutable public metadata inputs (32,167 bytes) and reauthenticated both
retained archive inputs without downloading their bodies again. This leaves
the frozen checkpoint source, app and receipts unchanged.

The first optimized mutable-worktree preflight was rejected by Swift because
`BrowserNativeExtensionManager.swift` changed during compilation. It produced
no accepted build receipt. A subsequent source snapshot copied 276 required
files with matching before/after hashes, then built from those immutable bytes.
That checkpoint package completed both compiler/link commands with exit0 and
empty compiler logs. It contains 191 consumer sources, the actual preview
services/configuration and linked Chromium engine, all 531 unchanged framework
members, and 16 native images covered by the signing-role inventory. BrowserCore
is statically linked into the owner.

The retained checkpoint lives under the task workspace's
`work/chromium-preview-delivery-checkpoint`, with `receipt.json` and
`delivery-check.json`. It is an unoptimized source/packaging checkpoint,
predating final native URL persistence and initial profile-readiness work;
it must not be represented as that work's GREEN result or runtime evidence.

The earlier package from frozen source is retained separately at
`work/chromium-preview-delivery-final-20261205/AlcoveChromiumPreview.app`.
Both compiler/link commands exited 0 with empty logs. Its 278 frozen source/resource
inputs still matched the working checkout after compilation; independent
verification also matched every original framework member and the signing
inventory for all 16 native images. Demangled owner symbols include final pending native URL
navigation and actual local extension installation, and the real SDK
`loadURL:userInitiated:` selector is linked. The original checkpoint is retained
unchanged. These are compile/link/package results; qualified behavior checks
and actual engine runtime evidence remain separate.

That earlier owner's SHA256 is
`99ac9247f52675c47fa3c7e9b037beea4cc60a50c97a22b3f64f45e6fb70d060`.
Its `receipt.json`, independent `delivery-check.json`, and the neighboring
`chromium-preview-delivery-final-source-20261205/source-snapshot.json` retain
the exact source, output, dependency, role and signature evidence. Strict
bundle verification still exits 1/unsealed as expected; no signature was
changed and no Chromium executable was launched.

## Material review fixes

The updater regression produced four real failures in five Foundation checks:
a supposedly disabled preview fetched the WebKit catalog and offered its
installer. The disabled controller now makes no request and publishes no offer,
installer or check result; all five checks pass. The existing Foundation update
suite also passes, including its unchanged WebKit signature/trust checks.
Native application construction now disables update eligibility and its timer,
manual/automatic checks, menu action and download panel for Chromium. About
identifies the experimental Chromium preview accurately.

Three Python security regressions reproduced the reviewed failures: replacing
the cache archive after validation escaped the staging directory, and receipt
symlink/hardlink targets were overwritten. Extraction now authenticates a
bounded anonymous private copy and uses the same held descriptor for validation
and approved name/type/size extraction. Receipt publication uses a fresh file
in the cache directory and atomic replacement. All eleven packaging/bootstrap
checks pass on the host. The actual pinned framework also passed full private-
descriptor extraction, preserving all 531 members and its original image hash.

The incoming-link controller fixture runs only in qualified disposable native
CI. Its controlled boundary supplies windows/pages while production
AppDelegate, owner, routing, persistence and startup queue execute normally.
Its qualified RED had four failures in seven checks: the fresh default target
and native load, unsupported saved Quick routing, and queued-link drain. The
three controls passed. The unchanged fixture then passed all seven checks at
the source/package revision above. Chromium's implicit external default now
uses a normal Space, explicit named Space/profile rules keep their existing
durable transaction, and unsupported saved Quick destinations fail visibly
before creating any record. LaunchServices and deferred CLI URLs share the
same receiver and existing metadata-startup queue.

The first required Linux run exposed a synthetic test tar's Darwin-specific
symlink mode. Only that fixture now selects the local platform's symlink mode;
regular-file permissions, production extraction and vendor pins remain
unchanged. The required Linux suite subsequently passed all eleven tests.

## Remaining runtime and release gates

The generated bundle is intentionally unsealed. Strict-signature verification
is expected to fail and is retained in the receipt. Legitimate matching-Team
signing/sealing for owner, framework and helper roles remains deferred. The
Chromium owner sandbox policy still needs runtime qualification; this work
applies no policy or signing changes and adds no sandbox, library-validation
or hardened-runtime exception.

The actual Chromium preview has not been executed: the official disposable Mac
tools currently report no guest display. The host has performed only
Foundation checks, filesystem checks, native compilation/linking and read-only
binary/signature inspection. Website rendering, device/cast/side-panel UX,
custom engine-window adoption, Chrome Web Store and original uBlock behavior,
performance and complete browser parity remain unqualified. The staged preview
is neither a public release nor a distributable signed browser.
