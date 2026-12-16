# Extension access and WebKit inset layout

Later engine identity, pane-focus, archive preservation and final optimized
build results are in the [next checkpoint](2026-12-07-engine-identity-and-pane-focus.md).

Source checkpoint `71bae4fd9fcc63750ffb22fde10d428e15e93faa`.
Later sidebar experiments through `1949025` are diagnostic-only and are not
enabled in the normal app build below.
This is a verified source/build checkpoint. The public downloadable browser is
still the [WebKit `v0.24.0-preview.1` preview](https://github.com/SinfulSoul007/alcove/releases/tag/v0.24.0-preview.1). Actual Chromium engine startup,
Chrome Web Store installation and original uBlock filtering remain unqualified.

## Existing extension access

The ordinary Chromium Extensions manager displays the engine's recorded file
and private-access states and offers separate removal actions for existing
grants. It does not infer eligibility or offer new grants without the missing
engine metadata. The actions keep the original normal-profile authority and
require a fresh catalog row with the same ID, reported version, location and
exact path where reported, plus mutable policy. Each operation sends at most
one false-only configure
request. Acknowledgement alone does not change the displayed permission; a
fresh exact registry row must confirm removal. An absent reloading row or an
unchanged grant produces an explicit unconfirmed result and never retries the
write. This is not an atomic engine installation-generation API.

The first native run at `6b779f9` passed all 78 Foundation management checks.
The actual AppKit fixture recorded 22 passing assertions, failed the combined
accessibility-press assertion and timed out waiting for the policy-control
state. CI skipped the separate manager regression after the fixture failed.
The original ZIP and 958 before/after Git input hashes were authenticated.
[Initial run 47763774576](https://github.com/SinfulSoul007/alcove/actions/runs/47763774576)

At `71bae4f`, native extension action buttons route their accessibility press
through the original AppKit target and action and report delivery separately
from command and registry readback. Policy-disabled controls remain disabled
in AppKit and accessibility. The qualified macOS 26 ARM64 / Xcode 26.5 /
SDK 26.5 rerun passed 25/25 actual AppKit permission checks, 36/36 existing
native manager checks and 78/78 Foundation management checks. The actual
accessibility press reached the original-profile command path. Policy-disabled
buttons rejected both presses and produced zero writes. The original ZIP digest
and all 959 tracked source inputs before and after execution match GitHub
metadata and the dispatched commit. The fixtures used controlled registry and
mutation responses. [Qualifying run 47766218305](https://github.com/SinfulSoul007/alcove/actions/runs/47766218305)

## Optimized Chromium build

The preview builder now verifies bounded byte snapshots of the actual public
compiler header and GPU/renderer policy inputs before using them. Three
same-path cache-replacement regressions fail before framework staging with the
fix; all 12 filesystem/fetch checks pass. No vendor pin or payload changed.

The optimized Apple silicon build at `71bae4f` compiled and linked
against SDK 26.5 with empty diagnostics. Independent inspection verified
959 tracked Git inputs and all 339 recorded compiler and packaging inputs.
Of those, 329 match committed files and the remaining ten are pinned
cache files or generated header/module inputs. The app links the original
engine framework. All nine Git resources are exact copies, all
531 framework entries match the original archive, and all
16 native images match the signing-role inventory. The consumed header and
GPU/renderer policy digests match the pins.

The retained unsealed development app in the local verification workspace is
`work/browser-delivery-20261207-extension-access-ax-optimized/package/AlcoveChromiumPreview.app`.
Owner SHA-256 is `3308c2d916a030ab8e29be5a094f9d0a409753e5f476dc248e5a6422da565375`.
Strict seal verification returned 1. The build and independent audit read
the vendor inputs without modifying them, signing the bundle, changing
protections or launching the engine.

## Sidebar evidence

The [paired motion diagnostic](https://github.com/SinfulSoul007/alcove/actions/runs/47762341977)
used one binary for the original control, passive-DOM control and native timing
case. All three remain RED at 35/40 on macOS 26. Original archives, 958 Git
inputs and all 67 PNGs were authenticated and independently scanned. All 102
traced frame-size setters complete within 0.419 ms, and severe marker errors
are visible in frames delivered about a millisecond after their presentation
timestamps. No 30 ms main-loop interval was observed. The evidence does not
support treating synchronous setter work or capture delivery as the sole
cause. The bottom coverage scalar also fails where a displaced orange marker
intersects its center column; it does not establish a broad unpainted band.

The separate [settled public-inset preflight](https://github.com/SinfulSoul007/alcove/actions/runs/47762723034)
passes all six viewport/pattern pairs, 12 actual owned-window input cases and
both zero-inset resets. All 14 original PNGs and 958 Git inputs were
authenticated. Independent RGBA scans reproduce every native field with the
same channel and geometry tolerances. All cases preserve the same document
and unsaved draft and satisfy the 400 ms post-reset wait and 80 ms stable
origin requirement. This is evidence of settled responsive/input equivalence
for public `WKWebView.obscuredContentInsets` on macOS 26, not smooth animation.
The first opt-in [actual-BrowserUI experiment](https://github.com/SinfulSoul007/alcove/actions/runs/47765756327)
fell back in all four requested phases before any captured frame measured its
fixed-inset mode. Its three cases remain 35/40. Those fallback pixels do not
qualify or reject sustained inset motion.

The [transport-corrected experiment](https://github.com/SinfulSoul007/alcove/actions/runs/47769359726)
at `1949025` supplied insets exactly representable by WebKit's float transport
and retained requested, expected and actual values. All 168 actual getter
readings match the supplied four-sided transport values. All four phases completed their
fixed layout and normal handoff with retained frames, the same dirty document
and trusted restored input. All 959 Git inputs and 68 original PNGs were
authenticated. The original control remains 34/40; the inset cases remain
36/40 and 37/40. These are real pixel failures, not a qualified animation.

Twelve of 95 measured fixed-stage frames fail after the initial
native-size rebase. All 83 subsequent fixed-stage frames align after that
first recovery, with no intermediate native size changes in the traced fixed
region. The untraced case also has four bad frames after returning to normal
sizing. This identifies the entry and exit resizes as a concrete remaining
boundary. It does not establish an installed-browser or hardware guarantee.
The next bounded experiment keeps the fixed viewport from initial mount and
measures its actual unobscured viewport independently of the raw WebKit frame.
Existing legacy assertions and macOS 15/26 release gates remain unchanged and
open; no experimental mode is promoted to production here.

## Remaining release gates

Actual Chromium startup, site browsing, original uBlock filtering and arbitrary
extension behavior still need native engine qualification. General private
extension management and grant eligibility need authoritative engine metadata.
The engine safe-storage namespace, signing/sealing, installed distribution,
updates, confinement, performance/energy, minimum OS and architecture checks
remain open. The dedicated VM currently supplies no display image; legitimate
development signing setup is unresolved. Native live Easel and selected-local-
file restoration also remain open. This checkpoint does not establish full
Arc parity, Safari performance, complete data security or a release-ready
Chromium download.
