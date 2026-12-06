# Native website permissions qualification

The full browser goal remains active. This checkpoint adds permission handling to the opt-in native application composition. Public main remains WebKit; no new DMG or installed Chromium runtime is qualified here.

## Qualified source and results

Qualified product source: `7153bb71d9ebf1fabadf88e60b947a00e01b8fc0`.

[Final hosted qualification](https://github.com/SinfulSoul007/alcove/actions/runs/47441310130): all9 jobs SUCCESS, **2106 checks,0 failures** across the selected macOS15/26 Core, source/application, WebKit routing, fullscreen, output, Quick and extension UI suites. The total includes84 permission lifecycle checks and331 source/application checks per OS. This is the affected suite, not a claim that every browser feature was tested.

All9 original artifact ZIP digests, all696 tracked worker files before/after EACH job, every selected command exit/assertion count, and actual SDK input receipts were authenticated independently. The real pinned SDK compiles/links all3 stages with175 browser sources and232 unchanged input hashes; permission composition, cached identity fence and the actual resolvePermission:result:remember: selector are present. No host app/GUI/vendor-engine execution, signing changes or runtime protection changes.

TerminalMac separately passes **331 checks,0 failures** on byte-identical product code. The VM was synced cleanly to7153bb7 after checking the corrected file's exact fetched Git blob. All owned preview/test windows were closed. The Mac remains awake for continued work.

## Native behavior and review fixes

The typed payload is `{id,origin,permissions}` plus the actual native tab; dismissal carries its ID. The requesting frame origin is displayed separately from the top-level document. Up to64 requests queue with one owned sheet per physical window. Duplicate live/recent IDs cannot resolve twice;4096 recent terminal IDs are retained. Native callbacks only capture cached scope; actual queries, sheets and replies leave delivery.

Normal Allow/Block request saved site decisions; Not Now dismisses. Private choices send remember=false. The engine grants temporary access only for types that support it. Its r-prefixed file-restoration path always grants once, so that sheet explicitly describes reopening chosen files for this request. It makes no persistent-grant promise.

A single fresh review found0 Critical,5 Important and3 Minor issues. All5 material issues were fixed in one RED-to-GREEN pass:

1. Selected tab/visible outer window were insufficient. Exact source attachment, saved binding, NativePageHost, native view, owning window and visible bounds are now required. Hidden, detached and offscreen tests first failed and now pass.
2. Cached metadata flags did not prove a held writer lease. The exact normal writer's live lease is validated around native queries. Releasing that lease while leaving its property/flags unchanged first reproduced the failure and now revokes access. Private decisions remain independent of normal metadata/key access.
3. The last source query could replace a writer or commit a document. Writer identity is frozen and the actual target ends with cached original attachment/record/document-epoch/owner checks after all native queries. A valid writer replacement during source.isCurrent first failed and now passes. The actual cached-fence API first produced compile RED, then passed real SDK typecheck/link qualification. Installed document-event timing remains a runtime gate.
4. Retired sheet cleanup depended on weak coordinator lifetime and queue order. Cleanup now owns its retired request independently. A reordered terminal drain with coordinator release first failed and now removes the sheet and observer.
5. Engine dismissal could not revoke an outgoing or overflow response. Exact reply tokens remain cancellable through teardown/final validation until resolver handoff. Teardown dismissal, final-query dismissal and overflow dismissal first failed and now send no redundant callback.

The first fix-pass source66e078f passed330/331 VM checks. An AppKit probe showed clipsToBounds=false and a nonempty visibleRect(-10000,0,520,372) outside page bounds(0,0,440,280). The guard now requires visibleRect to intersect the exact host/page bounds; the original offscreen assertion was preserved. [First hosted run](https://github.com/SinfulSoul007/alcove/actions/runs/47439336098) likewise failed that sole assertion on both OS versions:2104PASS/2FAIL, seven jobs successful. All9 archives and696 worker input files per job were authenticated and retained as failed diagnostic evidence. It is not an eligible qualification. The corrected7153bb7 source earned the final2106/0 result.

Production native normal/private/file-restoration sheets were directly viewed in the VM, including exact origin, all camera/microphone/clipboard capabilities and action labels. Physical Escape returned dismiss, normal Block returned block, and private Allow returned allow. These owned fixtures made no real website/device grant.

## Engine provenance

Ardia source: `4a1798f6c0b6fed46834c88ca51e9c8c278074c2`.
Permission implementation: Git blob `e7af0fcfbd54475cb3f877612ffece542e93dcdd`, SHA256 `aad11eda2b162520197e203fb1d2625dca2b77aa80fdb25f055ba0ce419ed4a1`.
Header SHA256: `230284b6c56fea1c6e687ef591e8e71375291ac6948f583be836b7a8a0bd282d`.
Framework SHA256: `654c69079880c5352f802fb1f854f679eaccf4a027d39366dd8bb730e5d3e4fb`.

No separate permission database, website-script grant, default-profile fallback or security/signing workaround is introduced. Other mandatory services remain supplied by the existing application service factory. Permissions are consumed once by the concrete new service.

## Deferred minors

- Harden the decoder against malformed IP-literal and percent-encoded host strings. The pinned sender ordinarily supplies canonical origins; this must be addressed before broadening the adapter.
- Remove the unqualified promise of a later native site-permissions settings route or qualify that route before activation.
- Remove the duplicate import ArdiaCore in ChromiumPrimaryWindows.swift.

## Rulings made

1. Continue the authorized incremental permissions component without repeated design/integration questions; keep public native activation gated. A wrong scope decision could misrepresent an untested native browser as ready.
2. Use the pinned r-prefixed file-restoration contract for honest one-request copy. An SDK payload change requires requalification or the copy could misstate persistence.
3. Perform the one whole-change review before final hosted qualification so material fixes land in the final tested source. Review does not substitute for runtime evidence.
4. Installed delivery, persistence, actual private isolation and OS device outcomes remain genuine-runtime gates. UI/fixtures and remember=false alone cannot establish those privacy outcomes.
5. The C++ sender omits unknown kinds before constructing its payload. Swift rejects unknown values it receives, but no reachable mixed unknown/known group was established. Grouped capability disclosure remains an engine qualification gate; assuming otherwise could hide requested access.
6. Signing, installed helper roles, native publication and the rest of the browser remain full-goal gates. This component cannot justify an untested public native release.
7. Complete exact-source VM/hosted qualification, restore baseline CI and finalize documentation before declaring this checkpoint qualified. Omitting that evidence could misattribute a test result.
8. Use the strict authenticated artifact checker for final task completion instead of rerunning unchanged GUI suites. It validates all nine original archives, inputs, exits and assertion counts; a validator error could misattribute qualification. Final product Sources/scripts/Resources/Info/Package bytes are compared to the qualified commit.

## Remaining browser gates

Genuine installed native runtime/signing, real OS permission dialogs and persistent/OTR settings still need real engine execution. Public activation also requires all-initiator URL policy, remaining browser services, extension marketplace/full uBlock installation/update qualification, private erasure, sidebar rendering, Intel/performance and packaging. No new release is implied by this checkpoint.
