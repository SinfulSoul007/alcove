# Native Chromium URL navigation, 2026-12-05

Before this change the address-command path ended at `loadWebsite(view(for:),to:)`.
`view(for:)` requires a WebKit store, so invoking that path from a Chromium
store reaches a precondition. Native restoration separately prepares a blank
page without loading the saved destination.

The controlled-source fixture in
`scripts/BrowserNativeURLNavigationChecks.swift` exercises the production
BrowserStore and its real tab models. The external engine boundary is the
controlled part. Its first three assertions can run with
`ALCOVE_NATIVE_URL_RESTORE_ONLY=1` to observe the missing restore load without
reaching the existing address-entry precondition. The executable refuses to
run outside `CaptureRuntime.qualified()`.

The bridge is the pinned public SDK method
`ArdiaCoreTab.loadURL(_:userInitiated:)`, declared in `ArdiaCore.h`. The source
owns once-only initial navigation for each made-ahead native page, while
subsequent explicit commands retain permission to navigate that same page.
Native source, binding, owner, profile, private scope and model attachment must
remain current across every reentrant boundary. A model-validation closure
provides the final fence after native ownership queries and before loadURL.

Entered addresses continue to use `Address.resolve` and site-search policy.
Saved/new-tab native targets accept HTTP(S) and valid chrome-extension URLs;
file, script and external protocol targets must not gain a native load route.
Extension URLs remain subject to the engine's existing extension policies.
This work does not qualify every Chromium navigation initiator or general
security routing, and does not introduce certificate or TLS exceptions.

The pinned disposable-CI RED run, source
`42467c7868def6dac80e24effc1acbf8b75f8c70`, run `47573045415`,
observed the expected two missing-load failures among three restore checks.
Preservation of the saved destination and title passed. The initial fixture
also compiled and linked on the host without execution.

Normal profile navigation additionally needs a durable metadata transaction:
the existing `update`/`save` path debounces its write by 350ms, which lets engine
dispatch precede a failing save. The full fixture now checks the encrypted
document from inside the engine-load boundary and forces a write failure with
a MetadataStore targeting an owned temporary directory. It uses an explicit
symmetric key and never requests a Keychain key. The existing
`commitQuickDocument`/`commitProfileDocument` transaction supplies the
write-before-dispatch path, including the new tab and its selection.
The second pinned qualified run, source
`7dd05979a25f074377fbe135685d844b8113d0a6`, run `47574010675`,
ran all 29 checks: the 27 native/private/restoration/reentrancy checks passed,
and exactly the two normal persistence assertions failed. That demonstrates
the asynchronous save defect before replacing it with the durable transaction.

An empty native window intentionally becomes ready without loading a profile.
Publishing its first visible URL causes BrowserProfileBindings to load the
exact profile, briefly pausing native preparation. Loading before publishing
that URL cannot start this process. A pending explicit request therefore needs
to retain only weak native-source authority, the exact original attachment,
owner/profile/private/space/window context, selection generation and target.
It must survive the expected binding pause, retain its user-initiated flag,
and lose authority after detachment, shutdown, source replacement or a new
selection generation, including a selection/source identity ABA.

The expanded fixture adds private/normal binding-pause/resume, attachment and
selection ABA, and a new-tab write-failure case. One candidate document
transaction commits the tab, target, favorite shelf and selection, so a failed
save cannot publish a new selection or allocate a page. A single weak-source
pending explicit intent survives its own lazy-binding pause. Detachment,
shutdown, lost profile authority and changed source/selection generations
revoke it. Restored destinations retain a separate once-only initial load.

The expanded test-first source
`ae22766cf03f0d22972762f675ca803b07e0f61b`, run `47574654603`,
observed all 11 expected failures in 38 checks before these changes. The final
38-case candidate, source
`096c5b6141669d9329e6d9f50317dcceb48039c4`, run `47575921889`,
passed all 38 checks with zero failures in the qualified disposable runner.
Its original artifact is `15955998795`, ZIP SHA-256
`48d5803e5d90f943436d978229304cf1994e366d21b85d1079b05c7502919a04`;
all 835 tracked inputs were authenticated before/after. The fixture also
compiled and linked locally without execution.

Two additional UI regression checks are now test-first: preserving new-tab
intent after a source refusal and preventing an older reentrant error from
overwriting a newer successful command. Their qualification is pending.

Native/AppKit fixtures and the vendor engine are not executed on the host.
Host verification is limited to Foundation execution and native compile/link.
