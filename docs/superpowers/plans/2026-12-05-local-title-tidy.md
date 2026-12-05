# On-device pinned tab titles Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add opt-in local shortening of newly pinned labels with safe async ownership and undo.

**Architecture:** Pure BrowserCore policy captures a saved-label identity and applies validated results. One MainActor controller serializes a provider and commits through existing protected BrowserStore transactions; the real provider uses only Apple's on-device model.

**Tech Stack:** Swift/Foundation, existing SwiftUI/AppKit shell, optional FoundationModels on macOS26+.

**Spec:** docs/superpowers/specs/2026-12-05-local-title-tidy-design.md

## Global Constraints

- Keep the existing macOS14 minimum; FoundationModels availability is optional.
- Off by default; no cloud fallback, API key, page extraction or prompt persistence.
- Input title max512 UTF-8 bytes, host max253; output max40 graphemes/512 bytes, one line, no controls/bidi and strictly shorter.
- Preserve custom names, navigation, identity, profile, order and folders. Undo is backward-compatible optional originalPinnedTitle; unpin clears it.
- At most8 queued requests and1 physical generation; exact scope/epoch fences, real private persistence and durable atomic commit.
- Host tests may execute Foundation-only policy; AppKit GUI/model/native engine execution belongs to the qualified disposable test environment.

## Review Focus

- A manual rename/unpin followed by restoration of identical values must still revoke a pending result.
- Shared-window mirroring and startup restore must not schedule duplicate/unrequested work.
- Profile deletion/clear, locked metadata and failed disk writes must not publish a partial rename.
- Unicode/very large hostile titles and model responses must remain bounded and inert.
- Unavailable local models and older OS/Intel must keep the browser working without contacting another service.

---

### Task 1: Stored-label policy and backward-compatible data

**Files:** Create Sources/BrowserCore/PinnedTitleTidy.swift, Tests/BrowserCoreTests/PinnedTitleTidyTests.swift; modify Session.swift, Sidebar.swift, Library.swift in BrowserCore.

**Interfaces:** Produce `PinnedTitleTidy.request(tab:profileID:spaceID:epoch:) -> Request?`, `applying(_:to:profileID:spaceID:epoch:request:) -> Tab?`, `restoring(_:) -> Tab?`. Request exposes bounded `input.title/host` only to the model. Add optional `Tab.originalPinnedTitle` and `Preferences.localTitleTidyEnabled`.

- [x] Write tests for inert/limited model input, only-shorter labels, preserved tab fields, mismatched profile/Space/epoch/address, manual names, hostile Unicode/large responses, old JSON, undo and unpin.
- [x] Add only empty interface stubs if needed, then run `swift test --filter PinnedTitleTidyTests`; expected behavioral FAIL because eligible requests/results are absent.
- [x] Implement captured saved-label policy and optional metadata; clear undo in Session.placeTab's Today path.
- [x] Run `swift test`; expected all BrowserCore tests pass with no failures.
- [x] Commit the policy and tests, recording RED/GREEN logs.

### Task 2: Async stored-tab controller

**Files:** Create Sources/Browser/LocalTitleTidy.swift, scripts/LocalTitleTidyChecks.swift; modify BrowserStore.swift, BrowserProfileState.swift and relevant pin/unpin paths; add a focused build.sh mode.

**Interfaces:** Consume Task1 Request. Produce `LocalTitleGenerating` availability + async label response, `LocalTitleTidyController` with reconcile/enqueue/invalidate, and BrowserStore setting/undo actions. One physical provider call survives logical cancellation until its actual return.

- [ ] Write deferred-provider checks for pin/drag/Favorite promotion, disabled/manual/restored tabs,8+1 bound, cross-window duplicate suppression, reentrant preference/scope changes, away-and-back rename, shutdown, failed save and private disk nonmutation. Run in disposable native CI; expected FAIL before wiring.
- [ ] Implement controller, revocation and protected metadata transactions; persist the opt-in via existing document preferences.
- [ ] Run focused native checks and full browser suite on qualified CI; expected no failures, preserving private/durable data behavior.
- [ ] Commit and ledger results; do not call controlled responses model qualification.

### Task 3: Real local model, Settings and undo UI

**Files:** Create Sources/Browser/LocalTitleModel.swift; modify LibraryUI.swift, BrowserSidebar.swift, BrowserUI.swift and .github/workflows/ci.yml; update acceptance ledger and feature documentation.

**Interfaces:** Implement Task2 provider using SystemLanguageModel.default availability and fresh tool-free LanguageModelSession with bounded output; expose Settings status/toggle and eligible restore actions.

- [ ] Write native UI tests for the actual opt-in/undo controls and unavailable/error states with the controlled provider. Run RED, then wire the view/actions and real provider.
- [ ] Keep a permanent BrowserCore XCTest job in normal CI. Compile/link both supported architectures; verify FoundationModels weak linkage for the macOS14 floor. Run full required CI and inspect actual new-control screenshots; separately record whether a real model was available and exercised.
- [ ] Dispatch ONE fresh whole-component review, fix material findings in ONE RED/GREEN pass, rerun affected/full required checks and retain evidence.
- [ ] Commit/push the reviewed component. Keep full browser/rendering/engine/release gates open; no new DMG claim follows from component checks.
