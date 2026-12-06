# Preview 0.25 Integration Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Qualify one combined unsigned preview with the reviewed audio-query and pinned-page layout changes.
**Architecture:** Compose exact qualified Git blobs on public main, change only version/build metadata, and use the existing release/update pipeline after full-source and installed qualification.
**Tech Stack:** Existing Swift/AppKit/WebKit app, native Mac CI, existing universal installer and protected update publisher.
**Spec:** docs/goal/acceptance.md and the two existing component specs dated2026-11-30. Full browser/engine acceptance remains open.

## Global Constraints

- Public0.24 and the frozen local checkout remain unchanged.
- Reuse audio sourcea5acdc2 and layout source56d2f9d exactly; no new app behavior.
- Version0.25.0/build37, metadata format11 and the existing pinned update public key.
- Do not read/export the private update key. Existing protected publishing workflow owns signing.
- Native GUI stays on disposable Mac runners or the dedicated VM; no host GUI.

## Review Focus

- Combined app and regression files must equal the exact reviewed component blobs.
- Version/bundle metadata must preserve every unrelated setting and entitlement.
- Full CI/package and installed checks must use one frozen candidate.
- Intentional negative-control failures must remain distinct from canonical failures.
- Release must reuse the exact qualified installers and be downloaded/authenticated afterward.

### Task 1: Compose the candidate

- [ ] Start an isolated index/branch at public mainaa4b779, preserving its release docs.
- [ ] Copy the exact four-file audio diff and qualified layout diff; set only bundle version/build to0.25.0/37. Extend the package job timeout to240minutes because the successful prior package used nearly its180-minute limit; retain all checks and native prerequisites.
- [ ] Assert all production differences are the two reviewed Swift files plus version metadata; host typecheck combined source using SDK26.5 with warnings-as-errors. Commit and push once to start full CI.

### Task 2: Qualify one frozen artifact

- [ ] Follow full CI to its actual conclusion without restarting for monitor/network timeouts. Verify every required job, both optimized architectures and package logs.
- [ ] Download exact artifact, authenticate API digest/size/source and mount ZIP/DMG independently read-only. Run the existing normal installed-app helper with the qualified app on macOS15 and26; authenticate inputs, exits, native results and owned screenshots.

### Task 3: Publish and read back

- [ ] After every gate passes, advance main without changing app/package bytes, tagv0.25.0-preview.1 and reuse the qualified CI package in the existing publisher.
- [ ] Download all public assets anonymously; verify publisher signature, installers and tamper rejection with the production update client. Update verification/download docs and the VM programming source. Preserve all broader browser and engine limitations.
