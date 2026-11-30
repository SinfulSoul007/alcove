# Page Top Clearance Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Remove the unnecessary page band when the sidebar is pinned.
**Architecture:** Change only BrowserUI's pinned clearance choice. Preserve native chrome and collapsed/popup layout; qualify the real production BrowserUI, not just a replica.
**Tech Stack:** SwiftUI, AppKit, WebKit, owned native compositor checks.
**Spec:** docs/superpowers/specs/2026-11-30-page-top-clearance-design.md

## Global Constraints

- Use an isolated Git index/branch in the existing linked worktree; released4f840 source and the separate audio CI remain unchanged.
- No engine, entitlement, profile format, signing, release version or extension changes.
- No host GUI, personal browser data, Keychain prompts or broader capture permissions.
- Preserve native AppKit traffic lights, normal toolbar, collapsed navigation clearance, popup controls and page identity.

## Review Focus

- A page's very first control must remain usable beneath transparent native chrome.
- Private disclosure and Find must stay visible without reintroducing excess blank space.
- Repeated collapse/repin must preserve an unsaved page draft and its document.
- Narrow windows and different sidebar widths must retain usable content bounds.
- Native fullscreen and popup ownership must retain their existing layout contracts.

### Task 1: Qualify and correct pinned page clearance

**Files:** Modify Sources/Browser/BrowserUI.swift. Create scripts/PageTopBrowserChecks.swift and scripts/run-page-top-browser-checks.py. Diagnostic CI changes stay outside the final consumer diff.
**Interfaces:** Existing BrowserUI(store:) and AppDelegate.openPrimary(_:); no new product API.

- [x] Add a native fixture that opens real production normal/private windows with random disposable profile ownership and no real Keychain. Exercise the same retained local WebKit document through pinned normal/narrow/wide, collapsed and repinned states; assert eight-point normal top margin, a compact private banner, native clicked top target, preserved draft/identity, correct collapsed clearance, native toolbar/button geometry and Find visibility. Save raw own-process frames.
- [x] Run the fixture against unchanged4f840 Source. Expected: complete/reaped native run with only the explicit pinned geometry assertions failing; capture and input hashes authenticated. Observe this before changing BrowserUI.
- [x] Change the pinned branch of the clearance expression to zero, retaining the collapsed max(height,pageTopInset) and existing popup branch. Expected: the same fixture passes on macOS15 and26, with actual native exit0 and authenticated owned images.
- [x] Run existing NativeChromeFullscreenChecks and appropriate existing browser checks; retain raw output. Expected: unchanged fullscreen ownership and no new compiler diagnostics. Host only typechecks with SDK26.5.
- [x] Commit the one scoped fix plus fixture/spec/plan, request one fresh whole-change review, and address Critical/Important findings once with RED→GREEN evidence. Preserve the original diagnostic failure and all outputs.
- [x] Restore normal consumer CI before integration. Broader both-architecture/package/installed checks remain required for the next public preview; do not republish0.24 or restart the running audio build.

## Component outcome

Scoped native qualification and one review/fix pass are complete; see docs/page-top-clearance-verification.md. The original full-browser goal remains active. Combined-source full CI, packaging and ordinary installed qualification remain pending before integration/publication; no public0.24 change is implied.
