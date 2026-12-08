# Native Permissions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans inline. Steps use checkbox (`- [x]`) syntax.

**Goal:** Handle native Chromium website permission requests through an exact-page, cancellable sheet.

**Architecture:** Typed Foundation payload and bounded request coordinator; real AppKit prompt; actual pinned Chromium target/SDK adapter consumed by the existing application UI composition.

**Tech Stack:** Swift, Foundation, AppKit, BrowserCore, authenticated pinned ArdiaCore.

**Spec:** `docs/superpowers/specs/2026-12-04-native-permissions.md`

## Global Constraints

- macOS14; public main WebKit, engine bridge conditional on actual ArdiaCore.
- No host GUI/app/vendor-engine execution; Foundation runtime and compile-only host, AppKit VM/CI.
- Exact page/profile/window/document and metadata authority; private remember=false; no silent grants.
- Maximum64 pending,4096 recent terminal IDs, one sheet per physical window.
- Leave native delivery for every native query, presentation and reply; no signing/security/policy weakening.

## Review Focus

- Engine dismissal arrives before the scheduled target lookup or while sheet creation reenters the coordinator.
- A native page is adopted into a different window and its old permission sheet is still pending.
- A source or metadata writer is replaced while a user clicks Allow.
- The requesting frame origin differs from the visible top-level site's origin.
- A private request selects Allow/Block, or a queued request waits behind an unrelated native sheet.

### Task 1: Typed request and lifetime coordinator

**Files:** Create Sources/BrowserCore/EnginePermissions.swift and scripts/EnginePermissionChecks.swift; modify scripts/build.sh.

**Interfaces:** EnginePermissionRequest(dictionary:) with id, origin, permissions; EnginePermissionChoice allow/block/dismiss. EnginePermissionTarget<Surface> carries surface, privacy, isCurrent and observe closures. EnginePermissionRequests<Surface> receives payload plus deferred locate closure, dismisses an engine ID, reconciles availability and stops terminally. Inject isReady/isAlive/schedule/present/resolve; production uses EngineNativeEvents.scheduleAfterDelivery.

- [x] Write Foundation checks and observe compile RED for missing interfaces with the normal permission-test command.
- [x] Implement exact typed decoding and bounded per-window FIFO. Validate before presentation/response; observe target revocation and remove terminal state before user/native callbacks. Unknown/malformed valid-ID requests dismiss asynchronously; missing IDs cannot be answered. Duplicate live/recent terminal IDs are inert.
- [x] Prove all review-focus races with manual scheduling and reentrant fixtures, private decisions, capacity, unrelated sheets and shutdown. Run `bash scripts/build.sh permission-test`, expected all checks0 failures, plus affected existing Core checks. Commit.

### Task 2: Actual sheet, page routing and native composition

**Files:** Create BrowserPermissionPrompt.swift, ChromiumPermissionRequests.swift and scripts/BrowserPermissionChecks.swift. Modify BrowserStoredPages.swift, ChromiumStoredPages.swift, ChromiumPrimaryWindows.swift, ChromiumApplicationUIEvents.swift, source runner/build and actual SDK compile probe/verifier. Add verification document.

**Interfaces:** BrowserPermissionPrompt creates/presents an NSAlert with the exact requesting origin/capabilities and Allow/Block/Not Now actions. BrowserStore authorizes an exact saved binding and visible native pane. ChromiumStoredPages finds and revalidates the exact physical page binding/document/profile. ChromiumPrimaryWindows constructs a frozen EnginePermissionTarget<NSWindow>. ChromiumPermissionRequests consumes request/dismissal callbacks and resolves through the real SDK. ChromiumApplicationUIEvents owns it and stops it on shutdown/run return.

- [x] Write native prompt/model checks; observe missing-interface compile RED. Add compile-only composition checks for real permission service/target/SDK resolver.
- [x] Implement origin/capability sheet copy, Escape/Not Now, cancellation, unrelated-sheet waiting and exact target routing. Observe source/model/window/application changes; never grant a moved/replaced document or call native APIs during delivery.
- [x] Run `bash scripts/build.sh stored-page-source-test --compile-only` on host, actual SDK verifier, then native source checks in VM and affected hosted macOS15/26 checks. Expected compiler exits0, unchanged inputs, new and existing assertions0 failures. Inspect actual sheet in VM; do not claim vendor runtime acceptance from fixture tests.
- [x] One fresh whole-change review; one RED→GREEN material fix pass. Commit/push qualified checkpoint, sync VM, keep main WebKit and broader browser/release gates explicit. Record evidence and plan rulings/minors; clean only this plan workspace after archiving it.
