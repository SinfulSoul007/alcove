# Sidebar host transaction experiment

The user wants smooth Arc-style resizing while retaining the live page. Their
autonomous-work authorization and earlier design-question opt-out still apply.
This is one reversible architecture experiment, not a production fix.

Authenticated ordinary CI47334906365 at49c8e0f fails four of40 pixel assertions
on each OS. mac26 has actual right-marker drift up to133.6capture pixels and
missing bottom markers during hiding. Source BrowserUI changes both viewport
width and titlebar clearance. Earlier plain AppKit/WebKit axis controls reproduced
width drift without SwiftUI; native proxy animation was rejected.

Hypothesis: inherited implicit AppKit/Core Animation transactions around the
web host's autoresizing add a separate presentation mismatch. Test public
NSAnimationContext zero-duration/implicit-animation suppression plus disabled
Core Animation actions only around child resizing/frame fitting. This cannot
be assumed to synchronize the remote WebKit process.

Alternatives: another background-color repair cannot align actual document
markers; constant viewport or endpoint-only snapping changes the requested UI;
engine-specific private presentation APIs do not fit the release constraints.
A bounded original/isolated comparison determines whether this remaining public
host mechanism is useful before any production edit. This is the implementer's
choice, not a claim the user selected this particular mechanism.

Both variants compile exact dd149de production sources into generated copies.
Only the isolated copy of BrowserUI differs. Keep the original spring, pages,
40 predicates,2px tolerances,850ms phases, privacy and current-process capture.
Add one independent fixed160CSS-pixel ruler/calibration and three unscaled-ruler
assertions,43 total. Retain every measured frame up to a declared bound and
reject incomplete retention. Never accept colored paper, snapshots, scaled
content, changed zoom or an endpoint jump as successful alignment.

Run macOS26 controls on separate disposable workers with the qualified SDK.
Host verification is compilation only. Record original/generated/worker inputs
and every PNG hash. An isolated43/0 result is only an experimental pass; repeat
on macOS15 and integrate/requalify actual production separately before any fix
claim. Require a valid pixel-red control before attributing an isolated pass. Classify setup, capture, privacy, provenance or count failures as invalid/inconclusive. A valid isolated pixel-red rejects this candidate as a complete fix; preserve all release failures.

Runtime execution requires an ARM64 GitHub-hosted macOS26 runner with Xcode26.5/SDK26.5, enforced before signing/launching; all other callers must use compile-only. Record and retain the BrowserCore module and dylib bytes as well as the executable. A retained pixel buffer is published only after successful lock/base-address access and row copies.
