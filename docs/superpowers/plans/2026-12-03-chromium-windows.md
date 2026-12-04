# Native Chromium window implementation plan

> Execute inline with executing-plans and test-driven-development; request a
> fresh read-only code review before committing the implementation.

**Goal:** Connect native Chromium windows/pages to validated profile leases and
the shared page backend without dropping cancellation or private teardown.

**Spec:** ../specs/2026-12-03-chromium-windows.md

**Architecture:** Production Foundation generic window session, real ArdiaCore
surface and wrapper forwarding actual events. Keep the public WebKit preview.

## Task1: Production window session

- [x] Write failing checks for real ownership/lifecycle contracts using a controlled surface.
- [x] Implement multi-profile binding, actual page validation and event attribution.
- [x] Implement native tab/window close requests, cancellation and confirmed teardown.
- [x] Cover late acquisition, private release ordering and engine-stop revocation.

## Task2: Actual native surface and qualification

- [x] Implement actual ArdiaCoreWindow/Tab methods and native close notification/delegate events.
- [x] Connect the session to existing ChromiumPageBackend authority and native view access.
- [x] Extend actual compile/link gate; run focused and applicable existing model checks.
- [x] Fresh review, fix findings with observed regressions, and verify.
- [x] Commit/push, qualify model on macOS15/26 and native compiler, authenticate evidence.
- [x] Record remaining startup/UI/security/runtime/release gates without claiming completion.

Local evidence:43 window,44 profile and128 existing Foundation checks pass.
The actual native adapters compile/link against the pinned engine with53 inputs
verified unchanged. The complete current WebKit consumer compiles. Fresh review
found no remaining blockers after fixes, including owned deferred selection and
the download-close callback scope wrapper. No browser/native engine was executed
on the host. Native startup, mounting and normal runtime remain unqualified.

[CI run 47240930038](https://github.com/SinfulSoul007/alcove/actions/runs/47240930038)
passes 43 window and 44 profile checks on both systems, plus the actual native
compiler. All 592 worker source files match the exact diagnostic commit in all
three authenticated artifacts. See [evidence and limits](../../verification/2026-12-03-chromium-windows.md).

Keep the original full regression run47220182433 under observation. Its two
macOS26 full-suite job passed; macOS15 remains active. Do not restart because
observation expires. Full-suite artifact/source authentication remains separate.
