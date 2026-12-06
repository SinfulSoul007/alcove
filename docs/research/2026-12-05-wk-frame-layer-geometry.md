# Owned layer geometry investigation

Throwaway diagnostic; not an app change. The previous run retained 16–17 native
showing updates but only 0–2 actual visible intermediate page positions, despite
short placement gaps. Read the owned clip/web/old-image view and public backing
layer model and presentation state at each placement, using the same time base
as the original screen stream.

Record frames, bounds, position, anchor, clipping, opacity, direct layer parent
relationship and model animation keys. Three owned views only; no private
subview traversal or layer mutation. Keep the previous public run-loop and method
timings. Add exactly one read-only call after the placement callback. Retain both
generated sources and reverse all six insertions to the reviewed controller.
No clock, geometry, opacity, clipping policy or original motion assertion change.
Bound geometry output at 256 records with explicit overflow/encoding markers.

Two declared candidate cases: flat and pattern. Original document and 0.28 s
linear duration. Host compile only; actual execution only on the qualified
disposable macOS runner. Correlate native layer states and original independently
decoded screen pixels. The sampling observes layer state at placement time, not
a guarantee that a specific layer tree was displayed in the next screen frame.

[Apple's clipping documentation](https://developer.apple.com/documentation/appkit/nsview/clipstobounds)
explains the modern default, but this probe must first establish the actual
clipping values in this hierarchy before any clipping change can be justified.
Normal CI must be restored after evidence retention. No browser release claim.

## Verified result

Source `2bbe2cbbe285de82309a29fd28793c79730ae651`, actual run
[47536622237](https://github.com/SinfulSoul007/alcove/actions/runs/47536622237).
Both original archives authenticated, including generated fixture/controller,
original helper, runtime/source/binary/Info and all original PNG hashes.
Independent decoder reproduced every retained stream frame and its intermediate
position count. The pattern hide request exceeded 50 ms and fell back; it is
invalid and cannot be used to assess animated hiding.

Observed clip view clipsToBounds was true, and both model and available
presentation layers had masksToBounds true. No model animation keys were present.
The actual state rules out the proposed missing-clipping explanation.

Flat showing received 16 native updates. Layer presentation positions followed
the preceding model positions while snapshot opacity fell from 1 toward 0. The
actual green page edge moved from 5 to 18 to 36 px, then jumped to 161 px while
the clipping boundary was still moving. Original frames visibly contain a dark
translucent strip and duplicated draft fields: the old image fades over the area
left of the final-size live page, where there is no live page underneath it.
The failing visible-position predicate therefore also catches this opacity
defect, rather than proving that every clipping position failed to render.

This identifies a specific counterfactual to test: retain full old-image opacity
through the existing clipping transition, then release it at completion. Keep
the original duration, capture deadline, native updates and every pixel/motion
predicate. The separate long hiding pause remains unresolved. No app change or
release qualification follows from this read-only experiment.
