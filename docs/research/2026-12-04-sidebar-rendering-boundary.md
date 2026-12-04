# Sidebar rendering boundary investigation

The original failure is ordinary CI47334906365, source
`49c8e0fad508605c6a01c4295b0e56f824b7c5d2`. Both supported OS jobs passed36
of40 assertions. macOS26 fails actual right/bottom document marker alignment
during both transitions. macOS15 also fails hiding right-edge coverage. Every
phase settles correctly; the same live document and dirty input survive.

Archived evidence was downloaded and authenticated on2026-12-04:

| OS | Artifact | ZIP SHA256 | Retained PNGs | Recorded source inputs matched |
| --- | --- | --- | ---: | ---: |
|15|15844267404|62e600e01b1f080c1b6140b075b7a979cf45264b4f1dd3f2895045c1d7b55b47|18|473|
|26|15843145768|d3af1fa1593916dc2ca459210ba9bae3fc2db70f7b88e7a503b619ee4ff5951b|21|473|

Those input maps match Git; the wrapper reports inputs unchanged. This is the
recorded wrapper scope, not a separate worker-wide before/after claim. The
qualified ordinary workflow disables hot geometry sampling, so native-geometry
arrays are empty. They cannot establish a native/compositor causal trace.

Recomputing documented offsets from recorded paint-frame data gives macOS26
right-marker drift up to133.6capture pixels and missing bottom markers during
hiding. Original hiding/showing PNGs and the baseline were directly inspected.
A same-colored page background covers the expanded area while document pixels
remain displaced. Correct background coverage alone is insufficient. BrowserUI
changes both leading padding and titlebar clearance; vertical viewport resizing
is consistent with bottom drift, without proving an exact remote-render cause.

Previous bounded minimal AppKit/WKWebView controls already reproduced width
drift without SwiftUI/BrowserStore (`69eb615a`, CI46980857529): constant-width
translation passed34/34, width-changing cases30/34. The subsequent public AppKit
animator-proxy comparison (`f79490a8`, CI46984274555) was rejected. These use
different curves/workloads and are not production performance baselines.

Current upstream WebKit source was pinned to
[`720e1a7c` WKWebViewMac.mm](https://github.com/WebKit/WebKit/blob/720e1a7c46c59cc7b06e877665fdd27648279bf2/Source/WebKit/UIProcess/API/mac/WKWebViewMac.mm)
and [WebViewImpl.mm](https://github.com/WebKit/WebKit/blob/720e1a7c46c59cc7b06e877665fdd27648279bf2/Source/WebKit/UIProcess/mac/WebViewImpl.mm).
It forwards native resize callbacks into WebKit and uses private presentation
readiness for a native full-window snapshot path. This is source context, not
identity proof for the installed system binary. The experiment uses public
AppKit/Core Animation calls and no private presentation or fake live-resize
notifications. [Apple's callback contract](https://developer.apple.com/documentation/appkit/nsview/viewwillstartliveresize())
describes native live-resize notifications.

One remaining host hypothesis is under test: inherited implicit animation during
the real WebKit child's autoresizing/frame fitting may add a separate mismatch.
The diagnostic control and isolated variants use generated copies of the same
production sources. Only isolated BrowserUI wraps child autoresizing and fitting
in zero-duration/no-implicit AppKit context and disabled Core Animation actions.
The original spring,40 assertions and850ms phases remain. An independently
calibrated160CSS-pixel ruler adds3 checks, rejecting content scaling as alignment.
Every measured frame must retain successfully copied original pixels.

Runtime is guarded to the qualified disposable macOS26 ARM64/Xcode26.5 runner;
other callers have a compile-only path. The guard uses
[GitHub's documented runner variables](https://docs.github.com/en/actions/reference/workflows-and-actions/variables),
actual OS/architecture and selected SDK checks. It prevents accidental host
execution, without claiming a tamperproof security boundary. Core module/dylib
and executable hashes accompany original/generated input and capture receipts.

A run has explicit invalid, pixel-red or pass outcome. Incomplete evidence, bad
prerequisites or inconsistent counts are invalid, not pixel RED. A candidate
pass needs a contemporaneous valid RED control for attribution. No outcome is
yet available. No product Sources/Resources/Info.plist changed, and this
experiment cannot qualify macOS15, hardware, native Chromium/uBlock or a release.

Before dispatch, both complete166-source generated consumers compiled locally
with zero failures and unchanged inputs, including both Core module/library
hashes. No native app executed. Eight classifier/guard/actual-receipt tests
passed after observing the missing classification API, absent Core-product
receipts and unsupported runtime path. One fresh review identified four
material evidence/guard gaps, addressed in one pass. The pixel-copy publication
branch is compile-checked; allocation/lock failure injection has not executed.
Actual all-frame copy/content validation remains part of the native run.
