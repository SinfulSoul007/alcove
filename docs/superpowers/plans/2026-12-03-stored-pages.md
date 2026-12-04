# Stored Native Pages Implementation Plan

> Implement inline with executing-plans and test-driven-development; request fresh
> read-only review before committing. The user authorized continued implementation
> and opted out of repeated design questions.

**Goal:** Connect stored tab identity and metadata/navigation resolution to actual
native pages without replacing the existing Arc-like model or weakening authority.

**Architecture:** Foundation binding table per logical model, actual native source
and tab delegate, then one BrowserStore source attachment/consumption boundary.

**Spec:** ../specs/2026-12-03-stored-pages.md

## Task1: Persistent identity boundary

- [x] Add EngineStoredPageChecks and failing stored-page-test mode.
- [x] Add StoredPageBinding(id,tabID,context) and EngineStoredPages<Provider,Surface>
  in BrowserCore/EngineStoredPages.swift, tied weakly to its actual application.
- [x] Implement bind(tabID:page:in:), binding(for:), page(for:), owner(for:),
  knownTabID(for:), unbind(_:) and invalidate(), with current-generation guards.
- [x] Verify identity, moves, replacement, wrong/private scope, weak lifetime,
  cancelled/closing owners and shutdown without native getter access.

## Task2: Actual source and model connection

- [x] Extend BrowserPageBackend.swift with BrowserPageMetadata, BrowserBoundPage
  and BrowserPageSource observer/resolution contract.
- [x] Add ChromiumStoredPages.swift using the actual tab delegate, existing real
  adapter and per-model table; coalesce updates after native delivery.
- [x] Add BrowserStoredPages.swift and BrowserStore source/owner state; attach
  only before WebKit views, consume exact current binding, preserve tab metadata.
- [x] Route primaryPageBackend through the source when attached; retain current
  WebKit/Peek/live-capture behavior otherwise.
- [x] Add concrete BrowserStore source checks in CI and run actual WebKit checks.
- [x] Compile/link actual provider and complete consumer, verify appropriate
  regressions, reproduce/fix review findings, commit/push and authenticate CI.

Native mounting and full entry activation are later gates. Do not add a dummy
native scene or claim current model/compiler tests prove actual Chromium browsing.
