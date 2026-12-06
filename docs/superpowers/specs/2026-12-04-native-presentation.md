# Native page presentation

The full Arc-like browser/customization/onboarding/extension/update/visual goal
remains unchanged. This component supplies actual native page presentation within
the existing BrowserUI, including pending close/quit, without activating an
incomplete Chromium entry point or replacing Chrome's window/content/delegate.

## Approach and authority

Relaxing command readiness would permit profile creation/navigation during quit;
caching a raw native view after revocation would retain stale content after a
move/shutdown. Use separate presentation authority over already-owned resources.
Existing command APIs stay strict. Presentation never acquires a profile, creates
or activates a tab, issues navigation, retires private data or updates saved model
metadata during quit. A closing window rejects command dispatch while retaining
its actual membership/lease until confirmation. Cancellation restores commands
without changing the binding generation.

Profile authority/provider have conservative presentation defaults. The actual
application permits presentation only while engineIsAlive, storage is registered
and nonsuspended. Internal presentation lease access requires exact live ready
profile identity, original directory/private scope, no retirement and a valid
lease. No new public raw-profile lease API. Native provider presentation liveness
must not relax its loading/release readiness checks.

Window/session and stored-page presentation queries validate the actual native
member, current owner/profile/private scope and exact stored generation. Recheck
state/table/application revisions after reentrant queries; no native getters after
terminal shutdown. A removed/moved/replaced page or invalidated source cannot
remain presentable. An independent private model never shares a binding table.

## Consumer and view mounting

BrowserPageSource supplies a presentation binding and NSView separately from
navigation resolution. BrowserStore returns a revocable presentation tied to its
exact source attachment UUID and saved tab/window/profile/private assignment.
A retained presentation cannot revive across detach/reattach, tab replacement or
model shutdown. Validate model state after the final source query. A pure monotonic source revision
spans binding/view/scope/window changes and the final view query. Routine mounted
input validates the current revision and attachment without enumerating native tabs.
An already-parented engine view needs an explicit authorized initial-parent identity
and its matching owning window; cache that window weakly.

NativePageHost mounts only the current presented view, sizes it immediately to
bounds and throughout resize, leaves first responder alone during routine updates,
and removes only content it owns. A second live host cannot steal the same view.
A stale dismantle cannot detach a replacement or a view transferred after old
authority is revoked. Reject arbitrary foreign parent/window views without a
known revoked Alcove mount; no broad remove-all-subviews or native private hacks.
Render NativePagePane from BrowserUI before its WK-only path when a native source
is configured. Retain existing outer split/sidebar/theme/overlay layout. Real
native drag handling, window root mounting inside owner.hostView, constructor
engine role and full feature/security wiring remain activation gates.

## Evidence and limits

Foundation tests exercise the real production profile/application/window/table
with controlled native objects, including close/quit cancellation, erasure,
move/replacement, private leases, final-query reentrancy and terminal no-read.
Actual BrowserStore/NSView host tests run only on disposable macOS CI. Compile
actual adapters and complete consumer against pinned ArdiaCore public API/image.
No browser/engine executes on the user's host. Genuine matching-Team signing,
normal native runtime, complete feature/extension flows, visual/site/performance
coverage and shipping packaging remain required before a Chromium DMG.
