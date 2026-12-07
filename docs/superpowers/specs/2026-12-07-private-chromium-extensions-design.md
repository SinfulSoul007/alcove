# Private Chromium extension installation design

Intent: private windows can explicitly install original uBlock before visiting a
site, using their isolated native group. General private extension management
and real filtering qualification remain broader browser requirements.

The chosen approach uses the exact already-owned transient regular parent behind
the held OTR profile. Reusing a saved account as parent would mix unrelated account
state; guessing another private path would not establish ownership. This is an
implementation choice under the user's instruction to build autonomously.

The normal profile binder accepts explicit extension demand without a fake URL.
A separately minted extension namespace and typed private scope require the held
OTR/parent identities, directory descriptors, window generation, engine lifecycle
and exact storage authority. Preparation has a 30-second deadline. Native callback
checks remain cache-only, with SDK/filesystem checks after delivery.

The existing pinned original package is reviewed for private data access, developer
mode, manual updates and possible disk persistence. Publication retains root,
owner, record and revision descriptors, including verified reused packages.
Normal installation keeps private access off. The private transaction verifies
the exact installed ID/path and policy, configures once, then confirms a fresh
enabled incognito registry row. Reload-only states permit bounded read-only
rechecks, never repeated permission writes. Late callbacks do not retarget work.

Primary files: EnginePrivateExtensionsNamespace.swift, EnginePrivateExtensionActivationSession.swift,
EngineOriginalUBlockInstallation.swift, EngineWindows.swift, EngineProfiles.swift,
EngineApplication.swift, ExtensionPackage.swift, BrowserProfileBindings.swift,
ChromiumOriginalUBlockInstallation.swift, ChromiumPrivateUBlockInstallation.swift,
ChromiumPrimaryWindows.swift and ExtensionControls.swift.

The verified source/evidence and unresolved release work are in
[the checkpoint](../../research/2026-12-07-private-chromium-extensions.md).
