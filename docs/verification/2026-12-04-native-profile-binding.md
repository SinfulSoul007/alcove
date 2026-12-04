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
  candidate c8b548e9. Qualification is still in progress at this checkpoint.

TerminalMac separately passed 235, 274 and final 275 source assertions on the
corresponding frozen candidates. Tests use explicit temporary encryption keys.
The original test setup failures in CI47397695702 are retained: the constructor
assertion ran after a window event, and profile creation selected a new Space
while the fixture edited the old one. An unchecked test callback index caused
that test executable's trap. Correcting the setup changed no production code.

## Remaining gates

The whole-change review and final affected CI run are pending at this checkpoint.
Native profile clear/delete, cross-profile page transfer/reload, all-initiator URL
protection, permission/download/extension services, a genuine installed native
runtime and signing identity, Intel support, sidebar paint, performance and
packaging remain required before public activation. Physical absence of private
browsing data from transient parent directories requires real-engine qualification.
These results establish model/lifecycle behavior and native compilation only.
