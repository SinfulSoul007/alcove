# Native profile binding verification

This checkpoint connects saved account authority to the experimental native
window/profile pipeline. Public main remains WebKit. It is not qualification of
an installed Chromium browser, full uBlock Origin, browser performance or a new DMG.

## Behavior

Normal profile storage uses the exact persisted BrowserProfile UUID under the
prepared engine root. Post-value notifications revoke access when metadata loses
its writer, vault, persistence or operation authority. Publication replaces the
whole available account set; a pending account is never temporarily enabled.

Native windows bind only accounts needed by visible website tabs. Normal window
projections request one source family for their exact metadata writer model.
Separate private windows request separate transient parents and OffTheRecord
contexts. Fresh parents are atomically claimed with private permissions. Existing
directories are not adopted or recursively erased. A retired parent is reusable
only after directory identity checks and production profile-pool eviction prove
that no lease, acquisition or undestroyed retired private context remains.

Cancellable window closes and engine quits keep presentation authority while
pausing preparation. Shutdown and invalid metadata revoke retained page actions
before another native/source query. Cancelled binds finish removing their session
tickets before a replacement bind starts. Source/engine work leaves native event
delivery; asynchronous tasks retain no browser model or UI across the profile wait.

The actual Chromium adapter uses the existing application pool and window sessions.
It never selects the engine's default or last-used profile. Provider registration
follows physical window registration and mounting, and retires the exact owner.
Profile binding prepares only the already permitted blank pages; it loads no URL.

## Evidence

- Existing shutdown regression: unchanged production e9d6af6, diagnostic b0a37982,
  CI [47393123864](https://github.com/SinfulSoul007/alcove/actions/runs/47393123864):
  214 assertions, one failure at the first shutdown publication.
- Authority/directory primitives: diagnostic ff8a21dd,
  CI [47395604759](https://github.com/SinfulSoul007/alcove/actions/runs/47395604759),
  all four jobs passed on macOS15/26. Per OS: 235 source, 15 WebKit, 15 fullscreen,
  325 existing Core and 25 new transient/eviction assertions; zero failures.
  All four archives and each worker's 664 tracked files before/after were authenticated.
- Coordinator cancellation regression: unchanged implementation f6cb8dc1,
  CI [47398952306](https://github.com/SinfulSoul007/alcove/actions/runs/47398952306):
  both OSes reproduced 273 passes and one failure. Tracing showed `busy` before
  cancelled session cleanup, after all native callbacks had drained.
- Serialized cancellation fix: diagnostic 441e674b,
  CI [47399372534](https://github.com/SinfulSoul007/alcove/actions/runs/47399372534),
  both jobs passed: 274 source, 15 WebKit and 15 fullscreen assertions per OS.
  Both archives and all 666 tracked worker files before/after were authenticated.
- Private-parent reuse: VM diagnostic 41ceab58 reproduced 274 passes/one failure
  through actual Core eviction. The coordinator had excluded retired reservations
  together with live parents. Candidate c8b548e9 passed all 275 source assertions
  after excluding live parents and normal accounts, retaining the runtime eviction proof.
- Complete native consumer: local compile-only verification passed three stages,
  all 172 Browser sources, 227 unchanged input hashes and actual framework linkage.
  The explicit adapter composition probe failed on the missing adapter type before
  implementation. The passing receipt includes profile-binding symbols. No browser
  or native engine was executed on the host.
- Final affected regression/compiler run:
  [47401158374](https://github.com/SinfulSoul007/alcove/actions/runs/47401158374),
  candidate c8b548e9: all seven jobs passed, 1002 assertions and three native
  compiler stages. All seven archive digests and 668 tracked worker files per job
  before/after matched the frozen commit. This preceded the whole-change review.

TerminalMac separately passed 235, 274 and final 275 source assertions on the
corresponding frozen candidates. Tests use explicit temporary encryption keys.
The original test setup failures in CI47397695702 are retained: the constructor
assertion ran after a window event, and profile creation selected a new Space
while the fixture edited the old one. An unchecked test callback index caused
that test executable's trap. Correcting the setup changed no production code.

## Reviewed lifecycle fixes

One fresh whole-change review found three material issues, all addressed in one
fix pass. There were no minor findings.

- Issued regular/private provider callbacks now retain independent tickets after
  their last waiter cancels. Eviction stays blocked through callback processing,
  late private retirement and confirmed destruction. The new Foundation regression
  failed twice in 31 checks before the fix and passed all 31 after it.
- Confirmed owner retirement removes exact source records, table identities,
  queued updates and pending retirements before native delegate/completion work.
  A surviving source family keeps sibling records. Six production Core/cache
  checks cover reopening the same saved tab in the surviving window, late old
  retirement and cleanup without native getters. The new APIs first failed to
  compile. The actual SDK bridge compiled; installed-engine behavior still needs
  genuine runtime qualification.
- Interrupted source attachment rolls back only its exact source/owner/attachment
  generation. Recovery reinstalls observation; reentrant replacements survive.
  VM76038fc reproduced 275 passes/two failures through existing APIs. Reviewed
  candidate cd7d670 passed all 277 source assertions in the VM.

Final reviewed CI [47404744685](https://github.com/SinfulSoul007/alcove/actions/runs/47404744685),
source cd7d67010422d6af45d60862232b66d5a0bc02f4: **all nine jobs passed**.
Per OS: 362 Core/cache and 503 source/WebKit/fullscreen/output/Quick/extension
assertions, 1730 total and zero failures. The actual complete consumer compiled
and linked in three passing stages: 172 Browser sources, 228 unchanged input
hashes, actual framework linkage and profile-binding composition symbols. No
browser or native engine executed on the host. All nine archive digests and every
one of each worker's 671 tracked files before/after matched the tested Git tree.
Final production code, scripts and resources match that candidate byte for byte;
documentation and the isolated diagnostic workflow differ. Production CI and
public main remain unchanged.

## Decisions and limits

- Invalid transient roots fail at construction; filesystem preparation waits for
  allocation. Fresh claims try at most 64 IDs, adopt no existing directory and
  perform no recursive erasure. A mistake here could expose unrelated account data.
- Source identity includes the exact writer model and owner release. Cached page
  authority and preparation readiness are separate: conflating them could retain
  commands for an old account or discard accepted retirement work.
- Completion consumes already verified, unchanged results rather than repeating
  passing tests. Source hashes guard against accidentally relying on stale inputs.
- Cancellable close/quit keeps presentation while pausing preparation. Private
  allocation leaves event delivery; atomic publication precedes binding. Semantic
  coalescing avoids duplicate loads and self-triggered retry loops. Mistakes here
  could lose presentation or revive unavailable account work.

The reviewer deferred installed OTR persistence/disk erasure; all-initiator policy
and activation; native erasure/transfer; permission/download/extension/uBO services;
Intel/performance/sidebar; and signing/packaging/distribution. Those remain full
browser integration gates. The pending CI item at review time is resolved by the
final successful run above. Activating before those gates would leave privacy,
security, compatibility, visual or distribution behavior unqualified.

## Remaining gates


Native profile clear/delete, cross-profile page transfer/reload, all-initiator URL
protection, permission/download/extension services, a genuine installed native
runtime and signing identity, Intel support, sidebar paint, performance and
packaging remain required before public activation. Physical absence of private
browsing data from transient parent directories requires real-engine qualification.
These results establish model/lifecycle behavior and native compilation only.
