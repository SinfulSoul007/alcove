# Minimal WebKit motion axis control

Previous goal turn: progress (compiled/reviewed isolated extension flow,26/0).
Current task: diagnose the existing failed all-frame horizontal sidebar gate.
The existing AppKit control still constructs its WebKit view through BrowserStore;
its three failed checks cannot establish an unmodified framework limitation.

Hypothesis: asynchronous viewport resize/layout is needed for the observed drift;
translation of a constant-size WebKit viewport should keep its fixed CSS marker
aligned with the native header in the same compositor buffer.

Build a separate minimal AppKit/public WKWebView app with no Alcove/SwiftUI/store/
page-wrapper source, fresh nonpersistent data, same owned green document, dirty
input, fixed right/bottom CSS markers,0.28s NSAnimation easeInOut and600px window
stream. Compare coupled x268,width724 ->x8,width984, translation-only x268,width724
->x8,width724, resize-only x8,width724 ->x8,width984, then reverse each. All keep
y8,height610 in a1000x650 full-size-content native window. Retain exact original
2px all-frame marker/paper predicates; endpoint and moving-axis checks use literal
case-specific contracts. No paper callback checks because there is no production
paper wrapper.34checks total with marked document, not the original40 browser gate.

Use no host GUI. Typecheck warnings-as-errors withSDK26.5, parse driver, review,
then run all three once on disposable GHA macOS26. Authenticate exact sources,
native exits, all image hashes and inspect original captures with failing pixels.
No product patch, threshold change, hidden-media warming or engine signing change.
Run success cannot qualify the browser. Fixture input/capture failure is not Red.

Observer code is derived from the authenticated PlainAppKitMotionChecks.swift;
its compositor pixel extraction, buffering, literal CSS calibration and all-frame
alignment predicates are retained. Source hashes and exact compile/runtime mode
are recorded. Native event sampling stays disabled as in the previous control.

Independent review found two Important diagnostic gaps; corrected before dispatch.
All measured complete frames now retain copied pixels up to the600-sample limit;
allocation/lock/base-address failure or exceeding the cap invalidates the run.
The runner authenticates the exact expected image count. The classifier allows
only hiding/showing pixel failures as a valid drift result; baseline/setup/
identity/privacy/source/capture failures remain invalid. Six pure classifier
tests passed after observing two expected failures before implementation.
All original alignment predicates/thresholds and native animation remain intact.

Focused independent re-review: no remaining Critical/Important/Minor findings. Ready for one controlled CI run per axis; no actual framework outcome is established yet.
