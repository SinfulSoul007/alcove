# Native Chromium URL navigation, 2026-12-05

The Chromium address-command path now reaches the pinned public
`ArdiaCoreTab.loadURL(_:userInitiated:)` bridge. Previously it called
`loadWebsite(view(for:),to:)`, whose WebKit-store precondition rejected Chromium
navigation. Restoration separately prepared a blank page without loading its
saved destination.

Normal URL commands and public `newTab(url:)` calls use the existing
`commitQuickDocument`/`commitProfileDocument` transaction. The requested target,
favorite shelf, new tab and selection become durable before publication or
native page allocation. This includes URL tabs in inactive Spaces. The forced
write-failure checks preserve the previous model, selection and encrypted file. Private
commands use the existing in-memory document transaction; the fixtures supply
explicit keys and never request a Keychain key.

A blank native window intentionally becomes ready without loading a profile.
Publishing its first URL starts the existing BrowserProfileBindings coordinator.
One pending explicit request retains a weak source and the original attachment,
owner/profile/private/space/window context, selection generation and target.
It survives its own lazy-binding readiness pause and retains
`userInitiated:true`. A monotonic authority-withdrawal epoch is captured before
publication, so withdrawing and restoring authority cannot revive a request
that has not yet been stored. Readiness pauses do not advance that epoch.
Detachment, shutdown, source replacement and new selection generations revoke
old intents, including source/selection identity ABA.

The source owns once-only initial loading; restored targets use
`userInitiated:false`. Immediately before an explicit SDK call, the source runs
the caller's model-validation closure after its native ownership queries.
An explicit `true` result means the SDK load was irrevocably issued. Later
authority changes suppress stale UI success without rolling back or replaying
that load. An already-satisfied initial request can return `true` without
reloading.

Once native preparation has been attempted, an unconfirmed new page keeps its
recoverable tab model. A refused request reopens the address editor for that
same tab, preserving the original page and avoiding metadata-only deletion of
a physical page. Older reentrant failures cannot overwrite a newer command.
The extension manager submits one target-bearing command through this shared
controller; it no longer inserts an empty tab that invalidates readiness before
submitting the URL. Its composition is tested with the real profile coordinator.

Entered addresses retain `Address.resolve` and site-search policy. Native page
loads accept HTTP(S) and valid chrome-extension destinations; file, script and
external protocol targets do not gain an engine-load route. Native Easel views
remain app-owned views. Extension destinations retain the engine's extension
policy. These checks do not qualify every Chromium navigation initiator or
general security routing, and introduce no certificate or TLS exceptions.

`scripts/BrowserNativeURLNavigationChecks.swift` runs the production
BrowserStore, saved models, encrypted metadata transactions and profile
coordinator against controlled external engine/profile boundaries. It refuses
execution outside `CaptureRuntime.qualified()`. The verified test-first sequence
for the final review fixes is:

| Source | Qualified run | Native navigation result |
| --- | --- | --- |
| `f8d7ab418e200bed1f6833098c1c83ea0926addb` | `47576442872` | 40 checks, 2 expected UI-intent failures |
| `d050c20b0bb0f9b905c6f82955853d93145bd22f` | `47578577934` | 48 checks, 8 expected controller failures |
| `cd1c71694fecf2dbdd84dbba7146738617a8ee75` | `47579189399` | 48 checks, 0 failures |

The 40-case RED reproduced new-tab refusal/retry and newer-command reentry.
The 48-case RED reproduced active/background public URL durability, failed
writes, authority withdrawal during publication and after issuance, physical
page/model retention, and manager browsing through lazy profile coordination.
All those cases passed in the final qualified run.

The final original artifact is `15956929176`, ZIP SHA-256
`ea9037b240bf1955527f3888f2753db19fe69c169da7dc9ca1c6eb2d46436e4a`.
All 841 tracked inputs, their before/after hashes and the Xcode 26.5 environment
were authenticated. The native fixture also compiled and linked locally with
no diagnostics, without execution. Native/AppKit execution occurred only in
the qualified disposable runner. These results qualify the controlled
controller boundaries; they do not demonstrate vendor-engine runtime,
network/security behavior, performance or release signing.
