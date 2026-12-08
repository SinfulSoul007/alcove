# Native Startup Window Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Create an owned Chromium startup window before saved profile metadata is available, then bind exact profiles without changing its identity.

**Architecture:** Add a synchronous, empty startup-session factory to the existing engine application and session. Reuse all binding, close and shutdown behavior; expose the factory through the actual native runtime.

**Tech Stack:** Swift, Foundation, AppKit, pinned ArdiaCore public API.

**Spec:** `docs/superpowers/specs/2026-12-04-native-startup-window.md`

## Global Constraints

- macOS 14 minimum; actual native API remains behind canImport(ArdiaCore).
- Create no profile or page, and make no profile-provider calls at startup.
- Privacy is immutable; no guessed default storage or WebKit fallback.
- Only a running browser may create it; helpers, pending quit and shutdown refuse.
- No engine-mutating creation inside native callback delivery.
- Preserve confirmed-close ownership and cancellable quit behavior.
- No signing, library-validation, hardened-runtime or sandbox bypass; no host GUI.
- Public entry remains WebKit until the remaining native browser gates pass.

## Review Focus

- Metadata arriving after the startup window closes cannot revive it.
- Reentrant factory events cannot leak an untracked physical window.
- Private startup never opens a regular profile until an exact parent is supplied.
- A cancelled close or quit retains the same window and owner UUID.
- Native callbacks cannot reenter the engine's tab-strip/window mutation scope.

---

### Task 1: Profile-free owned startup session and native factory

**Files:**
- Modify: `Sources/BrowserCore/EngineWindows.swift`
- Modify: `Sources/BrowserCore/EngineApplication.swift`
- Modify: `Sources/BrowserCore/EngineProfiles.swift` (profile-free readiness and lifetime checks)
- Modify: `Sources/Browser/ChromiumApplicationRuntime.swift`
- Test: `scripts/EngineApplicationChecks.swift`

**Interfaces:**
- Consumes: existing `EngineWindowSession.bind(_:) async throws`, profile pool and native surface factories.
- Produces: `EngineApplication.createStartupWindow(isPrivate: Bool, makeSurface: @MainActor () throws -> Surface) throws -> Session`.
- Produces: `EngineWindowSession.createStartup(isPrivate: Bool, pool: EngineProfilePool<Provider>, onCreated: (@MainActor (EngineWindowSession) -> Void)?, makeSurface: @MainActor () throws -> Surface) throws -> EngineWindowSession`.
- Produces: `ChromiumApplicationRuntime.createStartupWindow(isPrivate: Bool, contentRect: NSRect) throws -> ChromiumWindowRuntime`.

- [x] Write failing startup checks using the new factory: no provider access,
  immutable privacy, exact later bind with stable owner, invalid registration,
  close/cancel, quit/cancel, stopped/helper delivery guards, delayed bind and
  reentrant failed construction. Run and retain the observed RED.
- [x] Implement empty session construction and application ownership with the
  existing close lifecycle. Keep existing bound factories' semantics intact.
- [x] Add the actual native wrapper; no entry activation or native URL loads.
- [x] Run `bash scripts/build.sh engine-application-test`, expecting all checks
  passing. Run `engine-window-test`, `engine-profile-test`, `presentation-test`,
  `stored-page-test`, `engine-native-window-test` and `page-retirement-test`.
- [x] Compile actual pinned Chromium consumer and default consumer without host
  GUI execution. Verify compiler inputs are unchanged during each invocation.
- [x] Request one fresh whole-change review, resolve material findings with
  regression evidence, then commit and push a scoped development checkpoint.
- [x] Run the focused existing CI on macOS 15/26 and authenticate results. Record
  actual runtime and broader browser/release gates as unqualified.

Expected: Foundation checks pass with no failures; compiler stages exit zero;
focused CI confirms its own scope. No claim of live native browser qualification.

Development checkpoint: `5d048540392b50bab209a125c2ce050866b44f13`, pushed on
`feature/chromium-startup-window`. Exact-source diagnostic
`491ea0991b71646c56df2f826cfeaf20c4ee69e3` changes only the workflow. Focused
CI run `47341323967` completed successfully: all five focused jobs, 325 Core and
127 browser-source plus 15 real WebKit and 15 fullscreen checks per OS. All five
archives and 643 worker source files per job were authenticated. The existing
full regression run is not restarted. See the verification document for scope.
