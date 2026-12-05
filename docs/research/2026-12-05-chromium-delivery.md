# Chromium preview entry and package route

The Chromium backend now has a dedicated executable entry and an offline app
packaging route. `Sources/ChromiumPreview/main.swift` composes the existing
`ChromiumApplicationRuntime`, real `ChromiumApplicationUIEvents`, and
`ChromiumPrimaryWindows`. The ordinary WebKit entry remains separate.

The preview uses `Application Support/Alcove Chromium Preview/Metadata` for
Alcove metadata and the sibling `Chromium` directory for engine storage. The
preview bundle identifier also gives the existing MetadataKey implementation a
separate Keychain namespace. There is no automatic import of public profiles.
EngineLaunchPlan still owns process-role classification and argv handling;
helpers retain their engine arguments and do not construct the UI.

`ChromiumPreviewServices` supplies the remaining delegate callbacks. Existing
UIEvents continues to own permission/install consent and extension popup and
shortcut routing. Open device choosers and cast dialogs are cancelled/closed
through their actual SDK IDs after native callback delivery, with visible
unsupported-state messages. Extension side panels are reported unavailable;
the public SDK exposes no side-panel cancellation method, and the host opens no
panel. Engine-created windows intentionally retain Chromium's own supplied-
profile window fallback. A nil return requests that fallback; it does not deny
window creation. Those windows do not yet have Alcove's custom interface.

## Reproduce without launching

From the repository root, with the retained pinned engine inputs available:

```sh
python3 scripts/prepare-chromium-preview.py \
  --engine-inputs /absolute/path/to/work/chromium-engine-spike \
  --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
```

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

## Verification scope

The four Python checks exercise real temporary tar archives and files. They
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
SDK26.5 selection is required in this environment and is used in the command
above.

## Remaining runtime and release gates

The generated bundle is intentionally unsealed. Strict-signature verification
is expected to fail and is retained in the receipt. Legitimate matching-Team
signing/sealing for owner, framework and helper roles remains deferred. The
Chromium owner sandbox policy still needs runtime qualification; this work
applies no policy or signing changes and adds no sandbox, library-validation
or hardened-runtime exception.

Native runtime verification remains unavailable: the official disposable Mac
tools currently report no guest display. The host has performed only
Foundation checks, filesystem checks, native compilation/linking and read-only
binary/signature inspection. Website rendering, device/cast/side-panel UX,
custom engine-window adoption, Chrome Web Store and original uBlock behavior,
performance and complete browser parity remain unqualified. The staged preview
is neither a public release nor a distributable signed browser.
