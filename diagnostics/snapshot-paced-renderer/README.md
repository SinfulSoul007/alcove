# Snapshot-paced whole-page renderer research

Throwaway feasibility experiment, not an Alcove app change. The legacy fixture,
renderer and resource contract remain unchanged. This renderer keeps one mounted
WKWebView and publishes complete snapshots of each requested intermediate
viewport into one owned CALayer. Native page geometry changes behind that image;
image, mask and native header publish in one transaction. Requests use actual
wall time, device pixel rectangles, one physical capture at a time and no backlog.
A late callback cannot release a different physical request.

The generated fixture changes only capture wiring, driver label, resource
telemetry, scope description and the explicitly separate `snapshot-paced-v1`
resource assertion. Original rendered-pixel, literal marker, responsive pattern,
document continuity, visible-position and real duration assertions stay intact.
Preparation includes initial image/layer/display-link staging and must be under
50ms. Endpoint capture plus next display-link retirement must finish within the
original 0.279–0.35s gate. A deadline is a failed candidate, even if the final
window is correct. Trace records request, reply and whole-image publication.

Resource contract: at most one physical request; at most two application-owned
images (published plus incoming), no retained history; successful requests equal
replies and publications; publications equal intermediate updates plus the
initial snapshot; one viewport resize per intermediate update; no discarded or
rejected frames in a qualifying run. Core Animation/GPU internal buffering is
not measured by this application-owned-image counter.

Compile only on the host:

```
python3 diagnostics/snapshot-paced-renderer/run.py --compile-only --driver snapshot-paced --pattern flat --output /tmp/alcove-paced-compile
```

Native execution refuses any runtime except a disposable GitHub-hosted macOS26
arm64 runner with actual Xcode26.5 and selected macOS26.5 SDK. No host GUI launch,
private API, permission prompt or production page is involved. Retain original
PNG/binary/source/runtime artifacts and inspect pixels independently.

Before any BrowserUI integration this needs successful flat and patterned
rendering, frame timing, real input, reentrant ownership, lifecycle/privacy and
multiwindow tests. Its fixture UUIDs do not supply real BrowserStore authority.
