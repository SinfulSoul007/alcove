# Alcove native page backend boundary

The full goal remains a releasable Arc-like browser with smooth native UI,
original welcome animation, customization, updates and a working extension
marketplace. The selected direction is one maintained Chromium backend beneath
Alcove's existing native interface. The signed reference now qualifies unchanged
original uBlock installation, options/editor, causal filtering and saved rules
after normal restart (run47204175035); it does not qualify Alcove's custom host.

This phase implements the shared page/navigation boundary in Alcove itself.
It is the first migration step, not a replacement definition of completion.
The public WebKit preview and frozen visual-test checkout remain unchanged.

## Approaches and decision

- Rewrite the UI around a Chromium WebUI fork: discards the existing native
  sidebar, Spaces, folders, Easel and onboarding implementation.
- Add a user-selectable second engine: duplicates user-facing compatibility,
  private storage, permissions and extension behavior indefinitely.
- Preserve native UI and introduce a backend boundary: chosen engineering
  approach under the user's instruction to continue implementation. It permits
  qualifying Chromium without dropping working browser behaviors.

## Required boundary behavior

BrowserCore owns a Foundation-only page context and navigation commands. Context
identifies the exact page object, owning browser-store lifetime, profile and
private/regular scope. It is runtime identity, not persisted user data. Commands
are resolved against current state, and a context change between reads cancels
the command. Back/forward require current history availability. Reload/stop
chooses the current loading state. No URL-loading API is added until website
protection and fullscreen retirement are migrated together.

Browser's native page protocol exposes a currently owned NSView plus that
Foundation contract. A weak WebKit adapter validates store ownership, profile,
data-store identity and shutdown/data-operation state before every read/action.
It never retains a tab after closure. Sidebar, native menu and quick-window
navigation resolve the active page again at command time. Existing WebKit
permissions, capture, fullscreen, download and extension behavior continue
through their existing implementations while those boundaries are migrated.

The Chromium adapter uses the pinned ArdiaCore header's real ArdiaCoreTab,
ArdiaCoreProfile and ArdiaCoreWindow API. It verifies actual tab/profile identity,
private mode, destroyed/closed state and owner membership before accessing the
native view or navigation methods. It must compile against the authenticated
header; a placeholder or emulated Chrome API is insufficient. It is conditional
on the real module being present and must not advertise a runnable Chromium
consumer app before normal signed-host execution.

## Verification and remaining migration

Use meaningful Foundation tests for stale owners/profiles/private contexts,
loading-state changes, disabled history and backend rejection. Compile the
existing app and both adapters. Run all applicable non-GUI baseline checks; the
complete repository GUI suite runs on disposable GitHub-hosted macOS, not the
user's desktop. Preserve the existing visual/feature release gates.

Next phases still require engine startup/run loop, native window/page creation,
profile/private lifecycle, URL/security preflight, observations, downloads,
website permissions, media/fullscreen/capture, extension UI/update flows and
existing Arc-like feature verification. Legitimate matching-Team signing and
sealed custom-host runtime remain required before consumer activation. No
engine sandbox/library-validation downgrade or host GUI execution is allowed.
