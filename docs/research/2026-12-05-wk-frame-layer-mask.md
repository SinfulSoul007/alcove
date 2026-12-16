# Fixed native viewport with owned layer mask

Throwaway rendering architecture probe. The synchronized opaque prototype
passed all document pixels and 130 stricter left-boundary frames, but hiding
retained only two actual intermediate positions despite eight native updates.
Compare native-view clipping with an owned CALayer mask while keeping the live
page and container native frames fixed during each transition. This tests an
alternative to changing WebKit's exposed native geometry every tick; the cause
of the existing pause is not proven.

Both variants use the same opaque old image, atomic placement callback, existing
clock, 0.28 s linear duration, capture deadline and all original pixel gates.
Four declared cases: view/layer-mask × flat/pattern. No profiling. The mask
variant keeps its native container at the union of source and target rectangles
while an image is active, positions live/old views once, and updates only its
owned mask rectangle. At settlement it restores native endpoint geometry. The
logical viewport follows the actual mask rectangle in window coordinates.

The mask has alpha 1 and no bitmap of its own. It is created without a
superlayer before assignment to the clip layer’s mask property. No extra image
copies or captures. Window/source/epoch/hierarchy guards remain; mask identity
is also checked before writes. After revoked ownership it stops updating and
keeps its last mask rather than exposing the entire native union. Mid-transition
capture mismatch conservatively takes the existing immediate fallback. These
are fixture constraints, not production pointer/accessibility qualification.

Retain both generated sources and reverse the exact mask substitutions before
reversing prior diagnostic/opacity/transaction edits. Check actual view, live
frame and mask geometry in the trace and apply every original and stricter
left-boundary predicate to original PNGs. Host compile only; actual native work
only on the qualified disposable runner. No BrowserUI/engine/signing/DMG change.
Restore normal CI after retaining results.

[Apple's mask API](https://developer.apple.com/documentation/quartzcore/calayer/mask)
requires an unattached mask layer aligned with the masked layer. This probe uses
an owned rectangle, not a private WebKit layer or a change to WebKit policy.

## Verified result and rejection

Source `309c8e85623b62a613ee0cf7db9190319b8a8845`, actual run
[47541950147](https://github.com/SinfulSoul007/alcove/actions/runs/47541950147).
Four original archives authenticated: 787 tracked worker files before/after,
generated sources, runtime/source/binary/Info, all 390 PNG hashes and 386
independently decoded stream frames. The four restored stills were hashed only.
The generated controller reverses all eight declared mask substitutions and
prior diagnostic/opacity/transaction edits to the reviewed original.

| Clip/page | Original result | Hide/show actual intermediate positions | Important failure |
| --- | --- | --- | --- |
| View/flat | 33/41, invalid | 0/1 | Hiding capture timeout and paint defects |
| View/pattern | 37/44, invalid | 0/8 | Hiding motion and paint defects |
| Mask/flat | 40/41, pixel-red | 5/15 | Hiding bottom marker check |
| Mask/pattern | 38/44, invalid | 0/11 | Hiding motion and five paint/marker predicates |

Mask flat had 11/17 native updates over 0.289/0.287 s; pattern had 4/15 over
0.284/0.284 s. Neither mask case fell back. All four cases passed the stricter
left-boundary measurement. In both mask cases, trace correlation verifies the
native container, live window rectangle and old-image window rectangle remain
fixed throughout active placements. Only the owned mask follows the logical
clip. WebKit's reported visible rectangle is also constant within each phase.
This establishes that the proposed structural change actually ran; it does not
establish smooth or correct generic page rendering.

The checker initially made an incorrect post-assignment assumption about mask
parentage and stopped. Source construction creates an unattached CALayer before
assigning it to mask; Core Animation then reports a parent. The corrected audit
records that observation and still reverses the exact construction/ownership
code. No native source, original archive or rendered-pixel gate changed.

The flat failure is revealing: frames 051/052 sample the bottom marker at
columns 307/302, but the orange pixels occupy x=310…436, y=375…378 (expected
bottom y=377 ±2). The image still depicts the narrower source layout. Original
PNGs also visibly show two copies of the single draft field—one from the old
image, one from the resized live page. The pattern failure includes actual
right-side paint/marker defects as well.

Do not widen the bottom marker search to make this architecture pass. The
duplicate fields show that combining two different viewport layouts is itself
visually wrong, even when the old bitmap is opaque. Reject this single-old-frame
over-final-live-view approach for generic responsive content. No BrowserUI
integration or release qualification follows. The next prototype should publish
a complete rendered intermediate viewport and its chrome atomically, with only
one visible layout. Keep the original visual and motion predicates.
