# Native Window Requests Implementation Plan

> Execute inline using executing-plans and test-driven-development. Request fresh
> read-only review before committing. The user has opted out of repeated design
> questions and authorized continued browser implementation.

**Goal:** Own synchronous engine-created browser windows through the real native
profile, window and application lifetime components.

**Architecture:** Add a synchronous native-profile lease path; share existing
window construction and expose it through the actual Chromium runtime.

**Spec:** ../specs/2026-12-03-native-window-requests.md

## Task1: Profile and window ownership

- [x] Add scripts/NativeWindowRequestChecks.swift and an engine-native-window-test
  build mode. Verify missing production APIs fail before implementation.
- [x] Implement EngineProfilePool.acquireNative(_ key:EngineProfileKey,
  profile:Profile) throws -> EngineProfileLease<Profile>: exact registered scope,
  identical ready identity, ready regular parent for private, pending coalescing,
  no provider load or retired-profile revival.
- [x] Add EngineWindowSession.createNative(initialBinding:pool:profile:onCreated:
  makeSurface:) throws; share construction and failure handling with async create.
- [x] Add EngineApplication.createNativeWindow(binding:profile:makeSurface:)
  throws -> Session, with immediate independent ownership and postvalidation.
- [x] Run native-window checks plus startup/window/profile/routing regressions;
  reproduce and correct material review findings.

## Task2: Actual integration and qualification

- [x] Add ChromiumApplicationRuntime.createWindowForNativeBrowser(binding:
  profile:contentRect:) throws -> ChromiumWindowRuntime, using the real engine
  and surface, synchronously under its native callback scope.
- [x] Verify actual native compilation/linkage and complete current consumer
  compilation, with source hashes unchanged during each compile.
- [x] Add focused check to macOS15/26 model workflow; preserve ongoing prior full
  regression jobs and existing release gates.
- [x] Fresh read-only review, verify current source, commit and push.
- [x] Run focused cross-version CI and authenticate exact source/artifacts.

Review focus: pending private parent task cancellation, late different-identity
callbacks, retired private profiles, factory reentrancy, duplicate cleanup,
and protecting an already-owned surface. A green model/compiler result cannot
qualify the complete native UI or downloadable browser.
