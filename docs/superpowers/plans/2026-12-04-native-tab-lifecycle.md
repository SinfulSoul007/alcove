# Native Tab Lifecycle Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans inline. The user
> authorized continued implementation and opted out of repeated design questions.

**Goal:** Route native page creation/selection and confirmed close from the saved
browser model to the actual native source.
**Architecture:** Existing session/table own pages; BrowserStore owns metadata.
A Foundation retirement transaction coordinates public engine consent and actual
removal without deleting metadata early.
**Tech Stack:** Swift/BrowserCore/AppKit/SwiftUI and pinned ArdiaCore.
**Spec:** ../specs/2026-12-04-native-tab-lifecycle.md

## Global Constraints

- Preserve the complete browser goal and current WebKit preview entry.
- No host GUI/engine execution or signing/runtime-protection changes.
- Do not edit compiler inputs while a compile is running.
- Native navigation/services/runtime and release qualification remain gates.

## Review Focus

- Document/owner changes while a before-unload answer is pending.
- Synchronous completion and reentrant source replacement during a close.
- Closing-after-unload before actual native removal.
- Stale visible-page tasks after profile, selection, attachment or shutdown changes.
- Pinned/favorite close, sleeping tabs and native private profile attribution.

### Task 1: Consent and retirement ordering

**Files:** new Sources/BrowserCore/PageRetirement.swift and
scripts/PageRetirementChecks.swift; scripts/build.sh and focused CI.
**Interface:** PageRetirement(authority:current:removed:ask:close:completion:),
start(), refresh(), invalidate(); result closed/cancelled/unavailable.

- [x] Write checks for synchronous/delayed consent, cancellation, duplicate
  replies, changed authority/document, removal confirmation and reentrancy.
- [x] Observe RED, implement the production transaction, then run the checks.

### Task 2: Store and actual native source

**Files:** BrowserPageBackend.swift, new BrowserNativeTabs.swift,
BrowserStore.swift, BrowserStoredPages.swift, ChromiumStoredPages.swift;
new scripts/BrowserNativeTabChecks.swift and existing source fixtures/build/CI.
**Interfaces:** BrowserPageSource.preparePage(tabID:profileID:ownerID:),
selectPage(_:), retirePage(tabID:profileID:ownerID:completion:).
BrowserStore schedules native visible pages and routes native close through the
same metadata close commit used by WebKit, after confirmed retirement only.

- [x] Add actual-store regression checks; observe missing native lifecycle
  behavior before implementing the hooks.
- [x] Implement exact attachment/profile/owner generation checks, native page
  preparation/selection and close transactions, consuming Task 1 in the real
  Chromium source. Preserve saved targets and cancellation.
- [x] Run local Foundation regressions and compile-only source/native consumers;
  authenticate focused checks on disposable macOS 15 and 26 CI.
- [x] Reproduce/fix material review findings and push a development checkpoint
  with unresolved activation gates documented.
- [x] Authenticate the complete browser regression jobs already running in
  CI 47324115804 before qualifying the shared lifecycle changes for integration.

Checkpoint: `dec706b0047f144d0c45f987675d6dcc95bf29f7` is pushed to
`feature/chromium-tab-lifecycle`. All seven jobs in CI 47324115804 subsequently
passed; the authenticated complete suites contain 4,854 and 4,851 passing
assertions on macOS 15 and 26. This qualifies that checkpoint's regression scope;
separate motion, hosted-preview and native runtime/release gates remain. See
`docs/verification/2026-12-04-native-tab-lifecycle.md` for the scoped evidence.
