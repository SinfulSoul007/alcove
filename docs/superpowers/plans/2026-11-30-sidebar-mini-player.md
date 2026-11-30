# Sidebar Mini Player Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Add profile/window-owned background audio Pause/Play, Show Tab and Close above the sidebar dock, while preserving live pages and ownership.

**Architecture:** Reuse the existing `SidebarPlaybackTab` and validated view resolver. A per-store observable controller owns native media suspension and revokes it before document/view ownership changes. A SwiftUI card observes that controller separately from the root browser store.

**Tech Stack:** Swift, AppKit, SwiftUI, public WKWebView media APIs, Python/shell test orchestration.

**Spec:** docs/superpowers/specs/2026-11-30-sidebar-mini-player-design.md

## Global Constraints

- macOS 14+; existing system WebKit/SwiftUI/AppKit; no dependencies/new entitlements/security-setting changes. Playback actions stay public; the spec permits one guarded read-only cached audio getter for accurate optional audio discovery.
- New UI commands validate window/profile/document/presentation/URL ownership. Cleanup of an existing native hold validates its exact registered view, profile binding, document and presentation, including blocked profiles and same-document address changes.
- No media metadata or player state is persisted or sent to services; private sessions stay isolated.
- Keep original pages/forms and the 196–360 point sidebar usable; observe Reduce Motion.
- The published 0.23 app stays unchanged; this branch is developing work until its full qualification passes.

## Review Focus

- A late suspension callback after navigation must not publish or control the replacement document.
- Switching profile/window while paused must not leave media permanently blocked or expose the former profile's title.
- Closing the player or showing its page must preserve pause intent while releasing the browser's hold.
- Two simultaneous players must not pause or resume each other when the selected card changes.
- Small windows, enlarged text, narrow sidebars and private lifecycle must retain accessible controls and page/form identity.

### Task 1: Native controller and revocation

**Files:** Create `Sources/Browser/SidebarMiniPlayer.swift`, `scripts/SidebarMiniPlayerChecks.swift`; modify `Sources/Browser/SidebarPlayback.swift`, `Sources/Browser/BrowserStore.swift`, `scripts/build.sh`.

**Interfaces:** Consumes `playingSidebarTabs()`, `sidebarPlaybackView(_:)`, `SidebarPlaybackTab`; produces `SidebarMiniPlayerController(store:)` with `refresh() async`, `toggle(_:)`, `show(_:)`, `close(_:)`, `invalidate(for:)`, published opaque `target`, `paused`, `busy`, and computed `entry`. Commands require the immutable rendered target; no-argument current-session conveniences exist only in test fixtures. Store owns a lazily created controller; lifetime hooks revoke before identity/ownership removal.

- [x] Add stub interface and native regression checks first: background discovery/current-page exclusion, exact selected Pause/Play, Show/Close release, profile/private isolation, navigation/disposal/transfer/shutdown revocation, late callbacks and two-player independence. Stub produces real failed assertions, not a compiler failure.
- [x] Run `./scripts/build.sh mini-player-test` in the dedicated VM; retain RED output/count/exit.
- [x] Implement guarded transient controller and document/ownership lifetime hooks; no page scripts or saved metadata.
- [x] Run unchanged native checks plus `quick-lifecycle-test` in the VM; require full summaries/no FAIL/native exit 0.
- [x] Commit the tested controller.

### Task 2: Sidebar card and actual media qualification

**Files:** Create `Sources/Browser/SidebarMiniPlayerUI.swift`, `scripts/SidebarMiniPlayerMediaChecks.swift`; modify `Sources/Browser/BrowserSidebar.swift`, `scripts/build.sh` and existing owned native UI harness.

**Interfaces:** Consume Task1 controller; produce observed themed background card, reserved sidebar budget and cancellable refresh task; real WebKit qualification uses the existing owned loopback WAV fixture.

- [x] Add failing native layout/action and real WebKit checks: minimum/maximum sidebar, large text/light/dark, actual time advancement→suspension→resume, paused Show/Close, frame/player isolation, stale navigation and private disposal.
- [x] Implement card with explicit accessible labels for Pause/Play, Show Tab and Close; no root-store publication on unchanged poll. Cancel refresh on sidebar lifetime/profile changes.
- [ ] Run real media checks and owned-window captures on supported hosted macOS 15 and 26; inspect authenticated screenshots. Require actual playback behavior, page/form identity and complete original assertions.
- [ ] Run current combined/full suite, both architecture package and installed qualification before any next public release. Record Intel/environment gaps honestly.
- [ ] One fresh whole-feature review, targeted RED→GREEN fix pass, commit/push; keep full-browser goal active and record remaining requirements.
