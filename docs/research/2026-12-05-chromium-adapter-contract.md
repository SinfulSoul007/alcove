# Chromium stored-page adapter contract

The pinned ArdiaCore source `4a1798f6c0b6fed46834c88ca51e9c8c278074c2`
(Chromium `158.0.8127.88`) does not equate a host-created placeholder with an
initial navigation entry:

- `ardiacore_window.mm`, `openTab:profile:foreground:` explicitly navigates
  `about:blank` when given an empty URL, then marks the page made ahead.
- `ac_browser.mm`, `OnlyShowedBlank` recognizes one committed **noninitial**
  `about:blank` entry on a made-ahead page.
- `ardiacore_tab.mm`, `committedInitial` checks whether the committed entry is
  absent or `NavigationEntry.IsInitialEntry()`.
- `ardiacore_tab_navigation.mm`, `loadURL:userInitiated:` returns void;
  `navigationEntries` exposes separate `current` and `committed` flags.

These excerpts are retained under the investigation workspace's
`work/chromium-engine-spike/references/{launch-policy,accessibility-contract,popup-contract,navigation-contract}`.

`preparePage` now supplies explicit host-placeholder provenance to the stored-page
observation. Existing and adopted pages retain their own navigation. A document
commit cannot consume restoration; only a host-issued load does. The observation
retains the same policy when rebound during a move. While its placeholder is
still awaiting a real committed destination, its blank URL and title are omitted
from published metadata. A saved address and title therefore survive both an
already committed blank and a delayed placeholder commit. Metadata continues to
use the history entry marked committed rather than the provisional visible URL.

The load result records dispatch, separately from continued UI authority. For an
explicit request, `true` means the SDK call was issued, even if a synchronous SDK
callback revoked authority. `false` guarantees no SDK call. The existing initial
request exception remains: an already satisfied initial request returns `true`
without replay. The final caller validator runs before the policy marks the
request consumed and invokes the SDK. There are no native ownership getters or
failure returns after issuance; the controller separately checks its current UI
scope.

`scripts/ChromiumInitialNavigationChecks.swift` exercises the production policy
with literal SDK history snapshots and observable admission, issued URLs, and
published metadata. The compilable interface first produced behavioral RED:
4/15 checks passed, exit 1. Fresh implementation then produced GREEN: 15/15,
exit 0, with warnings treated as errors. This executes Foundation policy code
only, without importing AppKit or ArdiaCore or instantiating browser models.

After implementation, all BrowserCore sources emitted a fresh module, then all
`Sources/Browser/*.swift` files passed native `swiftc -typecheck` with SDK 26.5,
the pinned ArdiaCore header/framework, and the repository's ArdiaEngineServices
module. Both compiler steps exited 0 with no diagnostics. This was compilation
only; no native browser or engine executable was run.

The checks do not establish native engine behavior, signed runtime readiness, or
release qualification. Full browser model/controller tests remain assigned to
the qualified macOS CI lane; host verification is limited to Foundation execution
and native compilation.
