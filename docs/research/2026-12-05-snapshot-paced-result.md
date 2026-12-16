# Whole-frame paced renderer — first native result

Further investigation stopped: the macOS software-snapshot path is unsuitable
for a general browser surface; see [the rendered-surface assessment](2026-12-05-rendered-surface-direction.md). Historical results follow unchanged.

Status: implemented throwaway prototype; **not release qualified** and not wired
to BrowserUI. This follows the rejected single-old-image experiment. Source
`73ad04ccfc15abfa7bac423a0cba41ba14fa0318`, actual disposable macOS run
[47546153558](https://github.com/SinfulSoul007/alcove/actions/runs/47546153558).

One mounted live WKWebView is resized behind a full-viewport bitmap. Each actual
snapshot callback publishes a complete new image, mask and header in one
transaction. Requests are serialized; no backlog, cloned document, crossfade or
stretched image. Endpoint retirement uses real display-link delivery and actual
wall time. Initial preparation includes bitmap/layer staging.

The original fixture and legacy contract were not edited. The generated paced
fixture has a separately named `snapshot-paced-v1` resource contract because this
technique requires multiple captures/resizes. Exact reversal of all declared
provider/resource/telemetry substitutions recovers the original fixture,
including every original pixel, visible-position, time and document predicate.

## Actual results

| Case | Original checks | Hide | Show |
|---|---:|---|---|
| Flat | 34/41 | Preparation219.30ms, deadline fallback,0 intermediate positions | Preparation19.18ms,12 publications after initial,10 real intermediate positions,340.68ms display-link completion |
| Responsive pattern | 37/44 | Preparation28.15ms,11 publications after initial,7 real intermediate positions,339.83ms display-link completion; endpoint pixel defects | Preparation14.45ms,13 publications after initial,9 real intermediate positions,359.07ms deadline fallback |

Both cases are invalid under the unchanged qualification thresholds. A correct
settled native frame is insufficient. Pattern-show's last recorded stream edge
also misses the original restored edge, despite the later native endpoint check.

All210 independently decoded stream frames pass the additional left-header/page
alignment check. There are212 authenticated original PNGs including the two
post-stream stills. The two original ZIP SHA256 values are:

- flat `704aef99084c071bc06a1adcf050c45e143f69cba2200a7de15374fa431bc68c`
- pattern `264171f32514105f97e53985e36c34755d3a99573558c47adc187342a79fda29`

Each worker's794 tracked files were checked against the committed tree before
and after execution. Generated sources, binary, Info, signature verification,
actual native PID/exit, macOS26 arm64/Xcode26.5/SDK26.5 runtime and image hashes
were authenticated. No host GUI or profiling process ran. The original eight
legacy artifact-contract tests pass, and host compile/link exits0.

## What the evidence changes

The responsive hide's bad original frames069/070 occur43.59/65.40ms after the
last endpoint image publication. They show a blank21-pixel right strip and
previous-width ruler/marker positions after the full image has been retired.
The complete intermediate images do not exhibit the previous mixed-layout input
duplication. This narrows the next rendering work to endpoint handoff: a snapshot
callback and next display-link callback did not guarantee that this run's live
WebKit surface was ready for uncovering. It does not establish an internal
WebKit wait function or a general compositor API guarantee.

In flat hide the snapshot reply arrived30.83ms after request, but publication
completed218.97ms after request; complete preparation219.30ms correctly fails.
Do not report only the fast snapshot portion or exclude layer staging. Exact
setter attribution was not measured. Flat show and pattern hide each meet the
resource bound: max1 physical request, max2 application-owned images, accepted
requests equal replies/publications, no discarded frames and no retained image
at completion. These counters do not measure Core Animation/GPU buffering.

A broad white-region diagnostic marks one flat fallback frame twice: its second
region is the large blank right strip, not another input. The native/original
boundary checks already reject it; that heuristic is not semantic proof of a
duplicate field. Pattern frames show one input region each.

Next: implement a bounded endpoint handoff with independent native evidence,
and measure the cold staging cost before considering integration. Do not loosen
pixel predicates, extend the0.35s limit, hide preparation, rerun until lucky or
claim Safari performance. Real input, reentrant cancellation/ownership,
privacy/lifecycle and multiwindow behavior remain unqualified by this prototype.
