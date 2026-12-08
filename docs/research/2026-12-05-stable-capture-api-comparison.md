# Same-page stable capture API comparison

Status: stable comparison measured and authenticated. Full browser goal active; motion qualification pending.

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

## Measured result

[Run47532913885](https://github.com/SinfulSoul007/alcove/actions/runs/47532913885)
at3ac4f6bbf8b30d92f03e0cb08904f3d43e5f1d74 produced12 accurate original PNGs.
Original artifact15937777801 SHA256
`3d51d50a7e86a7212559d167b62513812cb1cc97be8e342128defa95f34e2a21`;
775 tracked worker files before/after, actual binary/Info and all12 PNGs were
independently authenticated and decoded. Same window/frame/scale/viewport/token,
genuinely dirty draft, advancing canvas and unchanged permission state throughout.

| API | First API call | Warm median (5) | Warm maximum | Requests under50ms |
| --- | --- | --- | --- | --- |
| Exact own-window |376.119ms|28.005ms|82.836ms|4/6|
| WK snapshot |15.748ms|2.442ms|7.935ms|6/6|

This is one stable owned-page workload, not a general benchmark or motion result.
API order was recorded and counterbalanced after the first calls. Timing includes
CGImage preparation but excludes PNG export/marker inspection. The old screenshot
comparison with different resize workloads is not used to rank these providers.

Decision: test WK snapshot as the old-frame provider in the SAME sidebar-motion
fixture. Keep the reviewed controller and original pixel/motion predicates; a
quick image alone cannot qualify animation. The engine-independent own-window
path and actual Chromium integration remain separate work. CI is restored after
this research checkpoint; no production Source or release changes.
