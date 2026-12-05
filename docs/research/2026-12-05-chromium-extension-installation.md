# Chromium extension installation source slice

The missing installer was distinct from the reviewed consent and installed-extension manager. Alcove's prior package review/download actions belonged to `WKWebExtension`; Chromium had no native local-install adapter or ordinary service invocation. This increment supplies that adapter and additive native-manager actions while preserving the WebKit installer, native catalog and consent policy.

`EngineExtensionInstallationCommand` preserves an explicitly selected local directory or CRX path, produces the engine's `{"path":"/absolute/path"}` JSON and accepts only a native `{"id":"32 lowercase a–p characters"}` success reply. Acknowledgement-only, malformed-ID and native-error replies cannot claim installation. The Foundation session defers side effects, keeps the exact original profile capability, consumes one reply, fences cancellation/reentry and reports timeout without retrying or claiming rollback. The final scope check also rechecks engine readiness before publishing success.

`ChromiumExtensionInstallation` presents the native file chooser for a named normal profile and calls only the fixed public `ac_extensions_install` or `ac_extensions_install_crx` export through the existing public C ABI/reply tokens. It requires the held scope and callback-safe availability predicate, latches authority withdrawal, cancels on source-window close, and owns chooser/observer/reply cleanup through completion, cancellation, stop and deinitialization. One source window cannot replace a pending selection. At most eight selections are held.

The unpacked chooser explains that loading enables developer mode and that Chromium continues using the selected directory. This supports the unchanged original-uBlock Chromium package after the user extracts its upstream ZIP. ZIP bytes are never relabeled as CRX, component-loaded, rewritten or converted into a WebKit package. The CRX path uses Chromium's ordinary verification and install-warning transaction. Runtime prompts may legitimately require profile-only consent when the engine supplies no presentation tab; the existing nil-tab refusal is preserved pending explicit integration of that transaction.

The native manager offers Chrome Web Store, Original uBlock Releases and Load Unpacked Extension. Its optional actions default to absent for existing callers. The registry owns one installer per manager entry, uses the existing held original-profile capability/lifetime, attaches the chooser to the manager window, cancels through source/manager teardown and refreshes the actual catalog only after a validated native installed-ID result. Typed action errors remain visible without changing catalog entries optimistically.

The fixed browse destinations are the real [Chrome Web Store](https://chromewebstore.google.com/) and [original uBlock releases](https://github.com/gorhill/uBlock/releases). Their manager action retains the original source/attachment/owner/profile identities. It explicitly selects the original profile's Space if necessary, requires its native binding to be ready, then opens and navigates a new Chromium tab. An unavailable binding produces visible feedback; there is no deferred replay or WebKit fallback. Opening a release page is not an extension install or update proof. CRX installation is explained as unavailable in this preview; no CRX action is offered until its profile-only consent integration is qualified.

## Authenticated SDK contract

The read-only source is Ardia `4a1798f6c0b6fed46834c88ca51e9c8c278074c2`, authenticated in the existing spike's `references/extension-contract/authentication.json`. `ac_extensions.cc` SHA256 is `bc46a6b97633d5e8769fe1fe6bd7aa817e186b740fbc6ae4109abf28754e085a`. Its ordinary unpacked installer is at lines 343–400 and CRX installer at 402–433. Both individual service exports are present in the unchanged pinned image. The generic dispatcher is not used.

The public Objective-C header SHA256 is `230284b6c56fea1c6e687ef591e8e71375291ac6948f583be836b7a8a0bd282d`; image SHA256 is `654c69079880c5352f802fb1f854f679eaccf4a027d39366dd8bb730e5d3e4fb`. No vendor bytes, signature, sandbox, hardened-runtime or library-validation settings were changed.

## Verification and integration contract

Behavior-first checks initially failed 3/3 on the unavailable new destinations/chooser command. Implementation then exposed an encoded-NUL URL boundary case; it was refused before handing a path to the C API. A further final-scope shutdown test failed 1/30 before the readiness fence, then passed. Final Foundation results: installation **30 checks, 0 failures**; the unchanged management/lifetime regression suite **45 checks, 0 failures**. These run only Foundation decision code and test transports, never the vendor engine or AppKit GUI.

The new guarded native action fixture was first pinned with an empty compiling action interface and callback-registration-only load stub. Qualified disposable CI source `42467c7868def6dac80e24effc1acbf8b75f8c70`, run `47573045415` / job `145840034079`, produced 15 checks with 14 expected failures and the existing no-installer caller passing; there was no compiler or fixture error. The premature model/UI candidate was deleted, including its temporary copy, before that checkpoint. Fresh implementation followed those actual failed assertions. Post-implementation native behavior remains pending the final combined GREEN qualification.

Full Browser source typechecking against the actual pinned SDK completed with exit 0, followed by a fresh warnings-as-errors pass after the final cleanup change, also exit 0. The canonical `swift test --filter BrowserCoreTests` command fails before tests with the already recorded installed-CLT `BuildServerProtocol` symbol mismatch (exit 134); host developer tools were left unchanged. The AppKit/manual full suite is not executed on the host.

The installation adapter's integration contract is:

- `chooseLocalPackage(kind:from:profileName:scope:cachedCurrent:observe:complete:)`, with `.unpacked` or `.crx`, for native menu/manager actions. `cachedCurrent` reads host caches only; `scope.isCurrent` performs deferred exact-profile validation.
- A retained returned cancellation handle plus source/manager close and `stop()` lifecycle calls. The native manager now owns those handles, displays failures and refreshes the actual catalog after validated success.
- Native Chromium navigation for both fixed browse destinations through the manager's original normal profile. The new route is source-checked and requires ready native bindings.
- Explicit profile-only native consent ownership before CRX requests with nil presentation tabs can be approved. No focused/default profile guess or nil-tab bypass is introduced here.

This is source and compile qualification only. Genuine installation in Alcove, original-uBlock filtering/cosmetics/popup/options, persistence after restart, update delivery, native chooser event ordering and signed runtime distribution remain unqualified. Original uBlock has only run in the unchanged signed reference browser so far.
