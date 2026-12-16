# Sidebar single-frame compositor experiment

The full browser goal stays active. This component tests one rendering hypothesis;
it does not change BrowserUI, qualify Chromium, or publish an app.

Keep the original live WKWebView mounted. Capture one old rendered frame, change
the live viewport to its final size once, and animate an owned clipping rectangle
and old-image opacity. Both old and final page coordinates remain fixed in window
space. Never scale the image to disguise an incorrect viewport. Compare against
the existing per-tick control using the same literal coverage/marker/ruler checks.

Capture preparation has a 50ms deadline; animation is 0.28s linear. At most one
physical capture is outstanding, even after logical cancellation or timeout.
Images are memory-only, bounded to 8,000,000 full-window pixels. Late, unsupported,
failed, busy or reduced-motion paths settle immediately and are explicitly
nonanimated. They cannot qualify the animated experiment.

Revoke the previous logical generation before equality or validation. Tickets
are instance-bound. A duplicate/foreign completion must not release a newer
physical request. Window/document/profile/mount/frame/scale changes, real input,
hide/resign/sheets and teardown revoke pending work and release the image.
Returning to an old context never revives it. Input handling forwards the original
event once, without synthesizing or retargeting a page click. Overlay is neither
hit-testable nor exposed as another accessibility element.

Use only public APIs and exact current-process own-window capture. No TCC request,
no enumeration of other applications, no engine/security/signing changes. Host
is Foundation execution / native compile only. Native execution requires the
existing qualified disposable GitHub macOS26 ARM64/Xcode26.5/SDK26.5 guard before
AppKit allocation. Preserve every measured compositor frame and its presentation
time; authenticate source/binary/images. All actual paint predicates keep their
existing two-pixel tolerance. An invalid capture or nonanimated fallback is not
a measured success. A valid pixel failure remains a useful negative result.

A successful standalone experiment is only a prerequisite for production:
actual BrowserUI integration must separately cover owner/mount generations,
private windows, Reader/split/Peek/fullscreen, resizing and real input.
