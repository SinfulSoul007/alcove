# Connection information

The browser currently has a decorative lock in the primary address row, with no way to inspect a connection. A working browser needs accurate transport information and certificate inspection. This component contributes to the full browser goal; renderer motion, extensions and release qualification remain separate unresolved requirements.

## Approach and ownership

The implementer chooses a shared SwiftUI popover backed by a pure BrowserCore description and an exact native-page capture. This reuses the existing shell, WebKit and macOS 14 floor. The user has already authorized autonomous inline execution without repeated design/approval menus; these choices are the implementer's, not a new user decision.

A custom certificate renderer duplicates Apple's parsing and accessibility behavior. A native trust-editing panel offers unnecessary system changes. Use public SecurityInterface SFCertificateView with trust editing and trust display explicitly disabled; details stay available.

## Behavior

- Show a separate accessible Connection Information button in the primary address row, primary Peek and Quick Browse address row. Each resolves its own exact WKWebView; Quick Browse uses its foreground Peek when present. Do not create or wake a page merely to inspect it. Unsupported/unloaded pages must not claim a secure connection.
- Show a canonical origin, excluding credentials, path, query and fragment. Display ASCII/punycode host names, preserve IPv6 brackets and nondefault ports, omit HTTPS 443/HTTP 80. Reject malformed, non-ASCII or over-253-byte hosts from this display. Other schemes do not show full addresses.
- HTTPS can say "Connection encrypted" only when the page is not loading, its committed history item matches the current URL, it has server trust and hasOnlySecureContent is true. With trust and insecure subresources, say "Some content is not encrypted". HTTP says "Connection not encrypted". Loading, unknown transport, local file, extension and Alcove pages get distinct neutral descriptions. Encryption never implies that the website is safe.
- Certificate inspection is available only for a completed matching HTTPS navigation with server trust. Copy its chain off the main actor using the public thread-safe API; do not modify/evaluate trust explicitly, add exceptions, install certificates, change policies or access passwords. The platform copy API may evaluate internally; keep that work off the UI thread.
- Capture store, source, owning window, profile, URL, document and presentation identities. Recheck all of them before accepting an asynchronous certificate result or opening its parent-owned sheet. Reject same-URL reloads, profile handoffs/erasure, retirement, shutdown and moved windows. Show a neutral stale/unavailable message rather than certificates from another page.
- Show the certificate chain with a selectable certificate and read-only native details in a sheet titled for the captured origin. No persisted connection metadata, telemetry or new preference. Private browsing follows the same memory-only inspection path.

## Verification

Foundation-only policy checks exercise literal origins/status, credentials, IDNA, IPv6, mixed/loading/mismatched and internal/unknown cases. Native controlled-source checks exercise real source ownership, asynchronous stale-document rejection and read-only certificate view configuration. A qualified disposable macOS runner must compile and execute native checks and capture only its owned UI. Host execution remains Foundation-only; host native work is compile/link-only. Full Core/browser tests and existing motion/release gates remain required before shipping. One fresh whole-component reviewer at this plan's end, then one material RED/GREEN fix pass.
