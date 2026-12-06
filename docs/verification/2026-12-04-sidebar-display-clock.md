# Sidebar display-clock result: candidate rejected

This continues the full browser goal. It does not qualify a sidebar repair or a
public release. The shipping Sources/scripts/Resources/Info/Package remain identical
to the verified native-adoption checkpoint64408a5. Public main remains WebKit.

## Actual result

[CI47429513973](https://github.com/SinfulSoul007/alcove/actions/runs/47429513973),
source afd01e483e7e452e8fe2fb5469ac03d9ee6c9e27, completed six valid measurements
on disposable macOS26 ARM64/Xcode26.5/SDK26.5 workers. A successful diagnostic job
means the evidence is complete, not that every pixel check passed.

| Driver | Motion | Passed | Verdict | Stream PNGs decoded |
| --- | --- | ---: | --- | ---: |
| per-tick | translation | 39/39 | aligned | 41 |
| per-tick | resize | 33/39 | pixel-red | 42 |
| per-tick | coupled | 33/39 | pixel-red | 44 |
| display-clock | translation | 39/39 | aligned | 34 |
| display-clock | resize | 33/39 | pixel-red | 41 |
| display-clock | coupled | 33/39 | pixel-red | 41 |

Translation-only motion aligned under both drivers. Width-changing motion failed
right-edge coverage, actual right-anchored document pixels and the independent
ruler during both hiding/showing. Baseline, bottom alignment, settled endpoints,
real intermediate motion, live dirty document, selected-clock completion/timing,
privacy and other prerequisites passed. Fallback completion did not qualify a case.

The display-clock coupled hiding phase had29.6 capture-pixel maximum observed
right-marker displacement and28.8 for the ruler. During showing, nine frames
had no visible right marker; absence is recorded separately from displacement.
Different frame counts or offsets do not establish a performance improvement.

All six ZIP digests, all688 tracked worker files before/after, nine declared
runtime source inputs, actual signed QA executable and Info bytes were verified.
All249 original PNG hashes were authenticated; every coordinate and predicate for
all243 stream frames was independently recomputed. Three unique original baseline
and worst-drift PNGs were directly inspected. The other six PNGs are post-stream
stills. Full source/artifact/image receipts are archived outside the private SDD
workspace in ROOT/work/sidebar-display-clock-audit.

## Review and checks

One fresh review found four material measurement defects; each was reproduced
before one corrective pass:

- An immediate reversal now revokes queued work even at its current visible target.
  Missing request API RED became14 passing Foundation clock checks.
- A fallback cannot qualify a measured display-clock phase. Terminal source and
 0.279..0.35s timing are required; the pixel threshold remains exactly2 pixels.
- Images match the separate non-idle frame inventory one-to-one by phase/time,
  with actual captures in all three phases. Python10 tests had nine failing
  subcases before the fixes and all pass afterward.
- Direct native entry queries actual selected SDK/Xcode before AppKit allocation;
  an inherited SDK stamp does not authorize capture. Six Foundation checks pass
  after missing-API RED. Host capture remains refused; no native app ran there.

Both corrected driver consumers compiled with zero errors and unchanged inputs
before dispatch. The exact worker also passed10 Python tests,14 clock checks and
six runtime checks. The workflow's normal-motion setup was preserved from the
older control, guarded to the disposable worker. No second review was requested.

Deferred Minor: duplicate QuartzCore import in the diagnostic, with no functional
or compiler impact. Production CI was restored to its original bytes.

## Decisions and limits

- Test the newly inspected display-clock implementation against a same-curve
  contemporaneous control. Cost if wrong: another bounded experiment, not an app
  change. The measured candidate is rejected as a complete repair.
- Extract revocable clock/request and direct-runtime state into Foundation checks
  without host GUI execution. Native delivery still required actual CI evidence;
  all six cases supplied it. These helpers do not certify production integration.
- Preserve normal motion only in the disposable worker. Unsupported environments
  refuse before signing/capture and cannot be counted as pixel RED.
- Actual alignment/control reproduction and artifact authenticity are now resolved
  for this frozen diagnostic. Production spring/browser integration, Chromium,
  services/extensions/uBO, signing, real hardware and performance remain full-goal
  gates. The cost of extrapolating would be an unqualified public browser.

This rejects the tested clock as a complete WK width-change repair. It does not
prove that every possible WK embedding or another engine must behave identically.
No product patch follows, and the original consumer/sidebar release gate remains
open. A repeat of this unchanged clock, another background or endpoint-only
assertion supplies no new repair evidence. Continue the real engine/services and
remaining UI work with those gates intact; no new DMG is claimed.
