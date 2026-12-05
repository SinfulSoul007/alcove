# Old-frame opacity counterfactual

Throwaway research, not a product change. The geometry run proved clipping is
already enabled. Original retained frames show a fading old image over the
area outside the narrower final live viewport, creating a dark strip and
duplicated content during showing. A stricter independent measurement uses the
original native header color predicate to compare its actual left edge with the
painted page's actual left edge, tolerance two pixels. Before changing opacity,
the flat geometry archive had 12 showing failures out of 48 frames, with a
maximum 116 px gap; pinned-start and hiding each had none.

Compare fading and opaque snapshots on flat and patterned pages: four declared
cases. The sole rendering change is assigning oldView.alphaValue=1 during the
existing transition rather than sample.oldOpacity. Release the image at the
existing completion/cancellation boundary. No capture, geometry, clock, duration,
resource, owner or original pixel assertion change. Existing timing and geometry
reads remain in both variants. Generated source labels distinguish the behavior
change, and its exact opacity substitution must independently reverse.
Both variants also time the alpha setter itself; the preceding timing probe
measured drawing, resizing and placement but did not measure that setter. The
baseline reverses seven diagnostic insertions; opaque adds one assignment change.

The independent left_boundary.py tool needs Pillow and reads original archived
PNG bytes, verifies their hashes and existing boundary metadata, and reports all
stream frames. --require-aligned exits nonzero for any missing phase or left
boundary mismatch. Apply the same added check to every baseline/candidate frame;
it strengthens the original oracle rather than replacing any existing check.

The long first hiding pause is a separate unresolved defect. A showing improvement
does not qualify the controller for BrowserUI integration. Guarded disposable
native runtime only; host compile and original-PNG decoding only. Normal CI must
be restored after evidence is retained. No app or DMG release from this spike.

## Verified result

Source `3c0bc6a831bf202ab5ad98661bc56df1e1c7d57e`, actual run
[47537934622](https://github.com/SinfulSoul007/alcove/actions/runs/47537934622).
All four original archives authenticated: 785 tracked worker files before/after,
original helper/oracle, generated fixture/controller, runtime, binary, Info,
383 PNG hashes and 379 independently decoded stream frames. Each controller
reversed exactly to the original with the declared diagnostic/opacity edits.
Separate static comparison confirmed a single rendering assignment difference.

| Style/page | Original result | Left mismatches in showing | Actual showing positions | Limits |
| --- | --- | --- | --- | --- |
| Fading/flat | 36/41, invalid | 11/50 frames, max 113 px | 3 | Hiding paint and motion failures |
| Fading/pattern | 39/44, invalid | 0/44 | 0 | Showing timed out and did not animate |
| Opaque/flat | 29/41, invalid | 0/11 | 0 | Both captures timed out; no animation qualification |
| Opaque/pattern | 42/44, invalid | 1/43 frames, max 18 px | 12 | Hiding had only one actual update |

The opaque patterned showing animation has no fading strip and passes its
original phase checks, but the stricter left-boundary check found a real remaining
frame: native header left=5 px while painted page left=23 px. Nearby layer state
shows the clip already at x=38.253 points with full old-image opacity; the header
still paints its preceding boundary. The placement callback updates the header
after the controller's explicit transaction has committed. Moving that callback
inside the same transaction is a targeted hypothesis, not yet a verified fix.

No opacity setter took more than 0.072 ms. It does not directly account for the
long first-hide pause. The opaque patterned hide still took 0.340 s with one
update; the fading patterned hide took 0.521 s. These runs do not identify the
slow function, and instrumentation/fallbacks prevent a general speed comparison.

Neither opaque case satisfies the whole original animation gate, and the stricter
boundary gate also remains red. Keep all failures and both timed-out cases in the
report; there is no integration or release qualification. Next investigate the
transaction boundary and sample only the fresh owned diagnostic process to locate
the untraced wait. Restore normal CI after retaining this evidence.
