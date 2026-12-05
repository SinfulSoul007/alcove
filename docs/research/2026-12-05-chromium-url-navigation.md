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
owns once-only initial navigation for each observed native page, while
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
`commitProfileDocument` transaction is the intended write-before-dispatch path.
Its implementation and final qualified verification are pending.

Native/AppKit fixtures and the vendor engine are not executed on the host.
Host verification is limited to Foundation execution and native compile/link.
