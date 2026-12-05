# Sidebar compositor reference and capture feasibility

Investigated 2026-12-05. This changes the next rendering experiment; it does not qualify a repaired sidebar or a release. Application source remains the native-manager checkpoint `797a392a849bc39ab365b3e9444a401327f865fe`.

The existing minimal AppKit/WKWebView diagnostic already separated the problem from SwiftUI: translation passed, while changing the actual viewport width failed same-frame right-edge/ruler checks under both animation clocks. Reading actual public WK view settings in the VM then showed that `duringViewResize` redraw and top-left placement were already enabled. Adding those settings again has no supporting evidence.

## Visible Safari reference

In the dedicated VirtualMac, Safari 26.6.2 on macOS 26.6.2 opened an owned local page with a green field, fixed right/bottom markers, an independent horizontal ruler, visible viewport readout and a manually typed draft. The HTML is included beside this note. Page scale reported 1; viewport widths changed 1240 → 984 → 1240. The visible token and dirty draft stayed present.

Fourteen original TerminalMac helper JPEGs were retained locally with SHA-256 hashes: one baseline, six showing frames and seven hiding frames. They are sparse helper observations with request/response timestamps, **not presentation timestamps or an every-frame stream**. The helper's latency and sampling cannot establish browser speed or absence of unsampled defects.

Both directions contain overlapping old/new readout and input positions. During showing, the readout already reports final width984 while the sidebar is intermediate. The right marker and ruler remain at capture coordinates1229 and1081 in these samples. This supports investigating a blend of endpoint layouts. It does not identify Safari's private implementation or prove that a particular public API reproduces it.

![Derived Safari readout contact sheet](sidebar-reference/2026-12-05-readouts.png)

![Derived crop showing overlapping layouts during hide](sidebar-reference/2026-12-05-hide-overlap.png)

These PNGs are derived crops/contact sheets of the preserved JPEGs. Native Safari has a like-colored border, and markers interrupt green spans, so the green-run extent is not an exact WK view frame. No existing pixel threshold was changed.

## Owned endpoint-capture probes

Four throwaway native probes were compiled on the host without execution, then run through visible TerminalMac controls. They refuse GUI execution outside the disposable VirtualMac. Each uses a fresh nonpersistent owned WK page, retains its token and dirty form, checks image dimensions and actual marker pixels, closes its own window and exits. They create no browser-profile or Keychain data.

| Probe | Samples | Observed request times in this VM | Result |
| --- | ---: | --- | --- |
| WK snapshots after screen updates, first sequence | 3 | 42.500, 474.641, 9.170 ms | Endpoint checks passed, exit0 |
| Same API, five resize roundtrips in one new process | 11 | median2.365 ms, maximum472.697 ms | All endpoint checks passed, exit0 |
| `afterScreenUpdates=false`, unchanged checks | 11 | median2.170 ms, maximum474.709 ms | All endpoint checks passed, exit0 |
| Own-window compositor capture of a stable page | 5 | first144.083 ms; later27.917–31.679 ms | All crop/state/marker checks passed, exit0 |

These are small, differently shaped local experiments, **not a comparative benchmark**. WK sequences change viewport width; the own-window sequence captures one stable viewport after300ms of page readiness. The figures establish a latency concern, not a ranking or a guarantee. Neither WK setting removed the observed early delay. Any production preparation needs a finite deadline and a safe late-result path.

The own-window probe uses only `SCShareableContent.currentProcess` and an exact process/window match, then `SCScreenshotManager` with a desktop-independent window filter. Apple SDK26.5's `SCShareableContent.h` documents that the current-process route supplies content accessible without TCC consent and is available from macOS14.4. The probe requests no capture permission and confirmed unchanged permission state for every sample. This does not change Alcove's minimum OS or qualify that route on all supported releases.

The actual native window measured1000×682 points, not a hardcoded titlebar height. Its capture was2000×1364 pixels; the actual converted web rect cropped to `{16,128,1448,1220}`. Right, ruler and bottom pixels matched their independent DOM calibration. The first launch failed before capture because its executable and output folder shared a name; only the launcher path was corrected, preserving the first failure and the unchanged source.

API references: [WK snapshot configuration](https://developer.apple.com/documentation/webkit/wksnapshotconfiguration), [pending-update behavior](https://developer.apple.com/documentation/webkit/wksnapshotconfiguration/afterscreenupdates), [individual-frame capture](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager).

## Next experiment and integration constraints

Prototype one temporary, unscaled old frame over the **same live page**, with one final viewport resize and animated clipping/position/fade. Compare it with the existing coupled-width control and keep the original right/ruler/bottom predicates. Add a responsive pattern so a flat background cannot conceal missing page content. Do not wait indefinitely for a new page image, clone/reload the document, or silently call a nonanimated fallback an animation success.

A candidate must bound capture preparation, pixel memory and outstanding native work; revoke late results on new requests, input, source/document/mount/geometry changes, hiding, sheets or teardown; and release its image after completion or cancellation. Public own-window capture works with native views independently of the selected engine. WK capture may remain useful on the WebKit path and older supported systems; provider choice requires the prototype, not the timing table alone.

Current production code animates SwiftUI content padding in `BrowserUI.browserBody`; `EdgeToEdgeWebHost` and `NativePageHost` fit their live children to changing bounds. A later integration must coordinate these layers and preserve fullscreen, split views, reader/recovery/protection overlays, mounted ownership and actual input routing. A standalone prototype cannot certify those behaviors.

Raw helper frames, source hashes, timing readouts and throwaway probe sources are retained in the Codex workspace's `work/browser-reference-recon`. No shipping application code, existing test contract, signing state or public DMG changed. Full browser, marketplace/uBlock, genuine native runtime, performance/platform and release requirements remain open.
