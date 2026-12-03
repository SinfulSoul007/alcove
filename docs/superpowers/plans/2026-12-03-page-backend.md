# Native page backend implementation plan

> **For agentic workers:** Use superpowers:executing-plans inline, then fresh read-only whole-branch review.

**Goal:** Put Alcove's navigation controls behind a shared owned-page interface, with actual WebKit and Chromium adapters.

**Architecture:** Foundation context/command routing in BrowserCore; weak engine adapters in Browser; existing native UI resolves the current adapter at action time. Chromium code compiles against the authenticated pinned ArdiaCore module and stays unactivated until its host passes runtime gates.

**Tech Stack:** Swift/AppKit/WebKit; authenticated Objective-C Chromium bridge; direct swiftc scripts and disposable macOS CI.

**Spec:** docs/superpowers/specs/2026-12-03-page-backend-design.md

## Global constraints

- macOS14 deployment floor; existing native interface retained.
- Frozen consumer visual worktree4f840c2 and public preview unchanged.
- Exact owner/page/profile/private identities; fail closed on stale ownership.
- No new URL-loading path before security/fullscreen integration.
- No host browser/GUI/input/capture; no signing/runtime protection bypass.
- Engine activation and broad feature/release completion remain unqualified.

## Review focus

- Menu-render state may be stale when clicked; resolve live state and owner.
- A page can move windows or profiles while an adapter is retained; old owner loses authority.
- Private and regular profiles must never share an adapter context.
- Closing a page must release its native view; adapters hold weak references.
- Chromium import must match real upstream selectors and membership behavior.

### Task1: Shared context and navigation routing

Files: Sources/BrowserCore/PageBackend.swift; scripts/PageBackendChecks.swift; scripts/build.sh.
Interfaces: PageContext, PageNavigationState, PageNavigationCommand, PageNavigationOperation, PageNavigationBackend, PageNavigation.perform.

- [x] Write checks for owner/profile/private/page change, late loading state, history unavailability and backend rejection; compile/run red.
- [x] Implement context/state/protocol and synchronous live-state routing; run all new checks green.
- [x] Add a focused test entry to the repository build script.

### Task2: Native adapters and navigation integration

Files: Sources/Browser/BrowserPageBackend.swift; Sources/Browser/WebKitPageBackend.swift; Sources/Browser/ChromiumPageBackend.swift; BrowserStore.swift; BrowserSidebar.swift; BrowserAppDelegate.swift; QuickBrowseActions.swift.
Interfaces: BrowserPageBackend.nativeView/engine; BrowserStore.pageBackend(for:), primaryPageBackend; AppDelegate.activePageBackend.

- [x] Add weak WebKit adapter with existing profile/data-store and shutdown guards.
- [x] Add conditional Chromium adapter using actual pinned tab/profile/owner membership and navigation APIs.
- [x] Route sidebar/menu/quick navigation through freshly resolved page backends.
- [ ] Compile existing app and compile Chromium-enabled adapter against authenticated header; run core/regression checks.

### Task3: Review and native regression validation

Files: diagnostic workflow/receipts as needed; no public release or default engine switch.

- [ ] Fresh read-only review; fix material findings and verify.
- [ ] Commit/push isolated branch and run applicable full repository/native regressions on disposable GitHub-hosted Macs.
- [ ] Authenticate terminal evidence, record remaining runtime/migration/visual gates.

Verification status: initial114existingmodelchecks and14newroutingchecks pass; the full product and actual Chromium adapter compiled locally. NativeCI47218176134 reproduced14checks/4storagefailures as expected;49Chromiumcompilerinputs and580trackedsourcefiles authenticated. The storage-owner fix and a15thactualdeallocation check compile; fixed native/runtime and full regression qualification remain pending.
