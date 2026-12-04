# Native Presentation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans.
> Work inline; the user authorized implementation and opted out of design questions.

**Goal:** Display actual native pages in the existing layout with distinct live
presentation and command authority, including pending close/quit dialogs.

**Architecture:** Internal profile presentation lease; session/table presentation
queries; actual engine source and revocable model presentation; NSView host in
BrowserUI. Preserve the current default WebKit path and gated Chromium entry.

**Tech Stack:** Swift/BrowserCore, AppKit/SwiftUI, pinned ArdiaCore.
**Spec:** ../specs/2026-12-04-native-presentation.md

## Global Constraints

- macOS14+, default WebKit entry; full browser goal unchanged.
- No host GUI/engine execution, no signing/runtime-protection bypass.
- Genuine signing/native runtime/visual/release qualification remain open.
- Do not edit compiler inputs while a compilation is running.

## Review Focus

- Transient storage or application changes inside native membership queries.
- Closing/quit presentation must not authorize commands or profile loads.
- Private retirement and late callbacks must not resurrect deleted resources.
- Native mounting/reparenting and stale SwiftUI dismantles across host ownership.
- Model attachment changes during view resolution and retained-view callbacks.

### Task1: Presentation authority

**Files:** EngineProfiles.swift, EngineApplication.swift, EngineWindows.swift,
EngineStoredPages.swift, PageBackend.swift; new scripts/EnginePresentationChecks.swift;
scripts/EngineWindowFixtures.swift and build.sh.
**Interfaces:** conservative EngineProfileAuthority/Provider presentation defaults;
internal lease.presentationProfile; PagePresentationOwner.isPageContextPresentable;
Session.presentationContext(for:); table.resolvePresentation(tabID:),
presentationBinding(for:); Application.observe/removeObserver for UI lifetime invalidation. Command context identities stay unchanged.

- [x] Add failing production Foundation checks and presentation-test mode.
  Run: bash scripts/build.sh presentation-test. Expected: missing APIs (RED).
- [x] Implement exact-lifetime presentation lease/session/table authority and
  closing-window command rejection; keep create/acquire/navigation guards strict.
- [x] Run presentation-test and stored-page/native-window/startup/profile/window/
  shared-navigation regressions. Expected: all checks pass, no native engine/apps.

### Task2: Source/model presentation

**Files:** ChromiumProfiles.swift, ChromiumPageBackend.swift, ChromiumStoredPages.swift,
BrowserPageBackend.swift; BrowserStoredPages.swift; new BrowserPagePresentation.swift;
scripts/BrowserStoredPageChecks.swift; verify-chromium-page-backend.py.
**Interfaces:** BrowserBoundPagePresentation(binding,view); source.presentation(...),
isPresentable(_:), pure monotonic presentationVersion and explicit initialParent; store.pagePresentation(forTabID:)
returns exact binding/attachment-scoped object with a revocable nativeView.

- [x] Add failing actual BrowserStore checks for display without command authority,
  scope/generation/attachment/shutdown and reentrant presentation resolution.
  Run stored-page-source-test --compile-only (host), actual test only in CI.
- [x] Add actual native provider/read-view/source implementation and model-only
  final guards without changing existing metadata/navigation semantics.
- [x] Compile actual engine adapters and complete consumer. Expected: terminal0,
  actual framework linked, no execution, all input hashes unchanged.

### Task3: Native pane mounting and qualification

**Files:** new BrowserNativePagePane.swift, BrowserUI.swift;
new scripts/NativePageHostChecks.swift; build.sh and chromium-profiles.yml.
**Interfaces:** NativePageHost.bind(_:ownerID:), unbind(ownerID:),
NativePagePane:NSViewRepresentable; exact host/binding ownership and view sizing.

- [x] Add failing native NSView checks on disposable CI for initial bounds,
  repeat/update/resize, competing hosts, revoked transfer, stale dismantle,
  unrelated subviews and foreign ownership. No host UI execution.
- [x] Implement authority-scoped mounting and route BrowserUI's native path.
- [x] Verify focused CI on macOS15/26 including actual WebKit baseline and real
  native compiler. Authenticate artifacts and worker source before/after.
- [x] Request fresh read-only review; reproduce/fix material findings; commit/push
  and record exact qualification plus remaining full-browser gates.
