# Native Application UI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans inline. Steps use checkbox (`- [x]`) syntax.

**Goal:** Connect actual engine readiness/cancellation/shutdown to Alcove application UI.

**Architecture:** AppKit application delegate proxy defers host creation; actual engine adapter composes it with required services and URL/argument callbacks. Existing AppDelegate keeps normal/private window orchestration.

**Tech Stack:** Swift/AppKit/BrowserCore, pinned public ArdiaCore.

**Spec:** `docs/superpowers/specs/2026-12-04-native-application-ui.md`

## Global Constraints

- macOS14 minimum; canImport(ArdiaCore) actual adapter; publicmainWK.
- No host GUI/app/engine execution, fake identity, HR/LV/sandbox downgrade.
- Helpers create no app UI; all UI creation/cleanup leaves native delivery.
- Same immutable native engine and exact registered primary ownership.
- PendingURL bounds64/16384UTF8each/1048576total.
- Navigation/profile/security/services/runtime/release remain separate gates.

## Review Focus

- Shutdown or quit arriving between queued start and reentrant host factory.
- Native cancellation after physical window closure or a queued positive output reply.
- Quick-only saved sessions must retain metadata without creating WK windows.
- Foreign app delegate/menu ownership changes during engine lifetime.
- Run return without shutdown callback must clean synchronously and not query a dead engine.

### Task 1: Application UI proxy and host cancellation

**Files:** Create `Sources/Browser/BrowserApplicationUI.swift`, `scripts/BrowserApplicationUIChecks.swift`; modify `BrowserAppDelegate.swift`, `PageOutputTermination.swift`, source check runner/build scripts and shared test fixtures.

**Interfaces:**
- `BrowserApplicationUI.init(role: EngineProcessRole, isReady: @escaping @MainActor () -> Bool, makeHost: @escaping @MainActor () throws -> AppDelegate, consideringQuit: @escaping @MainActor () -> Void, failed: @escaping @MainActor (Error) -> Void, openURLs: @escaping @MainActor ([URL], AppDelegate) -> Void, launchArguments: [String] = [], openArguments: @escaping @MainActor ([String], AppDelegate) -> Void, menusChanged: @escaping @MainActor () -> Void = {})`.
- `engineDidStart()`, `engineQuitCancelled()`, `engineWillShutDown()`, `engineRunReturned()`; read-only `phase`, `host`, `startupFailure`; `isReservedKey(key:unshiftedKey:modifiers:) -> Bool`, `isReservedKeyEvent(_:) -> Bool`.
- `AppDelegate.captureNativeTerminationCancellation() -> UUID`,
  `finishNativeTerminationCancellation(_:)`, `nativeTerminationCancelled()`; idempotent `applicationDidFinishLaunching`; held termination closures/generation.
- `PageOutputTermination.detachDecision() -> () -> Void` separates cache revocation
  from presenter cleanup; `cancelDecision()` abandons a superseded native attempt without replying or cancelling accepted IO.

- [x] Write existing-API Quick-only startup regressions, compile-only locally and observe behavioral RED on disposableMac before production edits.
- [x] Expand tests for the exact new interfaces/lifecycle cases; observe missing API compile RED, labeled accurately.
- [x] Implement proxy, identity restoration, readiness/deferred events/bounds/menu classifier. Add quit cancellation/generation/held-close cleanup and no-WK Quick guard with native primary startup.
- [x] Reuse actual output fixtures for accepted-IO cancellation/stale-reply checks. Preserve all prior source and output assertions.
- [x] Compile local source-only, execute source/WK/fullscreen/output regression checks on macOS15/26; expect all old+new assertions with0failures.

### Task 2: Actual Chromium engine-event composition

**Files:** Create `Sources/Browser/ChromiumApplicationUIEvents.swift`; modify `ChromiumApplicationRuntime.swift`, compile verification and documentation.

**Interfaces:**
- Consumes Task1 BrowserApplicationUI.
- `ChromiumApplicationUIEvents.init(runtime: ChromiumApplicationRuntime, makeServices: @MainActor (BrowserApplicationUI) throws -> any ArdiaCoreEngineDelegate, openURLs: @escaping @MainActor ([URL], AppDelegate) -> Void, openArguments: @escaping @MainActor ([String], AppDelegate) -> Void) throws`; all engine protocol methods forwarded to services except lifecycle composition/menu reservation.
- `ChromiumApplicationRunLoopObserving.engineRunReturned()`; runtime notifies it after authority revocation on every exit.
- `ChromiumApplicationRuntime.reportUIStartupFailure(_:)` routes only startup UI failures through the existing fatal startup path.

- [x] Implement actual composition with delayed native primary provider/AppDelegate factory, required services, preserved deferred launch args, guarded reserved-shortcut notification. No NSApp.run or second engine loop.
- [x] Compile/link actual complete Chromium consumer with pinned framework; expect3stages0/allnewSourcesincluded/unchanged inputs; no engine execution.
- [x] One fresh whole-change review; material findings get one observedRED→GREEN fix pass. Authenticate exact CI inputs/artifacts and push development checkpoint with remaining gates explicit.
