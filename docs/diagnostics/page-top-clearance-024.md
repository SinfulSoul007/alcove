# Normal-window page clearance investigation

Baseline: public preview source 4f840c2c5cb479a6257f430f333e0db86df14576.
The installed captures show a blank band inside the page above actual content.
BrowserUI explicitly reserves max(0, chrome.pageTopInset - 8) even with the
sidebar pinned. NativeWindowChrome owns an empty unifiedCompact toolbar which
provides normal traffic-light alignment. Root hosting safe-area regions and
EdgeToEdgeWebHost safe-area insets are already disabled.

Single hypothesis: pinned-sidebar clearance can be omitted while the existing
native toolbar remains, without obscuring or intercepting the top of the page.
Before changing production, characterize a shown native window with the exact
unchanged NativeWindowChrome source, a zero-safe-area host, and the same relevant
padding/spacer arrangement. Compare current pinned clearance, zero pinned
clearance, and existing collapsed clearance using the same nonpersistent WebKit
document. Record native geometry, native hit targets, trusted page click counts,
and raw own-process compositor captures on macOS 15 and 26.

This small fixture characterizes the titlebar boundary; it does not qualify the
complete BrowserUI or authorize a product change if content is intercepted.
No browser profiles, Keychain, private APIs, broad screen capture or host GUI.
