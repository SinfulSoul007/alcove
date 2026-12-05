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

## Verified result

Source `881d33a235bad1d48d43f769a0d6e32df2f0821b`, actual run
[47535705618](https://github.com/SinfulSoul007/alcove/actions/runs/47535705618).
Both declared cases authenticated: two original archives, 782 tracked worker
files before/after, original helper, generated fixture and controller, binary,
Info, all 252 PNG hashes and 250 independently decoded stream frames. The two
restored stills were authenticated by hash, not independently pixel-decoded.
The controller reverses to the reviewed original with the four timing additions
and the observer installation only. No trace limit was reached (16 flat entries,
30 pattern entries). No new controls or general performance comparison.

| Candidate | Result | Hide/show visible intermediate positions | Hide/show native updates | Largest hide placement gap | Overlapping run-loop interval |
| --- | --- | --- | --- | --- | --- |
| Flat | 39/41, invalid | 2/2 | 7/17 | 173.084 ms | afterWaiting post → exit pre, 172.404 ms |
| Pattern | 42/44, invalid | 2/0 | 4/16 | 226.871 ms | afterWaiting post → exit pre, 223.347 ms |

All document coverage, right/bottom marker, ruler and responsive pattern
predicates passed in both cases. Both failed visible intermediate-position
requirements in both directions. Capture preparation was 9.060/2.320 ms flat
and 7.564/21.331 ms pattern (hide/show). No preparation fallback was used.

The long hide interval is after the post afterWaiting observer (raw activity 64)
and before the pre exit observer (128). It is not a measured beforeWaiting
pre/post gap. This locates it in work after waking and before returning from
that run-loop invocation; it does not name a particular AppKit, WebKit or Core
Animation function. A function-level attribution requires further evidence.

Showing had 16–17 actual native updates, yet only 0–2 independent visible
intermediate positions. Its largest placement gaps were only 17.336 ms flat
and 31.733 ms pattern. Main-thread placement timing alone therefore cannot
explain that separate visual failure. The next targeted read should correlate
owned view/layer model and presentation geometry and clipping state with the
already retained screen pixels. Do not change clipping policies from a guess.

The drawing-stage optimization hypothesis is unsupported by the preceding
verified trace. Repeating capture-speed, clock or background variants does not
address the remaining evidence. No product source, engine or release changed.
