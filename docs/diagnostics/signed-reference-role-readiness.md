# Normal application role owner readiness implementation plan

> **For agentic workers:** Execute inline using superpowers:executing-plans; fresh read-only review before CI.

**Goal:** Observe owned window readiness after normal Options activation before the ordinary AXRole read.

**Architecture:** Replace the single immediate focus check with a five-second read-only readiness poll. Retain exact owner/hash/PID/focus guards and the existing normal role read. No inputs, focus setters or engine flags are added.

**Tech Stack:** Swift AX observer, existing five-phase Python fixture and disposable GitHub-hosted Mac.

**Spec:** Parent saved-filter restart plan and authenticated failed run47202456219.

## Global constraints

- Consumer sources/public WebKit download unchanged; official signed app and original669files unchanged.
- All five causal cases and exact28extensionchecks/23extensionPNGs remain required.
- Existing source/hash/window/hit/permission/cleanup gates retained. No host browser/GUI/capture.

## Review focus

- Options AXPress is asynchronous; owner identity must match when focus becomes ready.
- Read failures or timeout must fail closed and retain bounded diagnostics.
- Both warm and cold role reads retain the same ownership criteria.
- No clipboard/rule change or fallback input is introduced.
- Failed prefixes must authenticate and clean up.

### Task1: Wait for fresh owned focus

- [x] RED: actual parent run stops at fresh matching application role query after cold Options AXPress; failure capture shows the new process's real My filters editor and saved rules. Exact failing owner predicate was not logged.
- [x] Add bounded read-only polling and status/attempt diagnostics, preserving owner checks.
- [x] Optimized compile/full185localchecks and fresh review.
- [ ] Commit diagnostic-only paths, push/dispatch once, authenticate terminal native result.
