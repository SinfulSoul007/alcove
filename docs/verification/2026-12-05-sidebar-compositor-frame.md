# Sidebar frame experiment verification

Outcome: rejected capture approach, no production integration. Native cancellation
and layout state are tested; animated render qualification remains false.

## Evidence

- Foundation46PASS/0FAIL; Python7tests/0failures; host native compile0 only.
- Real WKWebView reentrant setter regressions:0b69566,18checks/16PASS/2FAIL,
  authenticated run47522437940 and original artifact15932719987.
- Native GREEN93d71fa:18PASS/0FAIL/exit0, run47522893456;
  all5ZIPs/770 worker files and522 stream frames+4stills authenticated/decoded.
- Follow-up954ec99142d404438ccddd6d09ec359b402c47e3, run47524071741:
 18PASS/0FAIL native; all5ZIPs/771 worker files and447stream frames+4stills
 authenticated/decoded. Both controls valid pixel RED; both candidates miss the
 unchanged50ms preparation budget. Neither candidate qualifies as animated.

| Original follow-up archive | Artifact | SHA256 |
| --- | --- | --- |
| Native |15933944575|`fbd54985a02551baed80e3fdf80a1d143ac956cb7e885f13cfd36b617624b883`|
| Control flat |15934880595|`8154ed10b7513b3772e1cd083b10db5b49d5a3e23b835a1d3d00036b0bf15706`|
| Control pattern |15934536895|`706cb3a20e734af3ce18eeb75e7bf812e5abaa5a7b480034a220c28ed5d5416a`|
| Candidate flat |15933434852|`a363ef8f707b355ceb8a64aa53b9b74dda79fdbf4c889d96a7b4b01c1c024fcb`|
| Candidate pattern |15934546115|`dfd7017a403157b01a9059a50987110cb83df0c543e8057e05988a4b8adc25d6`|

Every ZIP digest was checked against GitHub metadata; every worker input was
checked against the exact committed git blob; executable/Info digests, selected
runtime, own PID/window, native exits and every original PNG were checked.
The original independently written decoder was preserved unchanged; responsive
pattern decoding is additional. All original2px predicates remain unchanged.
The strict rejection verifier authenticates failed evidence and leaves all
animated/production qualification flags false. No unchanged whole-browser suite
was repeated: production Browser Sources remain at the already verified797a392.

## Decisions and limits

The registered CI entry is temporarily used for isolated dispatch and restored
at component finish; no main-branch workflow changes are published. The fixture
colors move away from observed filtering overshoot while keeping every acceptance
range unchanged. The failed own-window approach is retained solely for
reproduction, rather than being integrated or widening its deadline.

[Measured report](../research/2026-12-05-sidebar-compositor-frame.md) records the
negative result and next provider comparison. Full browser work remains active;
actual BrowserUI input/ownership/fullscreen/Reader/split/Peek/private profiles and
Chromium runtime/signing/marketplace qualification remain separate work.

## Final review and one fix pass

One fresh read-only whole-component review completed at70b0e1d. Six Important
findings were accepted; the input-mask issue was regraded Important because a
release/drag/key-up can change the page while an old image remains visible.
One material fix pass followed; there was no re-review.

- Warmup classifier: actual missing-warmup RED, then8/0 tests. Successful,
  applicable, nonretained warmup with separately recorded finite duration is
  required before animated candidate qualification.
- Artifact auditor: duplicate case matrices, stale extracted receipts and
  duplicate ZIP members reproduced against copies of real original archives.
  Fresh extraction and exact native+4case+artifact/job identity checks pass4/0,
  including the default full-audit path. Original archives were not modified.
- Native baseline172a899:27checks/18PASS/9FAIL. The five ownership/layout cases
  and key-up/modifier events reproduced; initial synthetic mouse receiver routing
  was insufficient. A real AppKit monitor boundary fixture replaced that assertion.
- Native7f8b82b/run47530437087:27checks/23PASS/exact4inputFAIL, original
  artifact15937056762 SHA256
  `4d62c93cd3e7e31d5a4fdb286f4657d2d101b467b80013cfbe16f29fc92f6b32`.
  Reversal, overbudget layout, reparenting, offscreen cleanup and A→B→A owner
  revision were green; all four real registered event handlers remained absent.
- Native9281119/run47530929521:27PASS/0FAIL/exit0. Each real registered
  mouse-drag, mouse-release, key-release and modifier event now drops the overlay
  before returning the original event once. This tests the monitor boundary;
  synthetic mouse delivery to an actual webpage is not claimed.

The controller now settles both live view and clip on equality, applies valid
layout above the capture pixel budget without requesting pixels, requires a
fresh owner revision on every document/mount/layout transition, permits writes
only to its exact owner/hierarchy, and releases image/display state on revocation.
Owners must supply a stable revision and rotate it even on A→B→A restoration.

Final native artifact15936874472 SHA256
`700a27512bfb2c6965b31a89b1d4186d662504aefa75992bbf28063fd961cc3b`.
All5 final archives/772 worker files/binary/Info and402 stream PNGs were freshly
authenticated/decoded. A separate one-off inspection decoded all4 final stills
and checked their metadata, source PID/window, timing and original2px markers.

Final local suite:46state/0,8contract tests/0,4artifact regressions/0. Final real
native suite:27/0. Actual render qualification is still false: controls flat33/6
and pattern36/6 are valid pixel RED; candidate flat35/6 of41 is invalid despite
43.397/40.173ms preparation, and candidate pattern31/13 of44 is invalid after
both preparation deadlines. Native invariants passing do not fix page painting.

Production CI is restored byte-for-byte from9d7c992 at finish. The reviewed
experiment is retained on its diagnostic branch; the worktree remains available.
The browser goal is active and no release or production integration follows.

## Rulings made, in order

1. Use the registered CI entry temporarily for isolated dispatch; GitHub cannot
   dispatch the new unregistered workflow from this branch. Cost: branch CI stays
   diagnostic until restoration; main is unchanged.
2. Move fixture colors inside the unchanged acceptance range after actual
   filtering overshoot. Cost: a still-unsuitable fixture would remain invalid;
   the corrected baselines passed and originals were preserved.
3. Finish the own-window experiment as rejected instead of widening its deadline
   or integrating it. Cost: a potentially optimizable path is deferred.
4. Production BrowserUI/private profiles/fullscreen/Reader/split/Peek/Chromium/
   signing/release remain separate integration gates. Cost: integration defects
   may remain; the full browser goal stays active.
5. Another provider requires the same stable-viewport measurement. Cost: an
   extra experiment; unmatched old probes cannot support a speed claim.
6. Restore registered CI after the one fix pass. Cost: temporary diagnostic-only
   branch CI during verification, now resolved.
7. Require an owner revision rotated on every source/mount/layout transition,
   including restoration. Cost: integration must bind real owner generations;
   a caller violating this contract can still expose stale pixels.

## Deferred minors

- A duplicate callback after acceptance can end its own animation early. The
  default provider completes once; an unexpected duplicate can cause a jump.
- The generic repeatable auditor hashes stills but does not decode their pixels
  and metadata. The reviewer independently inspected8 prior stills and the author
  separately inspected4 final stills; generic future coverage is deferred.
