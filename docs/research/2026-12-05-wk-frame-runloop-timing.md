# Main-run-loop stage timing investigation

Throwaway diagnostic. The verified drawing experiment found a 244–275 ms pause
between placements while actual image drawing and size setters took under 1 ms.
This probe locates the untraced interval without changing animation behavior.

Install two public CFRunLoopObservers on the main common modes at minimum and
maximum observer order. Retain actual timestamps of transitions taking over
25 ms, up to 256 entries; emit an explicit limit marker if exceeded. Record raw
public activity values and pre/post labels. A before-waiting post → after-waiting
pre interval includes sleep, so it does not by itself prove the main thread was
busy. A before-waiting pre → post interval locates work between those observer
positions; it cannot identify a particular internal function. No private APIs,
manual transaction flushing, forced display, clock, geometry or opacity changes.

Reuse the four existing method timing insertions and add only observer setup
to the generated controller. Independently reverse all five insertions to the
reviewed original; authenticate the original helper and both generated sources.
Same original capture provider, fixture assertions, page and 0.28 s duration.

Two candidate cases (flat and pattern); no new control measurements or benchmark
claim. Prior same-fixture controls remain in runs 47533574583 and 47534991658.
The purpose is locating a pause, and passing one case cannot qualify browser
integration. Guarded disposable macOS CI only; host compile only. Normal workflow
must be restored when results are retained.

References: [Apple on transactions](https://developer.apple.com/documentation/quartzcore/catransaction),
[Apple on UI hangs](https://developer.apple.com/documentation/xcode/understanding-hangs-in-your-app).
These explain the general update path; attributing this probe's pauses requires
its actual trace, not an inference from the documentation alone.
