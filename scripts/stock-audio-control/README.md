# Stock WKWebView audio visibility diagnostic spike

Standalone Swift AppKit/WebKit only: no BrowserCore, BrowserUI, SwiftUI, Alcove
classes, media-control overrides, private API, TCC requests, OS preference writes,
capture, signing identities, or credentials. The app directly owns
`NSApplication.run`; the Python driver launches its built executable directly and
reaps the actual child status. The QA bundle is ad hoc signed.

The runner builds only by default. **Never use its GUI-run option on the host
desktop.** GUI execution is for a disposable hosted Mac with a graphical session.

## Compile without GUI

From the repository root:

```sh
bash .superpowers/sdd/2026-11-30-sidebar-mini-player/stock-audio-control/run-stock-audio-control.sh --build-only
```

For a host whose selected SDK is newer than its compiler, pass an installed
matching SDK via `--sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`.
This only changes the compiler argument; it does not change developer selection.

## Run on a disposable hosted Mac

After the root agent copies this directory to `scripts/stock-audio-control` and
adds the suggested workflow, the exact run command is:

```sh
bash scripts/stock-audio-control/run-stock-audio-control.sh --run-on-disposable-mac --fixture scripts/EaselLiveMediaFixture.py --output scripts/stock-audio-control/artifacts/hosted
```

The output directory must be new and remain under the control directory. Do not
copy local `artifacts` or `__pycache__` into a tracked integration. The suggested
workflow uses the same macOS/Xcode labels as the reported hosted jobs; the root
agent should retain the repository's verified runner selectors if they differ.

## Inputs and observations

The original `scripts/EaselLiveMediaFixture.py` is used without modification. Its
HTML and one-second looping 220 Hz WAV (peak sample amplitude 1000/32768) remain
the fixture. The driver saves the actually served bytes and their SHA256 hashes.
No external site or downloaded media is used. All four cases load the identical
URL into a fresh default `WKWebViewConfiguration`, changing only its data store to
`.nonPersistent()` and adding passive event observers. All other WebKit defaults,
including the playback user-action setting, are retained and logged.

Each case uses a new visible key NSWindow, plain NSView, and WKWebView. The app is
explicitly foreground active. Cases run in this fixed order:

1. Volume 0, remains mounted.
2. Volume 0, removed from its superview and later remounted.
3. Volume 0.001, remains mounted.
4. Volume 0.001, removed from its superview and later remounted.

Volume is set on the owned HTML audio element before its initial page `play()`.
`muted` is left at the fixture's default and recorded. An initial fulfilled play,
decoded DOM state, and actual clock change must be established before a case can
produce a visibility observation. Initial DOM/native snapshots and genuine media
events are preserved even when setup fails. No native pause/suspend/resume API is
called at any point.

After the baseline, each case logs immediately before transition, immediately
after transition, then every ~220 ms for 14 intervals (~3.08 seconds). It then
remounts the original detached view (or stays mounted for the matched control),
observes five intervals, explicitly calls the original page's own `play()`, and
observes five more intervals. Thus retained DOM pause, automatic remount recovery,
and explicit page-play recovery can be distinguished without native media holds.
The one-second loop can wrap: every raw clock sample is retained. `clockChanged`
only describes a measured adjacent difference over 0.025 seconds; it assigns no
expected semantics to detached playback.

Each sample records actual DOM `paused`, `currentTime`, `readyState`, `ended`,
`muted`, `volume`, `duration`, `loop`, `networkState`, media error, document UUID,
`document.visibilityState`, `document.hidden`, and page performance time. Native
`requestMediaPlaybackState` raw/name and foreground/key/window/view attachment
are recorded separately, with the duration of the sequential DOM/native sample.
The user script only installs capturing event listeners and sends their values
to the host. Every real `play`, `playing`, `pause`, `timeupdate`, visibility, load,
buffering, and error event includes the browser's `isTrusted` value. Original
document identity must survive the transition and case end.

Foreground active/key/visible loss makes the observation incomplete, so it cannot
silently masquerade as the requested foreground experiment. Each WebKit callback
and page-play promise has a bounded deadline; initial setup is bounded separately.
The outer child deadline is 180 seconds, followed by bounded termination/reaping.

## Result interpretation

`receipt.json` contains full SHA256 input hashes (Swift, shell, driver, workflow,
README, and unchanged fixture), input immutability, source commit when available,
compiler/Xcode/OS/architecture, compile/sign commands and actual statuses, binary
and Info.plist hashes, served byte hashes, full observations-log hash, and actual
reaped fixture/app process results. The raw log preserves non-JSON WebKit/AppKit
diagnostics. Artifacts include the complete built QA app and compiler logs.

Child exit 0 means four cases produced complete observations. Exit 2 means setup
failed; exit 3 means later observations could not be completed. The runner exits
nonzero on setup, driver, timeout, input-mutation, or observation-completeness
failure. Neither process makes detached media playback continuing or pausing a
pass/fail criterion. `playbackSemanticsVerdict` remains `notAssigned`.

Diagnostic hypotheses, not conclusions:

- If stock volume 0 pauses after detach while 0.001 continues, inaudible-media
  handling is a candidate independent of browser production code.
- If both volumes pause only after detach, attachment/visibility handling is a
  candidate. The reported DOM/native disagreement may reflect distinct state
  definitions or stale native reporting; snapshots and events show its timing.
- If all stock cases keep advancing, investigate production view lifecycle and
  browser configuration differences using the same fixture inputs.
- If remount or page play recovers differently across volumes or OS versions,
  use the event/clock/native record to localize that transition before proposing
  any production or fixture change.

These observations do not establish physical audio-output quality or human input.
No original fixture, production source, index, ref, HEAD, or workflow is changed
by this preparation directory. Root alone chooses integration, dispatch, and any
production/fixture fix.
