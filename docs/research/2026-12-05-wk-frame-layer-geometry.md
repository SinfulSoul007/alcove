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
