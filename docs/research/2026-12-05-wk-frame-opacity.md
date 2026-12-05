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
