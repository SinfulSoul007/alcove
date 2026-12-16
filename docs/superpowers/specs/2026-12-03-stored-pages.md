# Stored native page bindings

Keep the full Arc-like browser, visual, customization, animation, extension and
update goal. This step connects native physical pages to saved tab IDs and the
existing browser model. It does not activate Chromium or qualify native rendering.

## Identity and lifetime

Use a nonpersistent EngineStoredPages table for one logical browser model.
Normal windows share that model/table; independent private models get separate
tables. Profile/private/window authority remains the production EngineApplication
and EngineWindowSession, rather than the saved model's logical assignments.

A StoredPageBinding has a fresh generation UUID, stored tab UUID and exact
PageContext. Weak page/window/application references prevent keeping closed native
resources alive. Binding requires an open owned window, registered current context
and matching private mode. A different live page cannot claim the same stored tab,
and one physical page cannot claim two stored tabs. Rebinding the same physical
page after a real window move preserves its stored ID and changes generation;
old tickets must fail. Closed/deallocated pages can be replaced, and old callbacks
cannot update the replacement. A metadata-only known-ID lookup grants no action
or presentation authority. Do not call native getters after engine shutdown. Capture application authority
revision and table generation across native queries, then recheck after the final
query so a transient suspend/resume or nested binding cannot commit stale state.

The actual ChromiumStoredPages provider uses that table, the real page adapter
and native tab delegate. It observes title, URL/loading/progress/favicon/navigation
and audio changes, including same-document URL changes. Persist the navigation
entry explicitly marked committed, never the provisional visible URL or a made-ahead
initial blank. Delivery is coalesced until after native callbacks unwind;
current binding/profile/owner must be revalidated at delivery and consumption.
Do not steal another tab delegate. The provider does not load URLs, close tabs,
remove bookmark rows or claim window refusal/native security policy.

## Existing model integration

BrowserPageSource resolves a stored tab into its binding, backend and metadata.
BrowserStore attaches one source to a specific native owner only before it has
WebKit pages, with matching private mode and loaded metadata. An attached source
resolves navigation by stored ID with no WebKit fallback. Metadata updates require
the same source/generation/window/profile/private scope and current tab identity.
Preserve title/pinned-title/home URL, folder/favorite membership and existing
session persistence. Native physical closure alone must not delete saved rows.

Each source attachment has a fresh generation distinct from the page binding.
Observer registration and refresh must retain that exact generation, including
when reentrant callbacks detach and reattach the same source/owner. Old callbacks
and retained backend wrappers stay revoked after reconnection. Recheck the pure
model attachment after the final source query before direct navigation dispatch.

WebKit's current navigation, Peek and live capture paths remain unchanged when no
native source is attached. UI rendering still uses WebPane until native mounting,
read-versus-command authority during quit/close dialogs, drag/drop and feature
overlays are migrated. A combined entry must wait for those and the native
security/extension/signing/runtime/visual/release gates.

## Verification

Use production application/window sessions and controlled physical pages for
identity, movement, stale tickets, private isolation, replacement and shutdown.
Check model-source integration on disposable macOS with actual BrowserStore and
real WebKit regression coverage. Compile the actual native provider/delegates and
all browser sources against the pinned engine. No engine executes on the host;
existing full regression jobs stay on their immutable source.
