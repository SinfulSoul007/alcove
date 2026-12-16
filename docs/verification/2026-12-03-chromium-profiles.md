# Chromium profile component verification

Implementation source: `17cb9fe1f1267be2ba2ab0895a1d7c0249a6832e`.
CI diagnostic source: `c10ddcabe81450901608bd04a7512b13b069d126`.
The diagnostic changes only `.github/workflows/ci.yml` to run the focused manual
workflow. All consumer sources and scripts are identical to the implementation.
The feature branch retains the existing release gates.

[Run 47233899872](https://github.com/SinfulSoul007/alcove/actions/runs/47233899872)
completed successfully with these results:

| Check | Result |
| --- | --- |
| Production profile pool model, macOS 15 | 44 passed, 0 failures |
| Production profile pool model, macOS 26 | 44 passed, 0 failures |
| Actual ArdiaCore profile provider and page adapter, macOS 26 | Compiled and linked; both symbols present |
| Compiler input authentication | 51 inputs match tracked source and pinned engine bytes |
| Worker source authentication | All 586 tracked files match the exact Git commit, before and after checks, in all three jobs |

The model controls asynchronous provider callbacks while exercising the actual
production pool. It covers coalescing, cancellation, stale and duplicate results,
exact storage/private scope, destruction, parent ownership, incomplete native
release, eviction and shutdown. This is not an emulated extension runtime.

Fresh review identified a native release no-op, duplicate-result cleanup and
late-shutdown retention. Each was reproduced by failing checks before its fix.
The final read-only review found no remaining blockers in this component.
Local verification also passed 128 existing Foundation checks and compiled the
complete current WebKit consumer. No browser or engine ran on the host.

## Retained evidence

GitHub artifacts are identified by ID and archive SHA-256:

| Artifact ID | Contents | SHA-256 |
| --- | --- | --- |
| 15788875163 | macOS 15 model log and source manifests | `6033da1b0fb755d4ab3263e6c3940be7704855ae0175268d070016f6b6fad435` |
| 15787976001 | macOS 26 model log and source manifests | `fd99b807f80a7c11dd226feb5e6edf69167935a8ebab30839c6306eeff700190` |
| 15786609188 | Actual native provider compiler/input receipts and source manifests | `35c9c2913cc385eae93f5321f8a98d705cc8797d0dc7d1606496bbb33d2a5936` |

The downloaded archives were authenticated against GitHub's repository/run,
byte count and digest metadata. Their source manifests were independently
compared with the exact Git blobs. Downloaded code was not executed on the host.

## Limits and remaining work

The public app remains WebKit. This component has not started Chromium or
qualified real native profile creation, private-session teardown or browsing
inside an Alcove Chromium window. The later coordinator must reconcile retired
private profiles after native window closure, including engine-owned windows,
and shut the pool down when the engine lifetime ends.

Startup/run-loop integration, native window/page mounting, URL/security checks,
permissions, downloads, media/fullscreen and extension UI still need migration
and normal runtime qualification. Matching-Team signing remains a custom-host
runtime gate. Sidebar visual defects and the broader release requirements remain
open. The separate full browser regression run
[47220182433](https://github.com/SinfulSoul007/alcove/actions/runs/47220182433)
was still running when this component's evidence was recorded.
