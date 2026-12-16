# Sidebar display timing and current native-browser references

The previous unit completed native tab adoption at64408a5; the full browser goal
remains active. The sidebar's existing live-document pixel release gate is open.
The host transaction/animator/per-tick results are retained in the previous audit;
no unchanged passing result or layer-frame report is treated as actual paint proof.

## Source inspected

[Cra284aa991](https://github.com/VictorKildahl/cra/tree/284aa991b983959672b23d59286a50f16a446f79)
uses native Swift/AppKit plus its own Chromium-framework bridge.
Its [ShellView](https://github.com/VictorKildahl/cra/blob/284aa991b983959672b23d59286a50f16a446f79/Sources/Cra/UI/ShellView.swift#L1422)
updates real page/card frames from NSView.displayLink and targetTimestamp during
sidebar motion. Its local readout samples native layer geometry; that does not
establish that our strict actual document-pixel oracle passes. This is a concrete
clock hypothesis to test, not a repaired Alcove sidebar or performance result.

The same revision's
[bridge header](https://github.com/VictorKildahl/cra/blob/284aa991b983959672b23d59286a50f16a446f79/Sources/CraCEF/include/CraCEF.h#L256)
provides a synchronous main-frame navigation handoff before requests, including
redirects and method. It is not an asynchronous resumable navigation decision and
must not be described as covering Alcove's complete warning/bypass policy.
Its broader service API is a future engine reference, not an engine replacement.
The [build script](https://github.com/VictorKildahl/cra/blob/284aa991b983959672b23d59286a50f16a446f79/scripts/build.sh#L223)
omits Hardened Runtime on its ad-hoc path. That path is not adopted for Alcove.
The source also includes private AppKit hooks, so wholesale UI reuse is unsuitable.
Read-only reference files have Git-blob and SHA256 receipts outside the product.

[Open Arc](https://github.com/St0neWan9/open-arc-browser) is another independent
native Swift/Chromium browser. Its published limitations include Safe Browsing,
DRM and several Arc services. A similar interface and an extension claim do not
prove our complete compatibility/security/runtime requirements.

## Measured comparison

The new diagnostic preserves the pinned minimal WK fixture's37 checks and adds
two selected-driver update checks. It compares per-tick and display-clock updates
under identical0.28s linear travel across coupled/translation/resize axes. A
revocable clock ticket protects cancelled/replaced/offscreen completion. Ten
Python guard/result/artifact tests, fourteen Foundation clock checks and six direct
runtime guard checks pass after
observed missing APIs and wrapper-entry failures. The native outcome is recorded below.

Host execution is compile-only. The wrapper and native entry point refuse runtime
outside a disposable GitHub-hosted macOS26 ARM64/Xcode26.5/SDK26.5 worker. Every
measured frame must retain its original copied PNG. Aligned, valid pixel RED and
invalid runs remain separate outcomes; a green diagnostic job is not a fix.

No product Sources, Resources, main engine, signing or release behavior changes.
Public main stays WK. The original production spring/consumer/private-window,
fullscreen, performance and cross-OS gates remain required for any later repair.

## Single review fix pass

Four material review findings were reproduced before correction. Immediate
reversal now revokes a queued move even at its already-visible destination;
measured phases require completion from their selected clock and declared timing,
so an offscreen fallback cannot qualify alignment. Every image matches a non-idle
frame row by phase/time, with all three phases captured. Native entry queries its
actual selected Xcode and SDK before AppKit allocation. Pure checks are green;
both corrected consumers compile and the exact worker checks pass. Duplicate QuartzCore import is
a deferred Minor finding with no runtime effect; no second review is requested.

## Measured decision

CI47429513973 at afd01e4 completed all six valid measurements. Both clocks passed
translation39/39 and failed resize/coupled33/39. All six artifact digests and688
worker inputs before/after matched Git;243 stream frames/249 original PNGs were
independently verified. The display clock does not repair the measured width-change
defect and is rejected for product integration. The original sidebar gate stays
open. See [the full evidence record](../verification/2026-12-04-sidebar-display-clock.md).
