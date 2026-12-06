# Native Chromium window requests

The complete browser goal remains unchanged. This component connects real
synchronous native new-browser requests to the existing production lifetime
coordinator. It does not activate Chromium or replace the required complete UI.
The prior bootstrap component is qualified on both OS versions; its two full
browser regression jobs are still active under run47273678322.

## Contract and approach

Pinned ac_seams.mm calls engineWindowForNewBrowser with an actual native profile,
then immediately asks the returned window host to HostChromeBrowser(browser).
The UI cannot await profile loading or pump a nested loop. Create and register
the window's session/lease synchronously before returning its native owner.
The engine attaches the Browser after that return, so the session's event handler
must already be installed before native tab insertion arrives.

Add EngineProfilePool.acquireNative(key, profile), restricted to live registered
storage and canonical exact scope. It receives a trusted engine callback object;
it does not load a profile or fall back to Default/last-used storage. Reuse the
identical ready object; reject another object for the same key. A first incoming
private profile requires its registered regular parent already ready. Never
regrant a retired/destroyed profile. If a matching asynchronous load is pending,
coalesce its waiters onto the incoming exact profile; retain cancellation and
late-callback cleanup. Do not cancel or alter another storage/key's work.

Both async and synchronous window creation use the same session construction,
post-factory validation, early lifecycle tracking and failed-creation cleanup.
A rejected/cancelled close is not retried immediately; private ownership lasts
until actual close or terminal engine shutdown. Creation may occur inside a
native callback, but destructive cleanup waits for callback unwind.

The Browser runtime exposes createWindowForNativeBrowser(binding, profile,
contentRect), using the real ChromiumWindowSurface and same application/engine.
It returns a real ChromiumWindowRuntime synchronously. The future UI delegate
must map the supplied native profile only to registered metadata and preserve
Chrome's NSWindow/content/delegate, then mount the existing interface.

Unknown profiles, unsupported native window types, native fallback windows and
UI refusal behavior remain part of the complete UI policy gate; returning nil
must not be claimed to prove that the engine suppressed a window. Arbitrary URL
loading remains behind the separate navigation/security integration.

## Verification

Exercise regular/private incoming profiles, exact ready identity, missing parent,
wrong directory/root/private flag, unregistered/suspended/quit/stopped states,
pending regular/private coalescing and late callbacks, independent waiter
cancellation, actual close versus cancelled close, reentrant factory interruption,
owned surfaces and native-callback cleanup deferral. Use the production pool,
application and window session with controlled engine objects. Compile/link the
actual native method and the complete existing consumer with the real engine
module enabled against the pinned engine. The compile-only output is not a
shipping or runnable Chromium application. Keep existing checks passing;
qualify focused models on macOS15/26. Full runtime/signing/UI/visual/release gates
remain required, with no new public download or default-engine switch here.
