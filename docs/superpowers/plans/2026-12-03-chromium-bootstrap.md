# Native Chromium startup implementation plan

> Execute inline with executing-plans and test-driven-development; request fresh
> read-only review before committing. Keep the complete browser goal intact.

**Spec:** ../specs/2026-12-03-chromium-bootstrap.md

**Architecture:** Foundation launch/lifetime coordinator using the existing
production profile pool and window sessions; typed native run/delegate bridge.

## Task1: Launch and ownership

- [x] Write failing launch/lifecycle checks; share controlled window fixtures.
- [x] Implement launch roles, private directory preparation and scoped C arguments.
- [x] Implement readiness/storage registration and exact pool/window ownership.
- [x] Add independent session observation and verify cleanup/cancellation races.

## Task2: Actual startup bridge

- [x] Implement real ArdiaCoreEngine run and complete native delegate forwarding.
- [x] Preserve helpers, early callbacks, normal quit/cancel and terminal cleanup.
- [x] Include actual bridge symbols/run linkage in the pinned native compile gate.
- [x] Run applicable existing checks and complete consumer compilation.
- [x] Fresh review; reproduce/fix material findings, verify and commit/push.
- [x] Qualify components on macOS15/26, authenticate exact source/artifacts and record limits.
- [ ] Finish the complete existing browser regression suite on both systems.

No new public release or default-engine switch is part of this component. Do not
weaken native protections to execute it. Both prior full browser regression jobs
and native window/profile component jobs are terminal successful and authenticated;
no old run needs restarting or watching.
