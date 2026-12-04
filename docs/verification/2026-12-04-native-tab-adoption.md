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
  The import was corrected; final native compilation is pending.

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
Three new real AppKit assertions await VM/CI qualification.

## Remaining qualification

Cross-OS affected suites, actual complete consumer compilation, authenticated CI
artifacts, one fresh whole-change review and final VM synchronization remain
pending for this component. These statements must be updated from actual results.

These are model/UI and compile-only checks. Genuine installed-engine behavior,
all-initiator navigation protection, native profile erasure/cross-profile moves,
permissions/download/extension/uBlock services, Intel, sidebar paint/performance,
and signing/packaging remain full-browser gates. No new DMG or Chromium public
activation is claimed here.
