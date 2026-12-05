# WK snapshot old-frame motion research

Status: actual native experiment completed; not qualified for app integration.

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

## Result

Source `c9ae1c5322daa1497ab667212eda652e148665ad`, actual run
[47533574583](https://github.com/SinfulSoul007/alcove/actions/runs/47533574583).
All four original archives matched GitHub SHA256 metadata; tracked worker inputs
before/after, generated fixture, binary, Info and every retained PNG were checked.
The generated fixture reverses to the unchanged original with exactly the three
listed substitutions. Independently decoded all 502 stream frames (506 PNGs
retained including four restored stills; those stills authenticated by hash).

Controls reproduced rendering defects: flat33/39 and pattern35/42. WK candidate
flat35/41 and pattern42/44. Both candidate cases failed the requirement for at
least three distinct actual intermediate positions in both directions. These
are actual motion assertion failures, not missing capture evidence. The strict
classifier rejects them as invalid because it permits only document-pixel
failures as a valid RED; this distinction is retained rather than relaxing it.

Candidate capture preparation was2.190/12.130ms for flat hide/show and
5.356/8.219ms for pattern. Warmup was valid and discarded,186.315ms flat and
22.749ms pattern. One physical request and one live size change per phase, no
fallback, original document token and dirty draft retained, permission unchanged.
Faster capture therefore did not establish smooth rendering.

Flat hiding retained a frame with a156px right paint gap, shifted right/ruler
markers and missing bottom marker. Visual inspection shows old/new content
blending at different viewport layouts. Its recorded placement gap was224ms,
and the stream gap201ms. Pattern hiding recorded a255ms placement gap. Showing
had17 native updates but still too few distinct actual visible intermediate
positions. Source setters alone cannot prove displayed motion.

Next investigation isolates the snapshot view drawing stage with timing around
actual drawing and live resizing; any alternative must pass the same unchanged
pixel and visible-motion checks. No product Sources, engine or public DMG changed.
