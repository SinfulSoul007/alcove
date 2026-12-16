# Private Chromium extensions implementation plan

> Agentic workers: use subagent-driven-development or executing-plans for scoped changes and review.

**Goal:** explicitly install and confirm original uBlock for the exact private group.

**Architecture:** existing binder and installer, extension-specific owned parent capability,
reviewed publication identity, one configure write and fresh registry confirmation.

**Tech stack:** Swift, Foundation/AppKit, pinned public Ardia SDK, macOS 14 deployment target.

**Spec:** [private extension design](../specs/2026-12-07-private-chromium-extensions-design.md).

## Global constraints

- Preserve the normal-profile and downloads authority boundaries.
- No private-to-normal account data/extension copying or fake navigation URL.
- No permission write retry, stale consent or optimistic success from acknowledgement.
- Disclose private website access and possible extension data persistence.
- No host browser/vendor execution, protection weakening or release-gate waiver.

## Implementation and checks

- [x] Activation transaction and optional original-install hook; duplicate, inline,
  cleanup, cancellation, timeout and reentry regressions.
- [x] Independent namespace and exact held OTR/parent scope; directory and lifecycle
  revocation, unrelated storage continuity and blank-private preparation.
- [x] Private review and native facade; same source/profile/package through dispatch,
  configure, reload confirmation and final status.
- [x] Default-denied private toolbar capability, reentrant provider/window fences,
  source close/quit and queued status cleanup.
- [x] Published descriptor validation for new/reused revisions; no borrowed cleanup.
- [x] Peer review and fresh integration review; close all three reported P2 issues.
- [x] Qualified native/model CI, source/artifact authentication and optimized SDK build.
- [ ] Qualify actual Chromium startup, original-uBlock filtering and the installed app.
- [ ] Complete general private extension management and the remaining release gates.

Exact test results and limitations: [checkpoint](../../research/2026-12-07-private-chromium-extensions.md).
