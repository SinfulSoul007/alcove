# Chromium Updates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Give the Chromium build regular authenticated update checks for its own packages.
**Architecture:** Keep stable/preview channel preference, add an explicit installed product to catalog and signature validation, and use separate Chromium manifest filenames. Existing WebKit defaults and signed manifest bytes remain compatible. Chromium requires a pinned public key and never falls back to unsigned catalog offers.
**Tech Stack:** Swift Foundation, CryptoKit, existing GitHub release feed and publisher CLI.
**Spec:** Current user goal and docs/research/2026-12-05-chromium-delivery.md remaining update-channel gate. The user requested autonomous parallel execution without repeated design questions.

## Global Constraints

- No signing secret access or upload, no release publication, no native engine execution.
- Keep original public product dev.openbrowser.mac and installer naming unchanged.
- New preview product dev.openbrowser.chromium-preview accepts ARM64 Chromium installers only.
- Keep signature, exact URL/tag, checksum, version and bounded-response checks.

## Review Focus

Wrong-engine catalogs; genuine signatures for another product; missing Chromium key; wrong architecture; tampered manifests and downgrade offers. Task 1 covers the first, second, fourth and downgrade cases; Task 2 covers missing key and signed-byte tampering with controller transport fixtures.

### Task 1: Product-specific catalog and signed payload

Files: Sources/BrowserCore/Updates.swift, UpdateReleaseManifest.swift, scripts/UpdateProductChecks.swift.

- [ ] Write behavioral checks against explicit product overloads and observe Foundation RED.
- [ ] Implement product-specific exact installer names and manifest product validation; keep default WebKit API behavior.
- [ ] Run new checks and original UpdateChecks; record exact outcomes.

### Task 2: App update checks and publisher output

Files: Sources/Browser/UpdateController.swift, BrowserAppDelegate.swift update initialization only, scripts/SignUpdateManifest.swift, scripts/prepare-chromium-preview.py and targeted Foundation controller tests.

- [ ] Add RED controller cases for signed Chromium transport, other-product rejection, missing-key disabled state and mutated signed bytes.
- [ ] Propagate installed product to selection/manifest requests; require key for Chromium, preserving explicit disabled builds.
- [ ] Select product in publisher CLI, preserve original argument behavior, and emit separate filenames.
- [ ] Keep authenticated public key in Chromium bundle; verify metadata and controller tests. No secret/signing execution or public release.

### Task 3: Integration

- [ ] Wire required core/controller checks into build and CI without removing existing gates.
- [ ] Run combined qualified native regression jobs and compile a fresh immutable Chromium bundle.
- [ ] Retain broader runtime/uBlock/signing/visual release gates until real evidence proves them.
