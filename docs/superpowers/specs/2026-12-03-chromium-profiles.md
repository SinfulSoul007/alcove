# Chromium profile loading and ownership

The full browser/Arc-like UI/extension/update/visual goal remains unchanged.
This phase implements actual profile acquisition for the new native backend;
engine bootstrap, window/page mounting and consumer activation remain later
integration gates. The current public WebKit preview is preserved.

## Decision and evidence

Preserve native UI and load Chromium profiles through its authenticated public
API. Do not bind metadata to engine.defaultProfile: pinned engine source179–212
shows that defaultProfile returns the last-used profile, while loadProfile
accepts an explicit directory. Every Alcove storage UUID therefore has a fixed
Alcove-<lowercase UUID> directory. Display names never become paths. Private
profiles use the exact verified parent and the real offTheRecordProfileFor API;
its path equals the parent's and its private flag/physical identity are distinct.

The source was authenticated to4a1798f6 (four Git blobs, no execution).
releaseProfile only destroys unused off-the-record profiles; it does not unload
regular profiles. deleteProfile's true callback acknowledges scheduling, not
finished erasure. This component performs no regular-profile deletion. Future
clear/delete UI must retain pending state until actual completion is verified.

## Component behavior

BrowserCore owns a generic profile pool used by the actual Chromium provider.
A key is a physical storage UUID plus regular/private scope, separate from
logical window metadata. The pool verifies canonical derived paths, private
mode and destroyed state before granting a lease. A weak authority gates
engine readiness and registered storage. No profile API is called before ready.

Coalesce concurrent loads by key. Each load has an epoch/ticket; cancellation
removes only that caller, late or duplicate callbacks cannot satisfy a newer
request, and shutdown resumes every pending caller exactly once. Private loads
first acquire their verified parent. A private load fails if the parent is not
authorized; anonymous private startup before metadata unlock needs a registered
transient parent in the later startup integration, not a fallback to another
account.

Leases bind the key and exact physical profile, revoke on close/shutdown or
authority loss, and do not keep the pool alive. Last private lease releases
its native profile through the normal API. Regular caches can be evicted only
when neither regular nor private requests/leases use that storage UUID.
Stale private completions are retained only while another pending/live scope
could use them, then released without risking an active newer profile.

Native releaseProfile can decline while a Browser still uses the profile. A
release request therefore retires the physical identity immediately; it cannot
be granted to a new private session even if the native wrapper is still alive.
Incomplete releases stay owned until reconcileRetiredProfiles retries them
after actual native window closure. The later coordinator must call this for
engine-owned windows too, before shutdown. Storage eviction remains busy while
such an undestroyed private profile exists. Pool shutdown revokes all access;
the engine owns final teardown when its run loop ends. Duplicate success
callbacks also retire any unowned private result through the same protections.

The native provider calls real ArdiaCoreEngine/profile APIs and compiles/links
against the existing authenticated header and framework. It introduces no mock
Keychain, engine flags, filesystem migration, signing changes or activation.
Normal matching-Team signing and dedicated-Mac runtime tests remain required.

## Verification

Foundation tests exercise the production pool with controlled provider timing:
coalescing, individual cancellation, stale/double callback, wrong path/private
mode, destroyed profile, readiness/authorization, private parent and last-lease
release, busy eviction, shutdown. Actual API binding is compile/link checked.
These do not qualify real Chromium profile runtime or complete the browser.

Pinned source: [engine profile APIs](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/ardiacore/src/ardia/core/ardiacore_engine.mm),
[profile identity and destruction](https://github.com/ardia-browser/ardia/blob/4a1798f6c0b6fed46834c88ca51e9c8c278074c2/engine/ardiacore/src/ardia/core/ardiacore_profile.mm).
