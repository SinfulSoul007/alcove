# Whole-frame paced rendering — next prototype design

Status: proposed throwaway prototype; no execution or performance claim.

The fixed-live-viewport/single-old-bitmap approach was rejected after original
screen pixels showed duplicate draft fields and a bottom marker at the source
layout's horizontal position. Changing masks cannot make two responsive layouts
become one. The browser needs one complete layout per visible frame.

## Rendering flow

Keep the same mounted live WKWebView, document, profile and unsaved draft. Capture
one accurate initial viewport within the existing 50 ms preparation deadline.
Use one owned bitmap CALayer to cover the entire currently published viewport,
with an owned rectangular mask and a fixed native container. No mixed old/live
pixels inside the published viewport. The actual WebView remains behind it.

For each display-link opportunity, if no request is in flight, calculate the
intermediate rectangle from the same 0.28 s linear curve and snap it to device
pixels. Set the native WebView to that rectangle, keeping the last published
image and clip visible. Take a public WK snapshot after pending screen updates.
Validate the exact source, operation, scope, owner epoch, native viewport, window,
scale and pixel dimensions on callback. Publish the complete new CGImage, bitmap
rectangle, mask rectangle and chrome together in one explicit transaction.
The next request uses the current time, so slow frames do not accumulate work.

A new bitmap atomically replaces the previous bitmap; never crossfade layouts,
stretch an image, fill unpainted regions or place old-page fragments over a new
page. At the endpoint, finish on a real display-link callback after the final
rendered endpoint has been published. Release the overlay only when the native
view matches that endpoint. An exact completion policy needs native evidence.

## Authority and bounds

Use mandatory current scope and owner-generation getters; callers must rotate
them for document, profile, mount and layout ownership changes. Check them before
and after every potentially reentrant native setter and before publication.
All eight existing scope fields remain significant. A stale callback releases
only its own physical lease and never clears or changes a successor.

Permit at most one physical snapshot in flight. Logical cancellation cannot free
a physical lease before the real callback. One published CGImage and one incoming
CGImage are the maximum retained rendered frames; retain no history or extra
copies. Keep the existing pixel cap. Images remain memory-only in a real app.
Clear owned image contents on revocation/input/window retirement; never rewrite
a borrowed successor view. No private API, process-name lookup or permission
change. A timeout/mismatch takes a bounded immediate fallback and cannot qualify.

The old implementation's one-total-capture/one-live-resize limits describe its
rejected static-layout technique. The new renderer necessarily resizes/captures
each published viewport. Give it a separately named contract: single physical
request in flight, at most two retained images, counted requests/replies/
discards, and no document or mount replacement. Keep the legacy contract intact.
This change must not alter or weaken any rendered-pixel or visible-motion gate.

## Evidence required

Reuse the actual owned native page and compositor stream. Preserve every
original coverage, literal right/bottom/ruler offset, pattern, distinct visible
intermediate-position and time predicate. Preserve unit zoom, dirty input, page
token, permissions and original PNG retention. Apply the stricter independent
header/page left-boundary check to every stream frame. Add evidence that only
one draft field is displayed; do not accept the duplicate-field images as a fix.

Record actual per-frame request, reply and publication time/rectangle so delayed
frames and large jumps remain inspectable. Passing the minimum position count
alone is not a Safari-speed or smoothness benchmark. The flat and responsive
patterned cases must both be exercised. Original archives, source inputs before/
after, exact compiled sources, binary/Info/runtime and independently decoded
pixels remain required. Host compile only; native execution solely on the
qualified disposable runner. Do not integrate into BrowserUI until supported
by actual rendering and lifecycle/input/privacy evidence.

The VM display question remains pending. Restore native VM observation when
possible; this design does not replace real browser window tests.
