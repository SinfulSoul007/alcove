# Connection information Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Explain the current page's transport and inspect its certificate without changing trust.

**Architecture:** A pure origin/status description feeds a shared SwiftUI control. A captured native-page identity fences asynchronous certificate copying and a parent-owned read-only sheet.

**Tech Stack:** Swift/Foundation, SwiftUI/AppKit/WebKit, public Security and SecurityInterface; macOS 14 minimum.

**Spec:** docs/superpowers/specs/2026-12-05-connection-information-design.md

## Global Constraints

- Canonical origin only: no credentials/path/query/fragment; ASCII host <=253 UTF-8 bytes; preserve IPv6/nondefault ports.
- Completed matching committed HTTPS navigation and server trust required for encrypted status/certificates. No website-safety claim.
- Never modify trust, exceptions, policies, Keychain or saved data. Copy chain off the main actor and recheck exact ownership before accepting it.
- Host execution Foundation-only; native runtime on a qualified disposable runner/visible official VM only.
- Preserve macOS 14 and all existing full-browser/motion/release gates; no new DMG claim from component evidence.

## Review Focus

- A failed provisional navigation must not attach the previous origin's trust to the new address.
- Same-URL reloads and away-and-back source moves revoke an in-flight certificate result.
- A foreground Peek in Quick Browse must not display the underlying tab's certificate.
- User-info, Unicode host spoofing, IPv6 and unusual ports must not corrupt the displayed origin.
- The native certificate view must never expose editable trust controls in private or normal windows.

---

### Task 1: Origin and transport policy

**Files:** Create Sources/BrowserCore/ConnectionInformation.swift and scripts/ConnectionInformationCoreChecks.swift; modify scripts/build.sh.

**Interfaces:** `ConnectionInformation.init(url: URL?, committedURL: URL?, isLoading: Bool, hasOnlySecureContent: Bool, hasServerTrust: Bool)`. Expose Equatable `kind`, `origin: String?`, `title`, `message`, `symbol`, `canInspectCertificate`; kinds encrypted/mixed/unencrypted/loading/internalPage/localFile/extensionPage/unavailable.

- [ ] Write Foundation-only assertions with literal expected origins/status for completed HTTPS, mixed, no trust, HTTP, loading, unmatched committed URL, credentials/query stripping, punycode, IPv6, default/custom ports and unknown/local/internal/extension cases. Stub interface must compile but fail missing behavior.
- [ ] Run `bash scripts/build.sh connection-information-core-test`; expected behavioral FAIL, not compiler/setup failure.
- [ ] Implement canonical origin and conservative status classification; run the same checks to GREEN.
- [ ] Commit policy/tests and record the exact RED/GREEN results; full project suite remains the final integration gate.

### Task 2: Exact-source control and native certificate sheet

**Files:** Create Sources/Browser/ConnectionInformationUI.swift and scripts/ConnectionInformationNativeChecks.swift; modify BrowserSidebar.swift, PeekPanel.swift, QuickBrowseUI.swift, scripts/build.sh and CI.

**Interfaces:** Consume Task1 policy. Produce `ConnectionInformationControl(store:web:)`, `ConnectionInformationSource.init?(store:web:)`, `isCurrent`, async `certificates() -> [SecCertificate]?`, and `ReadOnlyCertificateView(certificate:)`.

- [ ] Write native assertions for actual source/profile/window/document/presentation scope and stale async results; actual WK loopback HTTP status; native trust-editing/display disabled; real control action/owned UI. Use only empty stubs until qualified RED.
- [ ] Compile-only on host, execute on qualified disposable native CI; expected missing-feature assertion failures after positive existing-control and owned-window preconditions.
- [ ] Implement source fences and chain copying, shared accessible popover/certificate sheet and exact primary/Peek/Quick Browse wiring. Verify native checks GREEN and inspect owned captures.
- [ ] Preserve permanent focused Core/native jobs plus every existing prerequisite. Compile/link Intel and ARM, run whole Core/browser suites and record known motion failures. Do not mark complete while required gates are open.
- [ ] One fresh most-capable whole-component review of this plan's range; regrade and fix material findings in one RED/GREEN pass with green suites. Commit and push authorized feature work. No release until full browser acceptance passes.
