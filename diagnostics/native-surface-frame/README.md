# Native Chromium surface capture — compile-only research

A throwaway adapter for the pinned Ardia `ArdiaCoreTab.copyPicture` API. It is
not a consumer browser feature, transition controller or presentation callback.
No engine/native GUI code is run by its compile helper.

The implementation checks the exact tab, profile, window membership, private
mode, current scope, owner epoch, mounted native view, source parent geometry,
window frame/scale/key/visibility and expected device-pixel dimensions before
accepting an image. The existing8MP bound and physical request gate are reused.
Only the actual callback releases its request. A MainActor-owned pending object
keeps weak native references; its callback retains the CGImage across the actor
hop and consumes the result once. No provider state writes follow client code.

Compile/link with Swift6 complete concurrency checking and warnings as errors:

```
python3 diagnostics/native-surface-frame/compile.py --engine /absolute/path/to/authenticated/chromium-engine-spike --output /tmp/alcove-native-surface-compile
```

The helper requires the already authenticated pinned engine workspace and a
fresh output directory. It checks the public header against the full pinned Git
tree, engine bytes against the earlier compile receipt, and emits before/after
input hashes, actual compiler exit, library dependencies and explicit execution
flags. It neither signs nor launches a bundle nor changes vendor bytes.

The pinned native implementation uses `RenderWidgetHostView::CopyFromSurface`.
That is a rendered-surface copy, unlike WKWebView's software macOS snapshot path.
It is still **not evidence that a frame was presented** or that protected video,
WebGL, input, cancellation and frame timing work correctly in Alcove. No browser
source or public DMG uses this adapter. The upstream double-requestAnimationFrame
`ArdiaPageDrawWait` is layout evidence, not window-server presentation evidence;
its400ms timeout also exceeds the existing sidebar motion gate.

Before integration, use a legitimate normally signed custom host to measure
actual surface copies and full compositor-stream motion, including accelerated
content, every intermediate boundary, endpoint handoff, real input and scope
revocation. Existing original visual/time/private-data gates remain required.
The previously deferred signing requirement remains; no exception or signature
bypass was added by this experiment.
