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

Final whole-component review: pending.
