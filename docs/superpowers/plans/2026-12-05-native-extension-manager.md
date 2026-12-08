# Native Extension Manager Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Manage the actual Chromium normal-profile extension registry through a named native window.

**Architecture:** A fixed original-profile capability and typed commands feed a serial Foundation transaction coordinator. The pinned C service adapter and native window consume that coordinator; WebKit records stay separate.

**Tech Stack:** Swift6, Foundation, AppKit/SwiftUI, pinned Ardia C services.

**Spec:** docs/superpowers/specs/2026-12-05-native-extension-manager.md

## Global Constraints

- Exact engine4a1798f6c0b6fed46834c88ca51e9c8c278074c2; public main remains WebKit.
- No security/signing/runtime-protection changes; host Foundation CLI and compile/link only, AppKit runtime solely dedicated VM/CI.
- Preserve existing profile-wide native consent contract; no page/document lease for manager commands.
- No arbitrary service names, generic dispatcher, new dependencies or optimistic registry edits.
- Never grant incognito, file, user-script or host permissions from this component.

## Review Focus

1. A delayed operation must not retarget to the current profile after changing Spaces; test original scope identity.
2. Synchronous completion, duplicate completion and cancellation reentry must not mutate a newer request; test work-token and terminal guards.
3. A lost original normal-profile lease must refuse dispatch even when another page/profile is valid; test lease revocation and private denial.
4. Uninstall must require a fresh native confirmation and never silently retry after timeout; test cancellation/timeout with zero replays.
5. Error, empty and search-filtered states must preserve actionable refresh and correctly disabled row controls; test actual native view model and menu routing.

---

### Task 1: Profile capability and serial registry transactions

**Files:**
- Create: Sources/BrowserCore/EngineExtensionManagement.swift
- Modify: Sources/BrowserCore/EngineWindows.swift
- Create: scripts/EngineExtensionManagementChecks.swift
- Modify: scripts/build.sh

**Interfaces:**
- Consumes: EngineWindowSession's original bindings/EngineProfileLease, EngineExtensionCatalogScope, EngineExtensionCatalog.
- Produces: `EngineWindowSession.extensionManagementScope(profileID:UUID) -> EngineExtensionCatalogScope<Profile>?`; `EngineExtensionManagementCommand` cases setEnabled(String,Bool), setPinned(String,Bool), reload(String), uninstall(String), with validated fixed service/arguments; `EngineExtensionManagementSession<Profile>` init(scope:isReady:schedule:startTimeout:load:mutate:changed:), refresh(), perform(_:), close(), catalog/busy/error/isClosed. Transports receive a per-operation isCurrent closure and return cancellation handles.

- [x] Step1: Write Foundation checks for exact scope with zero pages, unrelated selection, private/absent profiles, revoked storage, close, destroyed profile; command IDs/JSON/ack errors; serial mutation then real reload, policy refusal, delayed dispatch/cancellation, synchronous/duplicate replies, timeout without replay, close and stale late delivery.
- [x] Step2: Run `bash scripts/build.sh extension-management-test`; expected missing APIs (RED), then behavioral RED if a compile-only baseline is necessary.
- [x] Step3: Implement exact scope and coordinator with one work token,15-second transport deadline, no automatic retries, current checks before/after external boundaries, maximum1 outstanding operation per session.
- [x] Step4: Run `bash scripts/build.sh extension-management-test` and `bash scripts/build.sh engine-window-test`; expected all assertions pass, exit0.
- [x] Step5: Commit the Task1 deliverable and record task-done evidence.

### Task 2: Actual native transport and manager window

**Files:**
- Create: Sources/Browser/BrowserNativeExtensionManager.swift
- Create: Sources/Browser/ChromiumExtensionManagement.swift
- Modify: Sources/Browser/ChromiumPrimaryWindows.swift
- Modify: Sources/Browser/ChromiumExtensionControls.swift
- Modify: Sources/Browser/BrowserNativeExtensionRequests.swift
- Modify: Sources/Browser/BrowserNativeExtensionMenu.swift
- Modify: Sources/Browser/ExtensionControls.swift
- Modify: Sources/Browser/ExtensionManagerUI.swift
- Modify: vendor/ardia-engine-services/extension_catalog.h
- Create: scripts/NativeExtensionManagerChecks.swift
- Modify: scripts/build.sh, scripts/verify-chromium-page-backend.py, .github/workflows/native-extensions.yml

**Interfaces:**
- Consumes: Task1 fixed commands/session/scope and actual catalog transport; original source window/store/writer identity, profile metadata and lifecycle observations.
- Produces: native manager model/window lifecycle; provider `manage(from:store:profileID:) -> Bool`; optional Manage Extensions menu item; actual four fixed C mutation functions and exact registry refresh.

- [x] Step1: Write failing actual menu/model/window checks: manager row with empty registry, stale/consumed invocation refusal, profile title and original scope, pending controls, search/empty/error states, remove cancel/confirm, source teardown. Compile-only host, runtime VM.
- [x] Step2: Observe expected RED from native checks before implementing UI routes.
- [x] Step3: Implement fixed C accessors, native transport with bounded copied replies and per-operation final capability checks, original-profile manager source, one window per source/profile and maximum8. Route menu and App-menu Extensions to it.
- [x] Step4: Run native manager/menu checks in dedicated VM; production pinned SDK compile/link; Task1 and affected original control/request/shortcut/catalog/consent/WK regressions. Add both supported hosted OS tests. All exits0; record actual scope and remaining runtime limitations.
- [x] Step5: Commit, push authorized branch, one fresh whole-component review, one material fix pass if needed with RED→GREEN; record final verification and sync VM.
