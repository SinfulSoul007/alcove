# Same-page stable capture API comparison

Status: prepared throwaway research; native results pending. Full browser goal active.

Compare public WKWebView.takeSnapshot(afterScreenUpdates=true) with exact own-window
ScreenCaptureKit capture in the SAME process, unchanged724x610 viewport, original
nonpersistent page, dirty draft and live canvas. Six requests per provider; first
call of each API labeled cold, subsequent order counterbalanced. Time includes
CGImage preparation. No resize/navigation or retained screenshot cache.

Both APIs must preserve actual window/frame/scale and document identity. Validate
literal right/ruler/bottom CSS markers within2pixels, native output dimensions and
liveness. Keep every original PNG, timings, binary/Info/source hashes and all worker
input hashes. Independently decode captured bytes after the run. Only the exact
current-process window is accessible; no permission request or other app data.

Guard actual disposable hosted macOS26 ARM64, Xcode26.5/SDK26.5 before AppKit; host
compile only. Native45s and wrapper60s bounds. Reuse already reviewed public capture
provider and immutable runtime guard. The temporary registered CI entry will be
restored at research finish. Production Sources and default browser behavior stay
unchanged. No benchmark, general latency guarantee or animation qualification
follows this stable-viewport probe; any provider choice needs the original motion
and pixel checks before actual BrowserUI integration.
