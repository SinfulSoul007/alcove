# Local title cleanup — Core policy checkpoint

Only Task1 of the [implementation plan](../superpowers/plans/2026-12-05-local-title-tidy.md)
is complete. The controller, real on-device model, Settings/undo controls, native
integration checks and whole-component review remain open. No user-facing title
cleanup or new release is claimed by this checkpoint.

The pure policy creates bounded model input from a saved title and hostname,
rejects manual/unsupported/stale requests and unsafe or unhelpful responses,
changes only the saved pinned label and preserves its original for undo. Optional
metadata fields decode old documents with the opt-in disabled. Moving a tab to
Today clears the undo record; remaining browser unpin paths belong to Task2.

Tests first ran against empty interfaces in
[47549383806](https://github.com/SinfulSoul007/alcove/actions/runs/47549383806):
12 expected failures in13 new cases; all3 original Session cases passed. The
implementation passed all16 cases in47549754495. An additional under-limit
same/longer-name counterexample was added before the final full run.

The final [47550062987](https://github.com/SinfulSoul007/alcove/actions/runs/47550062987)
uses source`6e3ddbdfec0507bb1ce50c69e3bf826e1126b4cb` and passes16/16
BrowserCore XCTest cases,0 failures/unexpected failures. The original ZIP and all
803 tracked worker inputs before/after were authenticated against the committed
tree, with actual Xcode26.5 tools and individual XCTest outcomes. Artifact15945182665
has ZIP SHA256`b9434fc1bf9f7e76b952a90aab42b31b43b1856f89ed8ba992e17f9895c2be8c`.

The host SwiftPM launcher has a dyld BuildServerProtocol mismatch before tests;
no host toolchain files were changed. These results come from the actual hosted
full BrowserCore suite. They are not the full browser's runtime/native suite,
real model output, UI, engine, performance or release qualification.
