# Native tab adoption

Continue the complete Arc-style browser goal. The previous verified checkpoint is
344bf536ad1b5223fd2f293bea0e149514bfcba5. Its code and tests are authoritative;
its completed plan evidence is archived outside SDD. User authorization covers
continuous implementation/verification/commit/push without repeated design gates.

## Intent and approach

Moving a saved tab between normal windows must preserve its physical page,
document/input state, account and saved UUID. Workspace assignment follows native
ownership, rather than changing the metadata while the renderer stays behind.
New windows that claim the copied selection must finish that claim after their
physical owner and source are attached. Existing WebKit behavior stays intact.

The pinned SDK exposes canAdoptTab/adoptTab. Its implementation checks the actual
browser/profile, refuses automated-source/forbidden transfers, reports busy during
tab-strip notification, and inserts the detached tab with ADD_NONE. Honor these
results and callbacks. Use the existing application's pool and source model.
Borrow a synchronous lease for the source's already loaded, exact native profile
with EngineProfilePool.acquireNative; do not start another profile loader or infer
a destination storage key. This avoids an asynchronous UI selection replay.

Reloading the URL or duplicating a page would lose document/input state. Metadata-
only claims leave a permanently inaccessible physical page. Neither meets the
requested browser behavior. No alternative rendering stack or second engine is
introduced.

## Requirements

- macOS14 minimum; actual SDK code under canImport(ArdiaCore); public main stays WK.
- One engine/pool, immutable window/privacy identity; helpers allocate no UI/pages.
- Transfers here are between normal windows of the exact shared writer/source
  model and physical account scope. Independent private windows cannot share a
  parent by moving a tab. No cross-profile migration is added.
- User/action preflight may query live native state only outside EngineNativeEvents.
  Cached page location/presentation discovery is pure and cannot grant commands.
- Preflight requires live normal source/destination owners, available metadata,
  exact tab/profile/binding, same pool, no closing owner, pending page retirement,
  creation, move or incompatible borrowed presentation. Refused/busy attempts
  change no saved assignment and issue no fallback navigation or blank-page creation.
- A destination without a binding borrows the existing source binding/profile
  synchronously through the pool's native acquisition. Validate both owners and
  the exact profile/context again after every potentially reentrant query.
- Native adoption may close the source's last window. That confirmed close must
  not erase the successfully moved tab or invalidate the surviving shared source.
- A moved page receives a new owner generation with its original tab UUID. Old
  backends/close tickets lose authority and cannot remove the replacement. Native
  callbacks can detach/insert/activate or retire the old owner during the operation.
- Do not call a stopped engine. If metadata/readiness changes during native adoption,
  retain only cache identity for a pending move, block duplicate preparation, and
  recover the exact page/owner when authority returns. No unverified binding grants
  command or presentation access; terminal/source invalidation drops recovery work.
- Native ownership wins for presentation discovery. Commit logical assignment only
  after verified adoption, or after proving the tab is unprepared. Unknown/moving
  source state must not be treated as an absent renderer for a cross-window claim.
- Preserve a newer selection during reentrant native callbacks. One logical tab
  cannot have simultaneous claims. A native refusal leaves the previous presenter.
- Initial copied-selection claims wait until physical registration/source readiness;
  profile-free startup still creates no default account profile or renderer.
- Preserve existing WK transfers/fullscreen/capture behavior. Native captures and
  extension-owned surfaces cannot be borrowed through this normal-tab operation.
- Source observer delivery after recovered ownership reconciles saved assignment
  without replaying a stale user selection.
- No URL loading, navigation-policy bypass, signing/HR/LV/sandbox weakening, fake
  SDK or production activation. All-initiator navigation, native erasure/transfer
  across profiles, services/extensions/uBO, genuine runtime, Intel/performance,
  sidebar paint and release qualification remain full-goal work.

## Verification

Use actual production Core application/pool/sessions/table with controlled native
surfaces to prove adoption and all callback races. New APIs first compile RED;
existing metadata-only claim behavior must fail as behavior before its fix. Actual
BrowserStore/window group tests on disposable CI/VM prove writer/account/saved-tab
ownership and old-generation revocation. Compile/link the complete actual consumer
against the authenticated pinned header/framework, including real adoption calls.
No host app/GUI/vendor-engine execution. One fresh whole-change review after the
implementation; material findings get one observed RED-to-GREEN fix pass. Preserve
all runtime/visual/distribution gates rather than claiming these tests finish the
browser.
