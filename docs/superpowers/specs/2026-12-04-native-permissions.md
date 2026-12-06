# Native website permissions

Continue the authorized browser work with the pinned real Chromium permission API. Public main remains WebKit. This component adds native website permission handling to the existing opt-in composition; it does not qualify engine activation or promise a complete release.

## Approach

Decode the engine's id/origin/permissions dictionary into a typed Foundation request. A bounded main-actor coordinator schedules all target lookup, presentation and resolution outside native callbacks, queues one sheet per physical window, and settles each request once. An AppKit sheet shows the requesting origin and every requested capability. Normal Allow/Block explicitly save the site decision; Not Now dismisses without saving. Private choices never request persistent decisions. The engine's r-prefixed file-restoration request explicitly describes reopening previously chosen files for this request and uses Allow/Block without promising persistence. The engine still owns its actual content settings and OS permission prompts. No separate permission database, website scripts or engine patch is needed.

The pinned engine implements temporary acceptance only for permission types that support it; therefore the UI never promises that every Allow is one-time. Unknown capabilities, malformed origins, missing owners, overflow or revoked scope dismiss without granting. No silent clipboard, camera or microphone grant.

## Requirements

- macOS14 minimum. Foundation-only runtime and compile-only host verification; AppKit execution only in TerminalMac or disposable CI. Never execute the vendor engine on the host.
- Use actual ArdiaCore resolvePermission:result:remember:, with accept/deny/dismiss semantics from authenticated ac_permissions.mm at 4a1798f6c0b6fed46834c88ca51e9c8c278074c2.
- Identify the requesting origin separately from the top-level document; cross-origin frames must display their real requesting origin. Accept only serialized HTTP(S) or valid chrome-extension origins. Reject unknown kinds rather than present incomplete access.
- Pending requests capped at64. No duplicate ID is answered twice; retain the4096 most recent terminal IDs. FIFO per physical window; concurrent windows may each present one sheet. Competing unrelated sheets wait until sheet end.
- A prompt captures the exact saved page binding, attachment, physical page/profile/window, committed document count, privacy and model authority. Navigation, tab/window close, tab adoption, source replacement, metadata lock, shutdown or lost availability revoke it. A queued request cannot rebind itself to a replacement page.
- Revalidate before showing and before granting; a stale completion dismisses, never grants. Background tabs cannot open prompts; only visible panes of a visible, non-miniaturized owning window qualify. Do not activate/focus unrelated windows.
- Invalidate state before dismissing a sheet or invoking engine completion, including synchronous reentrancy. Engine dismissal cancels only that request and sends no redundant response. Native event delivery never performs page queries, AppKit presentation or permission resolution.
- Source/model/window observations promptly reconcile requests. Cleanup removes observers and dismisses owned sheets only. Engine run return never calls a stopped engine. Helpers create no UI or permissions service.
- Existing forwarding services still supply all other mandatory engine callbacks; permission delivery is consumed once by the new service. No service stubs, default profile fallback, URL-policy weakening, Keychain change or signing workaround.

## Verification

Foundation fixtures exercise parser coverage, request provenance, queued/dismissed/out-of-order and repeated completions, mutation during locate/present/observe/resolve, invalidated identities, privacy, bounded queues and shutdown. Real AppKit checks inspect origin/capability/button copy and present/dismiss the actual native sheet. Existing source/model tests exercise permission model authorization. Actual pinned SDK compile/link checks prove the bridge and resolver selector survive conditional compilation. Test source bytes stay frozen during compiles. Live Chromium engine behavior, persistent settings, OS device prompts and installed signing remain genuine-runtime gates.
