# Native Window Root Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans.
> Implement inline; the user authorized continued work and opted out of design questions.

**Goal:** Select the browser engine before services start and mount the complete
existing UI inside the actual native window host without replacing engine ownership.
**Architecture:** Immutable store role and WK-only boundaries, generic AppKit root
controller, then typed ChromiumWindowPresentation consuming the real runtime.
**Tech Stack:** Swift/BrowserCore/AppKit/SwiftUI, pinned ArdiaCore.
**Spec:** ../specs/2026-12-04-native-window-root.md

## Global Constraints

- macOS14+, current default WebKit entry and full browser goal unchanged.
- No host GUI/engine execution or signing/protection bypass.
- Do not modify compiler inputs while a compilation is running.
- Native entry/release remains gated on complete runtime/feature/visual qualification.

## Review Focus

- Private/group roles inherited before any WK object can be constructed.
- Wrong-engine operations must fail before data or publication side effects.
- Engine root/content/delegate and foreign child ownership during mount callbacks.
- Stale root teardown, owner changes and retained weak registry entries.
- Startup/source attach and confirmed close/shutdown across reentrant lifecycle events.

### Task1: Engine role boundary

**Files:** BrowserStore.swift, BrowserProfiles.swift, BrowserExtensionHosting.swift,
ExtensionActions.swift, BrowserWindowGroup.swift, BrowserWindowPages.swift,
BrowserStoredPages.swift, BrowserUI.swift; scripts/BrowserStoredPageChecks.swift,
NativePageHostChecks.swift and new BrowserNativeRootChecks.swift; build.sh.
**Interfaces:** immutable BrowserStore.pageEngine:BrowserPageEngine; initializer
pageEngine optional with group inheritance; WK service/erasure/edit checks;
source attach matches role and a mounted root owner when present.

- [x] Write failing actual-store role/private/group/no-side-effect checks.
  Run stored-page-source-test --compile-only on host; actual GUI tests only CI.
  Expected RED missing pageEngine/root APIs.
- [x] Implement role initialization and guards, update native fixtures to declare
  their engine while preserving actual WebKit baseline coverage.
- [x] Verify default source compile and appropriate Foundation regressions.

### Task2: Actual native root presentation

**Files:** new BrowserNativeWindowHost.swift and ChromiumWindowPresentation.swift;
BrowserStoredPages.swift, BrowserNativeRootChecks.swift and build.sh.
**Interfaces:** BrowserNativeWindowHost(window:container:ownerID:store:updates:),
unmount(), currentOwner(for:), isMounted; ChromiumWindowPresentation(runtime:store:updates:).

- [x] Add root checks for actual NSHostingView bounds, native window identity,
  metadata startup/source owner, competing roots, stale teardown, confirmed
  close/store shutdown, unrelated children and weak lifetime. Expected RED.
- [x] Implement owned-subtree mounting and actual runtime wrapper. Preserve
  engine delegate/content and validate after lifecycle callbacks.
- [x] Compile actual native consumer and run focused macOS15/26 GUI/model/WK CI.
  Authenticate source/artifacts and reproduce/fix material review findings.
- [x] Commit/push the implementation and exact qualification evidence, with full
  native activation and browser goal still open.

Review follow-up includes `NativeChromeToolbarLeases.swift`, explicit BrowserUI
chrome injection, `NativeWindowRootReviewChecks.swift`, both standalone fullscreen
build recipes and real fullscreen CI coverage. Qualification and remaining
activation gates are recorded in `docs/verification/2026-12-04-native-window-root.md`.
