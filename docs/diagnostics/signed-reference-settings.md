# Signed reference Settings discovery implementation plan

> **For agentic workers:** Execute inline using superpowers:executing-plans; obtain one fresh read-only review before the disposable native run.

**Goal:** Observe the unmodified signed Ardia 0.2.49 ordinary Settings route as preparation for original uBlock installation.
**Architecture:** Keep the canonical bundle staging, signature/provenance gates and fresh normal default profile. Extend only the owned native observer to record raw AX availability and native menu actions. Open Settings through a freshly resolved enabled native menu item, then capture the actual Settings window. Preserve the failed intro case; this separate case does not qualify an animation, extension or Alcove runtime.
**Tech Stack:** Swift AppKit/AX/ScreenCaptureKit; Python; disposable macos-26 ARM64 GitHub Actions.
**Spec:** extension-install-plan.md in the isolated Chromium spike and failed reference discovery 793ace245849a5984b3a86a353ea26e5c16057bb/run47008578579.

## Global constraints
- No host GUI or vendor execution; native execution only on disposable GHA Mac.
- No engine API/socket/test/debug/data overrides, credentials, Keychain access, signature changes, TCC changes or library-validation exceptions.
- Exact archive SHA8c9c7a31a409ed4ce048f8876cd1814ab9e1d8fc2580ec6eee706024b867d0e5 and Apple Team U5L5T3NGVV remain mandatory.
- No waiver of failed intro acceptance; originalUBOQualified/alcoveRuntimeQualified/introFlowQualified remain false.
- Raw AXEnabled must distinguish missing/error/type from explicit false. Only native Settings menu item with successful boolean true and supported AXPress may be activated.
- Recheck natural foreground PID, bundle/executable ownership and exact unique Settings menu item immediately before action. No activation/focus forcing.
- Capture only PID-owned normal windows, unscaled, preserving hashes and raw AX records. Cleanup targets only staged path and owner hash.

## Review focus
- Missing AXEnabled is evidence, never inferred enabled.
- A native menu item may be stale, ambiguous or disabled; reject it rather than use a guessed key/click.
- Setup text uses AXTextArea; match actual released setup header, not any nonempty content.
- Native Settings may open as a second window; capture the matched Settings window, not largest setup window.
- Failed/partial native observations still retain provenance, image bytes and cleanup state.

### Task 1: Observe normal Settings with raw accessibility evidence
**Files:** scripts/ReferenceBrowserDiscovery.swift; scripts/run-reference-browser-discovery.py; .github/workflows/ci.yml; docs/diagnostics/signed-reference-settings.md. Existing provenance module/checks unchanged.
**Consumes:** authenticated canonical-name signed app and fresh default profile.
**Produces:** bounded discovery.json with raw AX snapshots, two exact-owned-window PNGs, 10 named checks, postlaunch provenance and cleanup receipt.
- [ ] Preserve known failing intro artifact; baseline receipt4 pass/source-backed-intro fail.
- [ ] Add raw AXEnabled/status/type, actions/status, attribute names and frame; include native menu tree in owned snapshot.
- [ ] Wait for observed Where are you coming from? setup header. Capture first-run window without manipulating setup choices/import/default-browser state.
- [ ] Locate Settings…/Settings... in native owned app menu; require unique supported enabled action. Open native parent menu, re-resolve and press item with fresh foreground checks. Capture Settings window only after exact owned title/Settings search/navigation content appears.
- [ ] Compile optimized warnings-as-errors, run existing provenance tests and parse Python/YAML.
- [ ] Fresh read-only review, address material findings; prepare unique diagnostic ref with private index preserving canonical4f HEAD/source clean.
- [ ] Run one new native case, authenticate artifact and inspect actual images/AX; retain any failure without retrying unchanged.
- [ ] Record scope and next original-extension step; do not publish or claim installed uBlock.

Pre-flight: no new shared product interfaces. Ruling: prior intro probe is preserved and excluded from this distinct Settings gate because the actual captured source wizard was already past intro; a green Settings probe would not clear intro failure. No consumer code changes.
