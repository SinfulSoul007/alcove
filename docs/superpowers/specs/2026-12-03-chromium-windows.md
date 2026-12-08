# Native Chromium window and page ownership

The full browser, Arc-like UI, extension marketplace, updates, welcome animation,
customization and visual goal remains unchanged. The profile component is now
qualified by model checks on macOS15/26 and actual native compilation. This phase
connects profile leases to real native window and page operations. It does not
activate a partial Chromium consumer or claim a releasable browser.

## Design

Use one production MainActor window session in BrowserCore, parameterized by a
native surface. Browser's actual ArdiaCore surface owns a real ArdiaCoreWindow,
uses its real tab/profile methods and forwards native events. Tests control the
surface callbacks while exercising the same session implementation.

A physical window can bind multiple logical profile IDs to verified physical
storage keys. Each binding owns an EngineProfileLease; regular and private
profiles cannot mix in one window. This supports profile-backed Spaces without
forcing a window per Space. A logical binding cannot silently change storage.
Concurrent changes to the same binding are refused while acquisition is pending.
Acquisition is revalidated after suspension and cancellation cannot install a
binding into a closing or closed window.

PageContext contains the owning session UUID, logical profile ID, exact native
page identity and private mode. Every page access also requires the current
profile lease, actual page.profile identity, not-closed state and actual native
window membership. Host-created blank pages and native insertion/removal events
update the ownership map. Ambiguous external insertions fail closed; an explicit
opening intent, verified opener or unambiguous active binding is required.
Removed or adopted pages immediately lose the old session's authority.

Native activation callbacks describe each per-profile Browser, including the
first background tab of an inactive profile. The session accepts activation only
when its exact profile equals the actual physical window's activeProfile.
Selection generations preserve a newer reentrant choice; duplicate activation
does not notify observers again. A rejected create result never closes a known
preexisting page from another logical Space.
Opening intents also preserve an explicit newer selection made during insertion,
including against the older foreground-create default and subsequent native
activation from that same opening operation.

Observer callbacks run inside native event delivery. New page creation and
destructive tab/window close commands are refused during that delivery; callers
must schedule them after the native notification unwinds. Native activation is
scheduled by Alcove after callbacks unwind, with a fresh ownership and selection
generation check before calling native. The native notification scope spans
windows because Chromium's own guard does too. The later engine delegate must
wrap its callbacks in EngineNativeEvents.perform as well. A newer explicit or
native selection cancels stale queued work; pending activation is not exposed as
a current command target. This prevents nested mutation and stale deferred
activation without changing normal user commands outside native delivery.

Only blank page creation is exposed here. URL loading must be connected with
the existing website-protection/fullscreen retirement pipeline in a later phase.
Do not load a URL before its required security decisions have been migrated.

Closing is a request, not confirmation. Closing a current tab calls its normal
native close method and waits for native removal; beforeunload cancellation
preserves ownership. With no active tab, the command requests native window
closure without quitting the engine. Repeated window-close requests are
idempotent. A close cancellation restores the open state and profile leases.
Only actual native window closure revokes all pages, closes leases, and asks the
profile pool to reconcile incomplete native private destruction.

The real surface observes its exact NSWindow's willClose notification, uses
ArdiaCoreWindow.close rather than NSWindow.close, and forwards the engine's
windowDidCancelClose callback. Pinned WindowHost source confirms Browser teardown
precedes CloseWidget on the ordinary engine close path. A native release may
still decline; the profile pool retains retired identities until reconciliation.
Engine-stop invalidation revokes ownership without attempting to close a native
window after the engine has exited. The final coordinator must also shut down
the global profile pool when the engine run loop ends.

The native surface does not replace the application's window-close/download
decision UI. A missing download confirmation handler refuses the destructive
choice. Normal signing/runtime gates remain unchanged; no host engine or browser
execution, private flags, disabled protections or signing bypasses are allowed.

## Verification

Meaningful production-session checks cover profile acquisition races, multiple
bindings and private separation, exact native membership, synchronous insertion
during open, external insertion attribution, adoption/removal revocation,
tab-close cancellation, empty-window close, repeated/cancelled/confirmed window
close, delayed binding completion after close, private release ordering and
engine-stop invalidation. The actual native surface must compile/link against
the authenticated engine. Runtime/page mounting, startup, permissions, media,
downloads, extension UI, sidebar visuals and consumer qualification remain open.

Pinned primary source is Ardia commit
`4a1798f6c0b6fed46834c88ca51e9c8c278074c2`, especially
`engine/ardiacore/src/ardia/core/ac_window_host_close.mm`,
`ac_window_host_tabs.mm`, `ac_window_host.mm` and `ardiacore_window.mm`.
Four new Git blobs were authenticated before design; no foreign code executed.
