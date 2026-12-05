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

The mask has alpha 1, no superlayer and no bitmap of its own. No extra image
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
