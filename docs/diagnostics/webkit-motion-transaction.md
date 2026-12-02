# Public AppKit animation transaction control

Previous goal turn: progress. Minimal public WKWebView control69eb615/run46980857529
reproduced width-change drift without Alcove source: coupled30/4,translation34/0,
resize30/4. All117images and114stream pixel measurements independently verified.

Hypothesis: NSAnimationContext's animator proxy, which groups native layer-backed
view updates, may keep the native header and WebKit viewport paint coherent where
explicit per-tick frame assignments did not. This is a candidate, not an API
guarantee. Inspect actual intermediate compositor pixels to accept or reject it.
Apple's SDK26.5 NSAnimationContext/NSAnimation headers and official documentation
show the public animator-proxy frame API and grouping semantics:
https://developer.apple.com/documentation/appkit/nsanimationcontext
https://developer.apple.com/documentation/appkit/nsanimatablepropertycontainer/animator()

Compare two drivers across all three existing coupled/translation/resize axes.
For a controlled curve, both new drivers use0.28s linear timing. The prior control
used easeInOut; do not compare counts as performance data or attribute differences
against that older curve to grouping alone. The fresh per-tick linear case is the
reference. The consumer spring is unchanged and remains an acceptance requirement.

Keep the actual minimal WKWebView,nonpersistent data, dirty document, literal
endpoint contracts, fixed CSS markers, all-frame2px predicates, 600px owned SCK
stream, every-frame original PNG retention, privacy/source/exit gates,original34checks plus3new ruler checks,
600sample cap and classifier. No snapshots substituted for document rendering,
no rescale/rewrite of captures, no hidden media or private framework API. A snapped
endpoint cannot pass the existing >=3real intermediate compositor positions gate.

Only QA/workflow/docs files change on a diagnostic branch. TypecheckSDK26.5 with
warnings-as-errors; seven classifier tests; review before one six-case GHA mac26
run. Authenticate exact source/mode/driver/curve/duration, native exits, every
original image, actual archived binary andInfohashes. No host GUI or vendor engine
execution. This newly owned WebKit app uses its normal ad-hoc QA signature; do
not infer Chromium signing qualification. No production patch/release until an
actual candidate qualifies and then passes the original consumer/UI gates.

Review found an Important no-scale oracle gap in the original12px inset: at
600px capture scale, a constant854px layout stretched to724px changes that
short inset by only1.10capturedpx, inside2px tolerance. Added an independent blue
fixed ruler at160CSSpx from the right boundary, directly DOM-calibrated at unit
zoom. Its corresponding displacement would be14.61capturedpx. Original34checks
are unchanged; one additional all-frame unscaled-ruler check per phase makes37.
No tolerance was reduced/relaxed. Seven classifier tests passed after3expected
failures against the previous34-check classifier. New ruler failures remain
valid pixel failures only after all original setup/baseline/nonpixel gates pass.

A local Swift module-cache alias caused compiler139: one physical cache was
loaded by absolute and../spellings. Source unchanged; use a fresh canonical
absolute cache path, preserving the existing baseline cache. This is static
compiler troubleshooting, not a native browser run or repeated CI experiment.

Final focused review:0Critical/Important/Minor;37checks and7classifier tests verified, final typecheck/optimizedcompile0, all five runtime-input hashes match. Ready for the six-case native diagnostic, not consumer qualification.
