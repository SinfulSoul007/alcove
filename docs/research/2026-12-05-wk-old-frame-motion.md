# WK snapshot old-frame motion research

Status: throwaway motion comparison prepared; native results pending.

The same-viewport comparison found12 accurate images, with WK6/6 under50ms
(first15.748ms, warmmedian2.442ms) and own-window4/6 under50ms on one controlled
page. This justifies trying WK as the old-frame provider, not a browser speed or
animation claim.

Reuse the reviewed FrameCompositor/TransitionState without edits. Generate the
original motion fixture with exactly three substitutions: the actual capture
closure, its discarded warmup, and explicit captureProvider metadata. Every
original green coverage/right/bottom/ruler/motion predicate remains unchanged;
flat/pattern cases and same0.28s linear curve remain. Record the generated input
bytes/hash alongside original source/binary/Info and every original PNG.

WK adapter captures only its mounted owned live view at a settled viewport,
validates source/window/frame/scale/hierarchy before and after, caps pixels and
serializes physical callbacks through a revocable matching lease. Logical timeout
never releases native work prematurely. Images are memory-only. Unsupported,
changed or late results take the controller's existing nonanimated path, which
cannot qualify. Owner revisions are still enforced by the reviewed controller.

Actual disposable macOS26 ARM64/Xcode26.5/SDK26.5 guard before AppKit; host compile
only. No production Source, engine, signing, user profile or release changes.
Four cases: per-tick/control and WK-frame/candidate, each flat and pattern. A valid
pixel RED is a measured failure; missing evidence/fallback cannot be a success.
Restore the registered CI entry at research finish. Native27/core46/controller
proof from fe30315 is not repeated because those sources are unchanged.
