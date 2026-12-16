# Native tab adoption qualification

The feature preserves a live normal tab when another Alcove window claims it.
Physical adoption precedes workspace assignment. The exact loaded account is
borrowed synchronously; no URL replay, blank page, new profile load or account
migration is introduced. Public main remains WebKit.

## Behavior and evidence

- Production Core application, profile pool, sessions and stored-page table:
  50 new assertions plus 362 existing lifecycle/cache assertions passed on the
  host using Foundation only. An old owner binding loses authority after the move.
- New API tests first failed to compile. Callback tests then exposed six failures:
  invalidated models were repopulated, a replaced generation was physically moved,
  profile-borrow notifications revived stale work, and same-owner claims invoked
  the surface. Distinct model invalidation and cached pre-mutation validation
  fixed those failures while preserving legitimate final-source-window closure.
- VM existing-API witness dba2ad5e9d022b6ed8c76aa3a8dedc9bfa7b301a:
  279 assertions, two failures. A real BrowserWindowGroup assigned the saved tab
  to another window while the physical page remained in the original owner.
- VM consumer candidate 450f5b548e4b9721c9d6f47fd0ea9d0fd5650d76:
  all 300 assertions passed. Existing 277 retained, with 23 checks for real window
  claims, retained-command revocation, busy/unknown/closing/preparing state,
  source identity, newer selections and deferred copied-window claims.
- Actual pinned SDK importer typecheck confirms canAdoptTab/adoptTab and its
  adopted/refused/busy outcomes. The first complete native compile passed Core
  and adapter stages, then found a missing BrowserCore import in NativePageHost.
  The corrected consumer then compiled and linked in three passing stages:
  173 Browser sources, 229 unchanged input hashes, actual adoption selectors and
  composition/recovery symbols present. No engine or app executed on the host.

## Implementation boundaries

Cached page location conveys identity, never command authority. Unknown state
cannot authorize a cross-window metadata claim. Physical readiness, exact shared
writer/source, privacy, account and saved generation are checked around source
calls; normal/private and independent-private transfers remain refused.

The original source window can close during the engine call. Its exact cached
records retire without erasing the destination generation. Temporary account
revocation after native mutation keeps a weak pending identity, blocks duplicate
preparation and recovers the same physical page after authority returns. Terminal
source/destination retirement drops recovery. Native queries leave event delivery.

Mount preflight permits the exact engine parent or an app mount holding the exact
view/binding. An unknown or borrowed parent refuses adoption. The existing mount
handoff releases a revoked old ticket before attaching the same view elsewhere.
The VM passed all 303 assertions at frozen candidate
03412dca49d13541b5f23c22f45b2c11bfb24d1f, including the three new real AppKit
mount/handoff checks.

## Final component qualification

One fresh whole-change review found no Critical or Important source defect. Its
sole Minor finding requested these compilation/VM evidence and plan updates.
The diagnostic workflow has been restored to the original production CI bytes.
CI [47420033506](https://github.com/SinfulSoul007/alcove/actions/runs/47420033506)
passed all nine jobs at source 03412dca49d13541b5f23c22f45b2c11bfb24d1f.
Per OS: 412 Core/cache and 529 source/WebKit/fullscreen/output/Quick/extension
assertions; 1,882 total with zero failures. All nine archive digests and all 677
tracked inputs before/after on each worker match that Git tree. The actual
consumer compiled and linked in three passing stages with 173 Browser sources,
229 unchanged input hashes and real SDK adoption selectors/composition symbols.
Final production inputs match that qualified candidate; documentation and the
restored diagnostic workflow differ. The feature branch is retained for continued
browser work. No new release artifact is produced by this component.

These are model/UI and compile-only checks. Genuine installed-engine behavior,
all-initiator navigation protection, native profile erasure/cross-profile moves,
permissions/download/extension/uBlock services, Intel, sidebar paint/performance,
and signing/packaging remain full-browser gates. No new DMG or Chromium public
activation is claimed here.
