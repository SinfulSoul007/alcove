# Engine identity, pane focus and archive preservation

The later [hosted engine build checkpoint](2026-12-07-hosted-engine-build.md) records the verified
Mac builder and the first full source-build run.

This is a development checkpoint. The public download remains the unsigned
[WebKit 0.24 preview](https://github.com/SinfulSoul007/alcove/releases/tag/v0.24.0-preview.1).
The Chromium app has an optimized build, but its engine startup, actual sites,
extension filtering and installed distribution remain unqualified.

## Engine source and startup ownership

The [engine source package](../../engine/alcove/README.md) carries three derived
changes against the pinned Ardia source: Alcove-specific protected storage,
extension file/private-access eligibility metadata, and a public versioned
identity query that can be called before browser startup. Its verifier authenticates
19 exact source blobs, checks the three patches and reverses them exactly.
All eight current preview inputs retain their original digests. The existing
Ubuntu package-input job discovers the eight new offline source-boundary tests.

The proposed identity and the actual unbranded storage names share one build
header. SDK 26.5 isolated tests passed 12 unbranded and six Google-branded ABI
cases. A runtime-configurable unbranded storage build is rejected. A separate
test library linked with the pinned Mac export list retains the new symbol and
excludes a decoy. These checks do not build Chromium or verify the export in a
complete framework.

At `c2c783a6bb741378a8f2fab21195eeaa4e4d4749`, the host implements the matching
startup gate behind `ALCOVE_DERIVED_ENGINE_IDENTITY`. It checks the query and
actual engine runner against the expected already-loaded framework image,
then validates the product, namespace and schema before claiming a profile.
The derived roots are `Alcove Chromium Derived/alcove-safe-storage-v1/Chromium`
and `Alcove Chromium Derived/Metadata`.
The owned engine directory uses a descriptor lock and an exclusive exact
ownership marker; foreign or nonempty unmarked roots are refused. The helper
route preserves valid argv and refuses ambiguous process types. The ordinary
retained preview remains the default. Image attribution and compatibility are
separate from signing and authenticated distribution.

All 43 isolated Foundation/Darwin identity and filesystem checks passed. The
standalone harness is part of the Chromium policy group, after all 28 existing
groups. Core and both retained and derived host modes passed SDK 26.5
typechecks with empty diagnostics. No actual engine was loaded by these tests.
See the [identity contract and build prerequisites](../../engine/alcove/identity-plan.md).

## Native pane focus

The pane-focus monitor now uses the actual mounted host aperture and AppKit hit
ancestry before focusing a split pane. A clipped page behind unrelated chrome
cannot take focus merely because its raw WebKit rectangle covers the click.
Current window registration, view ownership and presentation guards are checked
again after hit testing.

The [qualified native run](https://github.com/SinfulSoul007/alcove/actions/runs/47786496986)
at `50511512c34cb65e9fb4d3d37a866955505ff3a8` passed all 32 assertions and all
14 app-posted clicks. Independent observations confirmed each down/up event's
number and owned window, the preserved raw page overhang, both chrome presses
and the exposed pane click. The test-only fitting policy is compiled solely
for this fixture; ordinary BrowserUI fitting is unchanged. All 971 tracked
inputs and the original artifact digest were verified. The private fixture
requested no saved-data key and created no metadata root. This qualifies the
shared AppKit/WebKit focus path, not live Chromium rendering or physical input.

The broader [integrated run](https://github.com/SinfulSoul007/alcove/actions/runs/47787605627)
at `c2c783a` completed all nine jobs successfully: BrowserCore, Ubuntu package
integrity and seven native workflow jobs. The seven primary native fixtures passed 530 assertions, plus a separate
36-check extension-manager regression. Each original ZIP and all 976 tracked
Git inputs before and after execution were authenticated. Each native job
passed the same 29 policy suites (902 passing assertions per job, including
the 43 identity checks). Separate exact-head logs confirmed 16 BrowserCore
XCTests and 20 Ubuntu tests. These are controlled-backend and model checks,
separate from engine runtime qualification.

## Archived Chromium tabs

An archived URL whose saved rule selected Quick Browse could be removed from
its archive and saved as an invisible Quick record. Chromium currently refuses
that presentation. The restore path now returns the existing unsupported-route
error before archive removal, persistence or presentation. The tab remains
available, and selecting a normal Space lets the same archive entry restore.

The same 12-assertion native fixture ran on qualified disposable macOS 26 with
SDK 26.5. The [original implementation](https://github.com/SinfulSoul007/alcove/actions/runs/47788998125)
at `fca274a` passed 6/12; all five archive-preservation assertions failed, along
with an existing queue check whose Quick-record condition was affected by the
corruption. The [fixed implementation](https://github.com/SinfulSoul007/alcove/actions/runs/47789250737)
at `512fb6b89963182ab6732c9fe9ec97cb37b9d61d` passed all 12. The commits differ
only by the guard and use the exact same fixture. Each original artifact and
all 976 tracked source inputs before and after were authenticated. The fixed
fixture confirmed unchanged model, decoded saved data and ciphertext, zero
Quick/page/window dispatch on rejection, and successful normal-Space restore.
Both runs also passed all 29 policy groups. These tests exercise actual
AppKit/BrowserStore with a controlled page backend; they do not run Chromium.

## Optimized retained-engine build

The final optimized Apple silicon app at
`512fb6b89963182ab6732c9fe9ec97cb37b9d61d` compiled and linked against
SDK 26.5 with empty compiler logs. All 353 frozen Git inputs, eight vendor pins,
12 packaged resources, 531 framework members and 16 native-image roles were
checked. Owner SHA-256:
`6e8132df24dbf0ecce06540c5e0e1925fb41c6bb23d3d44a091cbdcb0f9e24c4`.
The final compiler inputs differ from the earlier `c2c783a` build only by
the archive-preservation guard in `LinkOpenings.swift`. Its actual compiler
input and linked entry points were independently checked. The build uses the
retained engine and does not enable the derived identity
flag. Its real export trie has no new identity query, as expected.

Strict signature verification returned 1 for the unsealed development package. The staged vendor
framework matched its pin. No signing command was applied, and no app or
engine was launched. This build is not a
qualified installed Chromium download.

## Sidebar result and remaining work

The persistent-viewport experiment is not enabled in production. Its new
captured viewport comparisons remain invalid and actual captured page anchors
still lag native chrome, despite no WebKit size changes during the measured
toggle. Its original legacy checks scored 38/40 and 37/40, and the initial
ordinary control trapped before producing evidence. A separate
[ordinary paired regression](https://github.com/SinfulSoul007/alcove/actions/runs/47778584061)
completed all three cases at 35/40. Its 67 images and 964 source inputs were
independently verified; the earlier trap did not recur. Smooth sidebar
animation remains unqualified. The earlier
[sidebar checkpoint](2026-12-07-extension-access-and-sidebar-insets.md) retains
the settled-inset and prior animation evidence.

The modified Chromium framework still needs a full source build, final export
inspection and corresponding artifact receipts. The bounded local cache has
source overlays and reference files, not a full Chromium dependency checkout.
The selected local developer directory is Command Line Tools; the full Xcode
and Metal tools required by the upstream engine build are unavailable there.
An isolated build environment with those tools, the pinned dependency tree
and PGO data is required before that build can start. Then the matching host needs
legitimately signed disposable startup and normal/private browsing tests,
including original uBlock filtering, arbitrary extension behavior and the
new eligibility controls. Installed distribution, updates, confinement,
performance and energy, minimum OS and architecture coverage, live Easel,
selected-local-file restoration and remaining Arc feature parity are open.
Neither source checks nor controlled native fixtures establish those results.
