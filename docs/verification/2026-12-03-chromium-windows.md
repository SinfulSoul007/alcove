# Chromium window component verification

Implementation: `c20c7a52a6897f7dd30c83a806666490504978cc`.
CI diagnostic: `be4ddb79f64335ac8a154e44a4c07c1f92c3cfce`.
The diagnostic changes only `.github/workflows/ci.yml` to run the focused manual
workflow. All application sources and scripts match the implementation; the
feature branch retains the existing release gates.

[Run 47240930038](https://github.com/SinfulSoul007/alcove/actions/runs/47240930038)
completed successfully:

| Check | Result |
| --- | --- |
| Production window session, macOS 15 | 43 passed, 0 failures |
| Production profile pool, macOS 15 | 44 passed, 0 failures |
| Production window session, macOS 26 | 43 passed, 0 failures |
| Production profile pool, macOS 26 | 44 passed, 0 failures |
| Actual Chromium window surface/runtime, profile provider and page adapter | Compiled and linked; all four class symbols present |
| Compiler inputs | 53 match tracked source and pinned engine bytes |
| Worker source | All 592 tracked files match exact Git blobs, before and after checks, in all three artifacts |

The production session's controlled surface reproduces native callback ordering,
including a profile Browser's first background activation, deferred activation,
and callbacks that select a page in another window. The actual surface calls
ArdiaCoreWindow/Tab APIs, observes its exact native close notification, and
connects the session's authority to ChromiumPageBackend.

The checks cover multiple profile-backed Spaces, private separation, actual page
membership, native insertion/removal, cancellation and late acquisition, close
requests versus confirmation, shared private windows, session lifetime and
engine-stop revocation. Selection generations and the global native callback
scope prevent older or reentrant operations from replacing newer selections.
Unfinished private cleanup stays behind the previously qualified profile pool.

Fresh review findings were reproduced as failing checks before correction.
The final review found no remaining Core blockers; the download-close UI callback
was also placed in the global native scope before final native compilation.
Local verification passed 128 existing Foundation checks and compiled the
complete current WebKit consumer. No browser or engine executed on the host.

## Authenticated artifacts

| ID | Contents | Archive SHA-256 |
| --- | --- | --- |
| 15791478772 | macOS 15 model logs and source manifests | `1385a5e00ecec5b1720d1cf8bf325f6335fc6c78694947a6cbc3d15d1c1a5d0e` |
| 15791074063 | macOS 26 model logs and source manifests | `e00fef970160c6eaa0210f80f4b819e6e7dba55a56d75848504d8bae228f012e` |
| 15791686762 | Actual native compiler receipts/logs and source manifests | `cfb250826c6d26892646124726038bc35fac4b30c54c0b360575dbbfbd8bf78f` |

Archives match GitHub repository/run, byte-count and digest metadata. Every
recorded worker source hash was compared independently with its Git blob.
The jobs-list endpoint returned HTTP 502, so successful job status was verified
through GitHub Actions check runs in the exact run's check suite instead.
Downloaded code was not executed on the host.

## Remaining qualification

The public app still uses WebKit. These model/compiler checks do not qualify
normal Chromium execution or a native Alcove browsing window. Startup/run-loop
integration, UI mounting, URL/security migration, permissions, downloads,
media/fullscreen and extension UI remain to be connected and tested.

The future engine delegate must wrap native UI callbacks in EngineNativeEvents,
restore readiness correctly after cancelled quit, reconcile private teardown,
and shut down the profile pool when the actual engine lifetime ends. Genuine
matching-Team signing remains a custom-host runtime gate. The unresolved sidebar
visual tests and broader browser/release requirements are unchanged.

The separate full regression run
[47220182433](https://github.com/SinfulSoul007/alcove/actions/runs/47220182433)
completed on both systems. Its artifacts contain 4,437 pass assertions on macOS
15 and 4,434 on macOS 26, no failure lines, and all 580 source files authenticated.
See [page-backend evidence](2026-12-03-page-backend.md). Those regressions do not
qualify the separate visual release gates or the Chromium consumer runtime.
