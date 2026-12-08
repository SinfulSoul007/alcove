# Native profile binding

Continue the full Arc-style browser, extension marketplace, updates, onboarding,
customization and visual goal. The user authorized autonomous work and opted out
of repeated design questions. This phase connects metadata-backed profiles to
qualified native startup windows. Public main remains WebKit until native
navigation protection, services, installed runtime and release qualification.

## Approach

Use one application-owned profile coordinator and the existing one-engine profile
pool. Normal profile storage keys use the exact persisted BrowserProfile UUID,
with the already qualified Alcove-<lowercase UUID> directory under the native
engine root. Renaming does not change storage. This reuses the existing saved
account identity without a second account database or metadata format change.
A pool per window would duplicate loads and lifetime decisions; using the
engine's last-used/default profile would mix accounts and is forbidden.

Private windows retain the current independent in-memory website-store semantics.
Each live private owner gets a distinct transient regular parent and real
OffTheRecord context. Those parent IDs are allocated by the runtime, never from
normal metadata or an engine default. A parent may be reused only after the
production pool proves that no normal/private leases, requests or live retired
private context remain. No successful deletion is inferred from a scheduled
native delete callback. Transient parent directories are never regular browsing
accounts. Their on-disk absence of private browsing data remains a genuine
runtime qualification gate; this component does not perform arbitrary folder
erasure or migrate cookies from WebKit.

## Requirements

- macOS14 minimum; actual Ardia adapter under canImport(ArdiaCore).
- Preserve one immutable engine, physical window owner and private flag. Helpers
  allocate no UI, stores, profiles or transient parents.
- Register physical native windows and mount chrome first. Bind profiles on the
  same owner outside EngineNativeEvents, only when the real engine is ready.
- Normal authority requires a live metadata writer, unlocked/owned metadata,
  savingEnabled, vault, persisted IDs and profile records. Pending clear/delete,
  active ProfileDataOperations, all-zero IDs and shutdown revoke availability.
- Freeze the normal metadata domain to the first canonical normal session URL.
  A store from another domain cannot authorize a profile under this runtime.
  Multiple projections sharing one metadataWriter use the same account set.
- Cache-only registration/revocation is synchronous after model state changes;
  source/UI mutation and profile acquisition leave native callback delivery.
  Metadata callbacks observe the updated values, not Combine's will-change values.
- Publish the complete available storage set atomically. Never grant a newly
  registered pending profile in a gap before a separate suspension call.
- Bind only profiles currently needed by visible non-native pages. Share normal
  physical profiles through the existing pool, keep private owner parents distinct.
  Coalesce repeated reconciliation and never turn routine page-title updates into
  duplicate loads or a retry loop.
- Revalidate store, writer, owner, privacy, target generation, metadata availability
  and engine/window state after every suspension or reentrant native query.
  A stale result cannot attach a source or enable page preparation.
- Keep the existing source and visible page through a cancellable window/engine
  close. Pause new profile work until cancellation. Confirmed closure retires the
  exact registration and private parent; late callbacks cannot revive it.
- Cache per-window profile authority separately from preparation readiness, so
  an invalid writer/owner revokes retained commands immediately while a mere
  pending profile bind preserves retirement and cancellable presentation.
- Attach one normal ChromiumStoredPages source per metadata writer model and separate
  private sources. No WK page/store/controller allocation or guessed cookie scope.
  Page preparation waits for required bindings; retirement callbacks keep their
  original lifetime during binding changes.
- A normal window remains chrome-only while metadata is unavailable. A private
  window can bind without reading a normal key/session and without normal-account
  fallback. Transient IDs must be fresh, nonzero and disjoint from normal IDs;
  existing directories are never claimed as fresh private parents.
- Runtime reservation uses an atomic fresh-directory claim with private permissions
  under the prepared engine root. Root/directory identity changes refuse reuse;
  no weakening of signing, hardening, sandbox, Keychain or URL policy.
- Terminal cleanup cancels work, removes observers, invalidates sources, revokes
  owned registration and never calls a stopped engine. Private parent reuse uses
  the existing pool's exact physical retirement proof, not a timer alone.
- Binding creates at most the already permitted blank pages. No raw URL load or
  public activation is added. Native clear/delete, cross-profile reload/transfer
  transactions, all-initiator policy, permissions/downloads/extension services,
  genuine installed runtime, Intel, performance, sidebar paint and packaging are
  required later integration gates, not completed browser functionality.

## Verification

Foundation checks use the production application/pool for storage eviction and
fresh transient-directory claims. Actual AppKit stores with explicit temporary
keys and controlled runtime timing cover durable IDs, account separation,
metadata lock/unlock and failed writes, pending operations, multiple projections,
private independence without normal-key access, delayed/out-of-order completions,
close/quit cancellation, reentrant replacement and shutdown. New interfaces first
produce compile RED; existing dangerous behavior, when exercised through existing
APIs, must produce behavioral RED before a fix. Default source/WK/fullscreen,
profile/Quick/extension/output checks cover affected existing paths. The actual
complete Chromium consumer compiles and links against authenticated pinned inputs.
One fresh whole-change review after implementation; material findings get one
observed RED-to-GREEN fix pass. Host checks are Foundation-only or compile-only;
AppKit behavior runs on disposable CI Macs or TerminalMac.
