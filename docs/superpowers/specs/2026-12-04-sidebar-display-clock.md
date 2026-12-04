# Sidebar display-clock investigation

Continue the complete Arc-style browser goal, including smooth resizing and live
page fidelity. Prior turn made progress: native adoption64408a5 is pushed, clean,
CI47420033506 all9passed1882/0 plus VM303/0 and real consumercompile3x0. Evidence
is archived in ROOT/work/native-tab-adoption-audit. Full goal remains active.

## Evidence and decision

Production sidebar motion49c8e0f remains pixel RED. Minimal public WKWebView
width-changing controls69eb615 reproduce the defect without SwiftUI/BrowserStore.
The AppKit animator comparisonf79490a8 and inherited-host transaction77f26ff were
rejected. Those controls do not establish a synchronized display-clock result.

New primary reference: VictorKildahl/cra284aa991b983959672b23d59286a50f16a446f79,
Sources/Cra/UI/ShellView.swift1422..1524 uses NSView.displayLink and
CADisplayLink.targetTimestamp to assign actual page/card frames per display frame.
Its layer-frame readout is not actual document-pixel proof. Inspecting it provides
a concrete timing hypothesis, not evidence that it repairs Alcove or WKWebView.

Compare the existing0.28s linear per-tick NSAnimation driver to a display-clock
driver across coupled, translation and resize axes. Keep the actual fresh
nonpersistent WKWebView, dirty document, fixed CSS markers and independently
calibrated160CSSpx ruler, all37 existing assertions, strict2capture-pixel every-frame
predicates, original copied PNG per recorded frame and >=3 intermediate positions.
Add2 checks that the selected driver supplies >=3 actual updates per transition,
finishes on its selected clock (no fallback), and records0.279..0.35s terminal timing;
39 total. Display-clock updates use targetTimestamp, clamp the same linear travel,
and have a generation-bound terminal fallback if the window loses its display.

Only a fully aligned display candidate with a contemporaneous valid pixel-RED
control supports the next production integration step. Native/pixel failures,
timeouts, missing buffers, wrong source/runtime/curve/driver or incomplete evidence
are distinct outcomes. A valid measurement is not a repaired browser. No capture
scaling, marker hiding, endpoint-only verdict, screenshot-substituted page, fake
live-resize callback or private AppKit/WebKit API is allowed.

## Boundaries and alternatives

An unchanged retest or another implicit/background/snap variation is unsupported
by prior results. The new experiment changes only the timing clock. If it remains
RED, preserve the evidence and stop treating native-layer geometry as document
paint proof. Actual Chromium qualification remains an independent route.

Cra's bridge exposes main-frame handoff and more services, but changing engines
would require a new adapter/profile/package audit; its ad-hoc build path omits
Hardened Runtime. No engine/signing change follows from reading that reference.
No upstream code is copied into shipping product; reference snippets are read-only
under ROOT/work/browser-ui-references/cra-284aa991 with blob/SHA256 receipts.

No host GUI/app/vendor-engine execution. Compile-only is allowed on the host.
Runtime requires disposable GitHub-hosted macOS26 ARM64 with Xcode26.5/SDK26.5,
checked before signing/launch and again before native AppKit allocation. This is
an accidental-execution guard, not a hostile-user security boundary. Capture only
the new QA process/window; no permission requests. Code remains macOS14-compatible
where public displayLink is available, while capture requires the qualified OS.

Keep public mainWK and production CI unchanged at finalization. No full browser,
Safari performance, real engine, public DMG or release-readiness claim follows.
The user opted out of repeated design/approval questions; implementation choices
here are the agent's call within the authorized continuous browser work.

One-to-one retained-image/frame inventory matching includes phase and presentation
time, with actual captures in all three phases. Direct native entry queries actual
xcrun SDK and xcodebuild version; an inherited SDK stamp cannot qualify it.
