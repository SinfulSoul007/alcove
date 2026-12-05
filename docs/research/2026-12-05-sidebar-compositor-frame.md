# Single-old-frame sidebar compositor experiment

Status: own-window capture candidate rejected after authenticated follow-up. No BrowserUI integration or release.

## Hypothesis and boundaries

Keep one live WKWebView mounted, capture its old rendered frame, resize the live
viewport once to the final endpoint, and animate an owned clipping rectangle plus
old-frame opacity. Old and live images keep their own window coordinates and
point sizes. This tests the endpoint blending suggested by the
[Safari reference observations](2026-12-05-sidebar-compositor-reference.md).

Preparation deadline50ms, animation0.28s linear, at most one physical request and
8,000,000 full-window pixels. Logical cancellation does not release a public API
request that is still in flight. Failure, timeout, busy capture and reduced motion
settle immediately and do not qualify an animated run. Warmup is separately timed
and its image is discarded; it is not a cached page snapshot.

The public capture provider selects only the exact current-process window and
checks actual PID/window/geometry/scale before enumeration, capture and handoff.
No desktop enumeration or permission request is used. Images are memory-only in
the controller. The disposable owned-page diagnostic separately preserves every
measured PNG and presentation timestamp for independent decoding.

## Implementation and regression evidence

Foundation state tests:46/0. Python contracts:7/0, including malformed evidence,
boolean counters, host refusal and selected SDK handling. Native code has only
been compiled on the host; AppKit execution is guarded to the qualified disposable
GitHub macOS26 ARM64, Xcode26.5/SDK26.5 environment.

