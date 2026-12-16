# Native primary-window integration

Connect the existing AppDelegate's normal/private/restored primary windows and
menu routing to the owned Chromium window/root, while preserving the WebKit path.
This continues the authorized full-browser goal; the user waived repeated design
approval questions. The architecture below is an implementation choice, not a
claim that native runtime or the complete browser is already qualified.

## Approach

Inject an internal main-actor primary-window provider into AppDelegate. Capture
its engine once for all new stores. The actual Chromium provider uses the existing
profile-free startup factory and ChromiumWindowPresentation. It preserves the
engine's NSWindow delegate, content and close implementation. Default AppDelegate
construction retains the current WebKit path. Public main.swift stays WebKit.

Scanning arbitrary BrowserNativeWindowHost containers would be ambiguous because
embedding tests permit multiple roots in a physical window. A second AppDelegate
implementation would duplicate metadata restoration, menus and writer leases.
Use the existing registered-window maps and one explicit creation boundary.

## Requirements

- macOS 14 minimum. Actual Chromium implementation remains under canImport(ArdiaCore).
- All new normal/private stores inherit one immutable application engine.
- Native creation must allocate no WKWebView, WK store/controller or WK window subclass.
- Register the actual native window/owner/primary lease before mounting its UI.
- A failure before registration releases the unpresented logical lease. A failure
  after registration retains the writer/lease until confirmed native close.
- Continue other restored windows after one creation failure; release all failed,
  unregistered restoration leases. Retain registered windows and saved data.
- Creation errors remain inspectable for the later application startup/error UI.
- Provider ownership must reject confirmed-closed/stale native windows immediately,
  including before deferred logical cleanup. Reopen/metadata callbacks must not
  resurface a physically closed window. Closing-but-cancellable windows retain
  presentation and logical ownership until actual closure.
- Keep physical ownership separate from presentation eligibility: a failed UI
  mount retains its close handling and lease, while reopen creates usable UI.
- Retire confirmed-closed placeholders before restoration, holding a temporary
  writer lease across that handoff. Old cleanup must not detach a replacement's
  source or remove its current primary-window registration.
- Native close veto runs inside EngineNativeEvents. Host notifications are handled
  after complete native delivery with exact window/store/owner/lease validation.
- Cancelled close retains the same window/store/lease. Confirmed close detaches
  that store's native source, releases its lease once and removes registration.
- Preserve engine-owned NSWindow delegate/content/foreign subviews. Remove only
  the provider's BrowserNativeWindowHost subtree and observations.
- An unbound native startup window closes through CmdW without requiring a page
  source; its physical engine close still owns any before-unload/download decisions.
- Closing the last window leaves the application running. Preserve saved tabs,
  folders, Favorites, private isolation and restored frame/focus behavior.
- Active native navigation uses the exact registered store's primaryPageBackend.
  Keep WK Peek, Quick and fullscreen command routing precedence.
- Provider/terminal UI cleanup is idempotent; no native query after engine shutdown.
- No host GUI/app/engine execution, signing bypass, sandbox or runtime weakening.

## Scope and verification

Add meaningful AppKit integration checks using an actual owned NSWindow and a
test provider: engine inheritance, metadata-waiting startup, real menu close,
native backend routing, restoration, failure ownership, close cancellation,
stale notifications, foreign view/delegate preservation and cleanup. Run only on
the dedicated VM/disposable macOS runners. Preserve all existing WK checks and
compile the complete actual native consumer against the authenticated framework.

This component supplies window/menu integration to the application role bridge.
That later bridge still must defer AppKit until engine startup, handle quit/cancel
and startup error UI, and bind exact registered normal/private storage keys.
No guessed private parent, WebKit fallback or arbitrary native URL loading.
Native popup/Quick services, permissions, downloads, extensions, protected
navigation, genuine signing, visuals and installed release qualification remain
activation gates. Do not activate the public native entry with an empty UI shell.
