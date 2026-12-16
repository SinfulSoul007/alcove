# Rendered browser frames — software snapshot approach stopped

Status: source finding changes the implementation direction. The previous
whole-frame software-snapshot prototype is **ineligible for general BrowserUI
integration**, independently of its timing/endpoint failures. Its historical
native results remain unchanged. No new app or DMG was produced.

## Upstream WebKit limit

The macOS branch of [WKWebView's snapshot implementation](https://github.com/WebKit/WebKit/blob/2f9d4cb5688a1b1be273caff6eba7e33b0cae2db/Source/WebKit/UIProcess/API/Cocoa/WKWebView.mm#L1693)
uses a software snapshot, excludes accelerated elements such as video/WebGL,
and does not consult `afterScreenUpdates` on that path. The analogous comment
and code are also present in the already fetched earlier pin
[26695ef](https://github.com/WebKit/WebKit/blob/26695efdefc6076049ec50713a2c4e54b90b4d47/Source/WebKit/UIProcess/API/Cocoa/WKWebView.mm#L1594).
Apple describes [afterScreenUpdates](https://developer.apple.com/documentation/webkit/wksnapshotconfiguration/afterscreenupdates)
as including recent changes in the snapshot; that description does not turn
its callback into an acknowledgement of window-server presentation.

The exact relationship between those source pins and the tested system
WebKit21624.5.1.11.3 has not been established. This is source-supported capability
risk, not a newly executed accelerated-content test on that binary. Combined
with the actual failed full-frame prototype, it rules out promoting that
prototype as Alcove's general browsing surface. Fixing its endpoint timing alone
would not establish content fidelity. The timing-only draft prepared this turn
was compiled but not run; its uncommitted changes were restored after this finding.

## Pinned Chromium contract

The [Ardia header](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/ardiacore/src/ardia/core/public/ArdiaCore.h)
exposes `ArdiaCoreTab.copyPicture`, but no frame-presentation acknowledgement.
Its [native implementation](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/ardiacore/src/ardia/core/ardiacore_tab_media.mm#L135)
uses `RenderWidgetHostView::CopyFromSurface`, returns a CGImage, and posts the
completion to the UI thread. A surface copy is a more relevant measurement path
for the native Chromium backend. It remains a copy, not proof of presentation
or complete/protected video support.

Upstream's [draw wait helper](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/packages/ardiacore/ios/ArdiaPageDrawWait.mm)
checks native size against JavaScript viewport dimensions after two animation
frames, with a400ms timeout. That verifies layout progress, not presentation;
it cannot be adopted as evidence for Alcove's existing350ms completion gate.
The desktop source also has a surface-generation synchronizer model; no matching
export in the pinned macOS public bridge was found. The model is not evidence
of a usable SDK acknowledgement.

Eight fetched resize-related source files match their exact blobs in the full
pinned vendor tree, including media implementation blob
`da560da3a567105ba1e09fc6e9ec96d524896c22` and header blob
`c203b00162721c7f260c3dec0abf3411beb20338`.

## Concrete work and verification

`diagnostics/native-surface-frame/NativeSurfaceCapture.swift` implements a
throwaway ownership-checked adapter for the real surface-copy API. It checks
current scope/epoch, exact tab/profile/window/private ownership, mounted view,
parent/native geometry, scale, visibility and device-pixel dimensions. It reuses
the8MP bound and one-physical-request gate. Only the actual callback can release
that lease. A MainActor-owned pending object retains the image across the actor
hop, uses weak native references and consumes the result once. No shared provider
state writes follow external completion.

The first compile correctly rejected nonisolated native-object captures. After
fixing that boundary, both the ordinary compile/link and **Swift6 complete
concurrency checking with warnings as errors** exit0 against the authenticated
ARM64 Chromium158.0.8127.88 image. The public header exactly matches its pinned
Git blob; engine bytes match the earlier authenticated compile receipt; all
recorded inputs remain unchanged. The linked dependency names the selected
framework version. Compile helper receipts explicitly record no engine/native
GUI execution, no vendor signature changes and no production qualification.

There is no consumer Sources/Resources/scripts/vendor/Package/Info change from
797a392. Normal CI remains byte-identical to fe30315. No CI experiment was
launched this turn; the new adapter has not captured a runtime image.

Next work must use actual native rendered surfaces and preserve accelerated
content, real input, ownership/privacy and every original boundary/time gate.
A legitimate normally signed custom host remains required for Chromium runtime
qualification. The user's preview-first deferral remains in force; no signing
exception or bypass was introduced. Do not resume attempts to qualify the
software-snapshot prototype merely by adding waits, warming away staging cost,
extending deadlines or weakening visual predicates. The full browser goal is
still active and unmet.