[Run47522437940](https://github.com/SinfulSoul007/alcove/actions/runs/47522437940)
at0b6956671684dab2fb55afb64bf6bbcd6852fb2d established native RED:18 checks,
16PASS/2FAIL. Real WKWebView size callbacks could synchronously request a new
transition, after which the old callback either cancelled that successor or
continued writing its old origin. Original artifact15932719987 SHA256
`e7b036ec18489e453b212543a5d87b0fd30e234b6ed0bb870e4f3460ed8c44a6`
was independently authenticated against770 tracked worker files, binary, Info and
actual runtime. The pixel jobs correctly remained blocked.

Commit93d71fa fixes both branches: an old ticket returns without cancelling a
successor; each native placement checks its revision after reentrant view setters.
The actual native job in
[run47522893456](https://github.com/SinfulSoul007/alcove/actions/runs/47522893456)
passed18/0/exit0. Its original artifact15933383156 SHA256
`32cd1bb9397c30a1ddf8747c8430d825224451346c536d92569c192596126594`
and all four pixel archives were authenticated against770 worker files and
independently decoded:522 stream frames plus4 independent stills.

Two setup failures were kept distinct from rendering evidence: an initially
selected CLT SDK differed from the configured Xcode SDK, and the runner initially
had Reduce Motion enabled. Runtime now selects the actual configured SDK without
relaxing the exact-path guard. The same disposable-runner motion setup used by
the earlier display-clock experiment restores normal motion. The controller
continues to honor the system preference by default; see
[Apple's property documentation](https://developer.apple.com/documentation/appkit/nsworkspace/accessibilitydisplayshouldreducemotion).

## First pixel decision: rejected

| Case | Checks | Result |
| --- | --- | --- |
| Per-tick flat |33PASS/6FAIL of39|Valid pixel RED, reproduces existing defect|
| Per-tick pattern |33PASS/9FAIL of42|Invalid pattern baseline|
| Single-frame flat |31PASS/10FAIL of41|Both preparation deadlines; no animation qualification|
| Single-frame pattern |36PASS/8FAIL of44|30.864/31.670ms preparation, actual paint failures and missing intermediate visible motion; invalid|

The pattern baseline contained six harmless filtered edge pixelsRGB246/219/60
outside the newly chosen RGB ceiling245. The two fixture colors move inward for
the next run; no acceptance range or original marker tolerance is changed. Original
files and invalid verdicts remain unchanged. The candidate's independent green,
marker and motion failures are real: an original hiding frame had156 capture
pixels of right-edge paint discrepancy and a pale unpainted/live-overlay region.

Bounded native placement observations, DOM viewport-change history and actual
capture completion timing will distinguish fixed native geometry, remote layout
changes and late paint. Production browser and engine sources remain unchanged by those observations.

## Qualification rules

Paired per-tick / single-frame, flat / responsive-pattern cases preserve every
original green coverage, right/bottom marker and independent ruler predicate,
including the original two-pixel tolerance. Pattern coverage is additional and
above the original scan row. Existing controls and the retained original decoder
are not edited. A nonanimated fallback, missing original frame, invalid runtime,
changed source or incomplete animation cannot qualify the candidate.

This remains a minimal AppKit/WebKit diagnostic with fixture identities and a
fresh nonpersistent document. It does not qualify BrowserStore document/mount
ownership, private browser profiles, Chromium extensions, production motion,
Safari performance or a downloadable build. Actual BrowserUI integration,
fullscreen/split/Reader/Peek/modals, continuous resizing and real end-user input
remain separate required work under the full browser goal.

## Follow-up: capture preparation is not reliable enough

[Run47524071741](https://github.com/SinfulSoul007/alcove/actions/runs/47524071741)
at954ec99142d404438ccddd6d09ec359b402c47e3 authenticated all5 original archives,
771 tracked worker files before/after, actual binaries/Info,447 stream PNGs and4
independent stills. Native controller18/0, Foundation46/0, Python7/0. Both pattern
baselines now pass without changing any pixel predicate.

| Case | Checks | Verdict |
| --- | --- | --- |
| Per-tick flat |34PASS/5FAIL of39|Valid pixel RED|
| Per-tick pattern |35PASS/7FAIL of42|Valid pixel RED|
| Single-frame flat |29PASS/12FAIL of41|Both captures missed deadline, zero animated updates; invalid|
| Single-frame pattern |30PASS/14FAIL of44|Both captures missed deadline, zero animated updates; invalid|

Own-window capture completion times after warmup were78.687/100.612ms(flat)
and63.175/912.582ms(pattern); warmup itself was550.957/249.455ms. These are
observations on these disposable workloads, not comparative benchmarks. Late
captures fail the source check because the50ms fallback has already changed the
viewport. No deadline is relaxed and no fallback is classified as an animation.

DOM history shows724→984→724 in both fallback cases. The corresponding native
placements show endpoint sizes; there is no animated candidate history in this
follow-up, so it cannot establish how clipping affects WebKit during animation.
The earlier candidate's pale region remains a separate real failure.

The experiment is finished as a rejection of this capture path for the proposed
latency budget. `rejectionConfirmed=true` means the original failed evidence was
authenticated; `complete=false`, `supportsNextIntegration=false` and
`productionQualified=false` remain unchanged. It is not an animation success.

Next: compare WebKit's public snapshot API with own-window capture at the SAME
stable viewport/workload before choosing another provider. Existing differently
shaped feasibility probes cannot rank them. A new provider or clipping design
must independently pass the unchanged pixel/motion checks before BrowserUI work.
The full browser goal continues.

## Review closure

One fresh whole-component review and one material fix pass are complete. Final
[run47530929521](https://github.com/SinfulSoul007/alcove/actions/runs/47530929521)
at928111942083a103c6415ff56dc486b17c3d0225 passes27/0 real native controller
checks,46/0 state checks,8/0 contract tests and4/0 artifact regression tests.
All5 final archives/772 worker files/402 stream PNGs and4 independently inspected
stills are authenticated. The flat candidate captured within43.397/40.173ms but
still failed painting and visible intermediate motion; the patterned candidate
missed both preparation deadlines. Neither supports integration.

The owner/lifecycle/input fixes are useful tested primitives, not a browser UI
repair. [Verification and decisions](../verification/2026-12-05-sidebar-compositor-frame.md)
records all rulings and two deferred minors. Next is a controlled same-page API
comparison. No new DMG follows a rejected rendering experiment.
