# Alcove

A native, open-source browser for Mac, inspired by Arc’s sidebar, Spaces and focused browsing workflow. The public preview uses system WebKit; a separate Chromium app is being developed. Independent project; no Arc code, trademarks or assets are included.

**Status: experimental, unsigned preview.** Useful for testing, not yet recommended as your primary browser. No account or subscription is required. macOS 14 or newer; Apple Silicon and Intel.

## Download

Download **0.24.0 preview**: [DMG](https://github.com/SinfulSoul007/alcove/releases/download/v0.24.0-preview.1/Alcove-0.24.0-universal-unsigned-preview.dmg) · [ZIP](https://github.com/SinfulSoul007/alcove/releases/download/v0.24.0-preview.1/Alcove-0.24.0-universal-unsigned-preview.zip) · [Release notes and verification](docs/releases/0.24.0-preview-verification.md).

This preview adds a sidebar Mini Player for background audio and an Audio Tabs menu that excludes loaded pages which have never played. Pause/Play control the original page; Show Tab preserves its document and draft; Close stops audio while keeping the tab. The actual installed app passed **89 checks on each of hosted Apple Silicon macOS 15 and 26**, including default protected startup/restore, folders, ⌘W, normal/private live captures and audio. Full installed Intel and minimum-OS qualification remain open.

Open the DMG and drag **Alcove.app** to Applications, or unzip it and move the app there. Quit an existing Alcove before replacing it. Both downloads contain the same universal app. [GitHub Releases](https://github.com/SinfulSoul007/alcove/releases) retains earlier previews.

**The preview is ad hoc signed, not Developer ID signed or notarized by Apple.** Gatekeeper may warn or block it. Do not disable Gatekeeper or other system protections to run it. If macOS blocks this preview, build from source or wait for a notarized release. Publisher-signed update manifests authenticate the installer bytes; they are not an independent security certification.

The preview also includes Reader, bookmark HTML export, native Easels with drawings/live webpages, and noninteractive automatic Keychain startup. Both optimized architectures and the universal installers are verified. It uses system WebKit; full uBlock Origin remains unsupported and the separate experimental engine is not included. Metadata format remains **11**. Full Arc parity, broader extension/site compatibility, accessibility, visual polish and hardware performance remain ongoing work.

## Developing source

### Try the current branch

- **Browse with the sidebar hidden.** Press ⌘S to move navigation into the title bar. Click the site name or press ⌘L to edit the address. Move the pointer to the left edge to peek at your tabs, then choose **Pin Sidebar** to keep them open. The same button hides the docked sidebar.
- **Start in your Space.** Empty tabs use the Space theme and open the same command bar as ⌘L. In small split panes the search button takes priority over the decoration.
- **Keep your active Space in sight.** When the row of Space icons overflows, reopening a window or narrowing the sidebar scrolls just enough to show the active icon. You can still scroll along the row to look for another Space.
- **Preview a Space before switching.** Swipe sideways with two fingers over the tab list. The Space heading shows where you’re going. Release when the arrow fills, or slide back until it’s hollow to stay put. With Reduce Motion on, the heading changes while the shelves stay still.
- **Organize pinned pages.** Use the folder button beside Pinned, then drag a tab into the new folder. The dialog checks for a valid, unique name in the current Space as you type.
- **Bring your Spaces from Arc.** In a regular Alcove window choose **File → Import Spaces from Markdown…**, select [Arc’s Markdown export](https://resources.arc.net/hc/en-us/articles/25583851606039-How-Do-I-Export-My-Data-from-Arc), and review the destination profile, Space names and link counts before importing.
- **Follow a tab in a crowded sidebar.** Selecting a tab scrolls its section into view. If the tab is in a collapsed folder, the visible folder stays closed and shows the selection. Scroll away to browse other tabs, then choose the arrow to return. Unloaded sites use local initials. Turning off **Show website icons** skips Alcove’s WebKit icon requests.
- **Resize while a page is loading.** Drag the right edge of the pinned sidebar. If a loading WebKit page is busy, a thin guide tracks your pointer while the page stays at its last complete size. Release to save the width or press Escape during the drag to cancel. The guide clears when the loading panes respond or after two seconds.
- **Download a verified update** from Alcove Updates. When a newer release has an authenticated offer, choose **Download & Verify…** and pick a new filename after the checks finish. Alcove keeps existing files and leaves installation to you. Automatic checks only fetch release information.
- **Copy the focused page address** with ⇧⌘C, the link button in the sidebar or **Copy Current URL** in the command bar. In Chromium, a pending navigation keeps the previous committed page’s address available until the new page commits.
- **Customize a Space** from its ••• menu. Choose a preset or edit the colors, turn on a gradient and use the arrow picker to set its direction. The preview follows the selected direction. The sidebar adjusts hint and section text for contrast over the gradient and grain.
- **Reuse your colors** with **Customize → Save Theme…**. Choose a saved swatch in another Space or use its **••• → Theme** menu. Each Space keeps a copy, including the gradient direction, accent, intensity and grain. Rename or remove a saved theme from its **•••** menu without changing those copies. Up to 24 designs are shared across normal windows. **Save for Session…** in a private window keeps designs only in that window.
- **Check for updates privately.** Changing channels or checking for a release in a private window leaves regular downloads and their Save dialogs alone. Daily checks run only in regular windows.
- **Find extensions** in **Extensions → Discover** in a normal profile. Choose **Add to Alcove…** on a suggestion to download the package for review, or **View Listing** to read its store page. Check the profile and permissions before approving. For other extensions, choose **Search Store** or paste a listing link or 32-letter ID. **Manage** opens the installed copy in the current profile. You can also paste a URL or ID into **Installed**. Compatibility varies by extension.
- **After installation**, the extension manager opens the new entry in **Installed**. Choose **Show All** to see the full list. Alcove selects by ID so extensions with identical names stay separate.
- **Open a store listing in Chromium.** Choose **View in Alcove…** to review a new extension or open the installed copy in your current profile. After a toolbar install, Alcove checks the profile again before reporting whether the extension is enabled, turned off or blocked by policy.
- **Original uBlock Origin** has a separate installer in the Chromium development app. In **Discover**, select **Privacy** or search for `ublock`. Use **Download & Review…** for the pinned release from gorhill. If Chromium reports the matching installation directory in this profile, **Manage** opens that copy. Original uBlock updates are manual. Live filtering still needs verification in the compiled Alcove engine. **uBlock Origin Lite** is a separate Chrome Web Store extension.

These changes are under development. For the contents of the 0.24.0 download, see [Features](#features).

### Engine and distribution status

The Chromium target builds a separate **Alcove Chromium Preview.app** with Alcove’s native interface, separate metadata and engine directories, Chrome extension installation, native navigation/Find/zoom/Print/Save/PDF, tab audio, bookmarks, selected local files, Reader, Easel captures, inline extension side panels, Developer Tools, download controls, device selection, address/card-save prompts and casting controls. Available extensions offer native user-script controls and Options pages; existing file/private grants can be removed with registry confirmation. Settings and welcome offer default-browser setup. The original-uBlock installer reviews the official hash-pinned package; private windows have an explicit, separately scoped setup path, including before their first website. Actual normal/private filtering inside Alcove remains unqualified. Product-specific update feeds keep it separate from WebKit. The optimized source builds cleanly; native-engine startup, actual extension behavior, signing and installed distribution still need qualification. **The DMG above does not contain this development target.** See the [hosted engine build checkpoint](docs/research/2026-12-07-hosted-engine-build.md), the [engine identity, pane-focus and archive-preservation checkpoint](docs/research/2026-12-07-engine-identity-and-pane-focus.md), the [earlier native-controls and sidebar checkpoint](docs/research/2026-12-07-extension-access-and-sidebar-insets.md), [private-uBlock checkpoint](docs/research/2026-12-07-private-chromium-extensions.md) and [build instructions](docs/research/2026-12-05-chromium-delivery.md).

The development branch adds opt-in, on-device pinned-title cleanup with undo in tab and Favorite menus. It is off by default and requires an available Apple Intelligence model on macOS 26 or newer; the browser still targets macOS 14. This is **not included in the 0.24.0 download above**. Native control checks pass, while integration, supported-device model output and release checks remain open. See the [source checkpoint](docs/research/2026-12-05-local-title-ui-checkpoint.md).

## First launch

Alcove opens with its own skippable greeting, followed by theme and browsing preferences. Existing sessions and private windows skip setup. Reduce Motion and disabled interface animations bypass the opening animation; the welcome tour can be replayed.

![Theme selection in the actual installed Alcove 0.24 app](docs/media/0.24/theme.png)

This is an unedited capture of the final downloaded app on macOS 15. The [opening greeting](docs/media/0.24/welcome.png) and [capture provenance](docs/media/0.24/provenance.json) come from the same installed-app qualification.

## Features

These describe the downloadable WebKit preview. Chromium’s implemented source and remaining qualification are tracked in the development checkpoint above.

- Compact, resizable Arc-style sidebar with Favorites tiles, pinned tabs/folders, Today and named Spaces.
- Twelve per-Space themes, custom gradients and accent colors, color intensity, grain, Space icons, and a live appearance preview.
- Tab density, text size, corner rounding, responsive Favorite columns, icon/close-button visibility and reduced-motion support.
- A bottom Space dock and delayed collapsed-sidebar edge reveal. Alcove reuses tab and folder lists during a resize and saves sidebar width on release.
- Themed Spaces overview, rename/icons/reordering, and encrypted Recently Deleted/Undo recovery.
- Automatic startup avoids interactive Keychain authorization; explicit **Unlock Local Data** handles denied access while private browsing remains available.
- The first-launch welcome animation is skippable and respects Reduce Motion. Choose a theme, then name your Space and pick an icon. **Start browsing** saves the final form, including tab density and your update preference. Clearing the name keeps the existing one. **Skip setup** leaves the final form unsaved. Replay the tour from Appearance. Existing sessions and private windows skip setup.
- Experimental native extension manager for reviewed Chrome Web Store packages, CRX3, ZIPs and folders. Native APIs require macOS 15.4+; compatibility varies. Full uBlock Origin is unsupported.
- Native Easels with notes, images, drawings and PNG/standalone HTML export. Live capture cards explicitly Play a profile-owned webpage, then Stop to retain the offline preview; private captures remain in memory.
- GitHub update checks with stable and preview channels, optional daily checks, publisher-signed update offers and a local verifier for downloaded installers. Installation is manual.
- Local phishing-domain checks before navigation, with page-specific Go Back/Continue controls and visible catalog status in Settings. The bundled list updates with app releases; coverage is limited.
- Favorites, Pinned and Today scroll separately, keeping saved pages visible while you browse daily tabs. Bookmarking also pins the original page without reloading it.
- Create folders from the Pinned header, File menu or command bar. Create a subfolder from a folder’s menu or drag a folder into its new parent. Moving or removing a folder keeps its contents pinned.
- Use **Copy All Links** or **Copy All Links as Markdown** from a folder’s menu to include its saved links and subfolders.
- Click the Pinned heading or use **Collapse Pinned** and **Expand Pinned** in the command bar. Each Space remembers its setting and accepts tab drops on the collapsed heading.
- Use a pin or Favorite’s **Pinned URL** menu to change its saved address. Click the return arrow to go back, or Command-click to keep the current live page in Today.
- Double-click a Today or Pinned tab name to edit it. Press Return to save or Escape to cancel. Use **Rename Tab** from a tab or Favorite menu, and **Restore Tab Name** to clear the custom name.
- Use **Duplicate Tab** from the sidebar, File menu or command bar. A copy opens in Today with its own back and forward history when the original page is live. Tabs with only a saved address open a copy at that address.
- Swipe with two fingers across the sidebar’s tab list to switch to an adjacent Space. The Space icons remain available in the footer.
- Hold Control and press Tab to browse up to five recent tabs in the window. Press Shift-Tab to reverse, release Control to switch, or press Escape to cancel.
- Drag tabs between sections and into folders. Pinned tabs keep their title and saved home URL when closed. ⌘W closes the focused page (or Peek/panel first), then closes an empty window while leaving Alcove running.
- Multiple normal windows share tabs and profiles. Each window has its own selected Space, selected tab and sidebar layout. Opening a shared tab in another window moves its live page.
- Split View with up to four live pages, native dividers, and side-by-side or stacked layouts. Drag a tab to a sidebar row edge or the edge of a page in the same Space. Page commands follow the focused pane. Split groups and divider proportions restore with normal windows after quitting.
- Keyboard-driven command bar with tab switching, Pin/Favorite commands and no empty tab created on cancellation.
- Shift-click Peek previews in their originating main or compact window, with close and open-in-Space controls.
- Quick Browse compact external-link windows, exact-host profile memory, same-link resurfacing and live page handoff into a Space. Forms, scroll and navigation history survive a same-profile handoff.
- Named profiles with separate website logins/storage, Favorites, bookmarks, history, closed tabs and archives. Multiple Spaces can share a profile.
- Private windows with temporary WebKit storage and no saved session/history.
- Bookmarks, searchable history, closed-tab restore and an archive library. Import a browser’s bookmarks HTML from the File menu to bring its folders into a new Space in your chosen profile.
- Find in page, zoom, back/forward gestures, reload/stop.
- Native printing, PDF export and WebArchive saving, with Quit choices for unfinished output.
- Open Downloads from the sidebar or with Option-Command-L. See progress, cancel active transfers, open finished files or show them in Finder. The list is scoped to the window and profile.
- A compact sidebar Mini Player controls background audio in the owning window/profile. Pause or resume, Show Tab, or stop audio while retaining the tab and draft.
- Open **Audio Tabs** from the sidebar to pause or return to an audible page in this window and profile. Never-played loaded audio elements are excluded.
- File uploads and camera/microphone permission prompts.
- Encrypted local sessions, bookmarks, history and preferences using CryptoKit AES-GCM and a macOS Keychain key.
- App Sandbox and Hardened Runtime, with release Web Inspector access disabled.
- Clear Today, day-based archiving and tab suspension keep pages with active playback or capture open. Background tab suspension and day-based Space-tab archive are both off by default. Quick Browse defaults to six-hour inactivity archive, with Off/6/12/24-hour choices.

Spaces using the **same profile share website logins**; different profiles use separate WebKit data stores and library records. Existing Spaces stay on the default profile so their logins survive the upgrade. Private windows use their own in-memory website storage. Click a split pane to direct navigation, find and other page actions to it.

Use **Alcove → Manage Profiles…**, Settings, or the Space menu to create and assign profiles. Creating a profile opens a new Space. Changing a Space’s profile or moving a tab across profiles reloads its pages after confirmation; saved URLs are kept, but unsaved forms cannot be transferred. Cookies never move between profiles. Favorites belong to their profile: changing a Space shows its new profile’s collection and preserves the previous collection, even if it has no Spaces. Selecting a Favorite keeps the current Space. Delete a named profile only after moving its Spaces elsewhere. The default profile can be cleared but cannot be removed.

Interrupted deletion or website clearing stays marked for retry in profile management. A pending profile cannot open its persistent website store for browsing. Window closure does not let a stale callback overwrite a reopened window’s state. Retry completes the pending operation and preserves links queued after its initial tab reset.

## Quick Browse

Use **File → New Quick Browse** (Option-Command-N), or open a web link from another app after selecting Alcove as your default browser in macOS. Reopening the same external URL resurfaces its existing compact window within the chosen profile. Each explicit blank Quick Browse request opens a separate window. A private window can create private quick pages; incoming external links always use the normal owner.

The compact window has its own address/find fields, profile selector and **Open in Space** menu. A same-profile handoff keeps the actual live website, including forms, scroll and back/forward history. A different profile requires reload consent and never copies cookies. Profile choices can be remembered for an exact hostname; subdomains do not inherit them. A paused remembered profile blocks the link until recovery instead of using another account. Forget choices or opt out of compact external windows in Settings.

Quick pages stay independent when their intended Space changes or disappears. Command-N opens another normal window. Each normal window remembers its position, size, selected tabs and sidebar layout on Quit. Same-profile Peek and Quick Browse handoffs preserve the live document. Closing the last window leaves Alcove running, ready to reopen from the Dock or File menu.

Quick pages and their archive are encrypted with their owning profile’s metadata. The default inactivity archive is six hours. Focused/loading pages, active playback/capture and open native sheets are kept; unknown media state is retained for a later check. Archiving closes live state and can discard unsaved forms. Choose **Off** to keep pages open. Use **Library → Archive → Quick Browse** to reopen in a compact window or directly in a matching-profile Space. Private quick records and preferences remain in memory only.

## Page output

**0.6.2** adds **File → Print…** (Command-P), **Export as PDF…** and **Save Page As…** (Command-Shift-S, WebArchive). Command-S still toggles the sidebar. These commands follow the visible split pane, Peek or Quick Browse page and use native print/save dialogs. Accepted exports continue if their source window closes; Quit offers to wait for output, keep browsing or explicitly quit without finishing. A failed save cancels a waiting Quit. The public 0.6.2 preview includes these commands. Native dialog/printer testing remains in progress; see the [verification report](docs/releases/0.6.2-verification.md).

Exported PDF/WebArchive files, printer output and print-system artifacts are outside Alcove's metadata encryption. They can contain sensitive page content and metadata, including from private windows. Saved archives are not yet opened through Alcove's UI, and website print buttons using `window.print()` are not wired to native printing yet. Native dialog/printer testing remains pending.

## Site search

The 0.8 preview includes configured site shortcuts. Type `yt`, `wiki` or `gh` in the command bar or Quick Browse address field, press Tab, then type a query and press Return. Empty Backspace restores the shortcut; the pill's close button leaves site mode and keeps your query. Normal Return behavior stays unchanged until you select a site.

Use **Alcove → Site Search Settings…**, Settings, or the command list to add, edit, disable or remove shortcuts. If the current page advertises a search through OpenSearch, **Use This Site’s Search** reads its description and fills an editable draft. Save it to use its shortcut in the command bar. A search URL uses one `%s` for the query, with complete URL escapes for other literal percent signs. Path templates reject queries that would become dot-only path segments. Matching stays local and sends nothing before submission. Normal profiles share encrypted shortcut settings; searches use the current page's actual profile. Private windows start with presets and keep changes temporary. Editing or removing a selected provider requires selecting it again before submission.

## Link routing

The 0.8 preview includes **Alcove → Link Routing Settings…** (also Settings → Links, or “Link Preferences”/“Air Traffic Control” in the command list). Add ordered Contains/Equals URL conditions and choose Quick Browse, Most Recent Space or a named Space. The first enabled match wins. The default applies to links from other apps; routing and its test-URL preview stay local. Named Spaces select their own profile; Quick Browse/recent routes retain the source or remembered account. An unavailable matching destination blocks the opening until edited.

Archive restoration follows matching routes, otherwise its original same-profile Space. Opening a Peek within its profile keeps its live page state; changing profiles asks to reload with separate website logins. Cancellation, a changed route/document or a failed metadata write preserves the original preview. Private windows ignore normal link rules. See the [source verification record](docs/goal/link-routing-verification.md) for evidence and remaining native QA.

## Website Boosts

The 0.8 preview includes **Alcove → Website Boosts…**, Settings → Website Boosts, the command “Create Boost”, and **Boost This Site…** in the main and Quick Browse action menus. Each profile keeps its own saved looks for an exact hostname across HTTP, HTTPS and ports. Choose colors, fonts, relative text size, a preset or Shuffle. Appearance choices save immediately; name/site/CSS/JavaScript drafts use **Save Changes** or **Done**. Unsaved drafts survive switching panels, and a Quick Browse editor stays bound to its original profile.

Use **Hide an Element…** to choose page elements without deleting their DOM nodes or reloading a form. **Undo**, individual **Unhide**, and **Unhide All** restore them. **Done** or Escape leaves picker mode; text composition receives Escape first. Styles apply to the main document. Frame contents and shadow roots keep their own styling.

JavaScript requires local approval for its exact code and site. Approval applies to future loads; **Run on This Page** is explicit and runs the saved script once per document. Editing code requires fresh approval. Turning a Boost off stops future runs; reloading may be needed to undo earlier script effects. **Share Appearance → Copy/Paste** transfers local JSON containing styles and hidden-element rules. Imported looks start disabled and contain no JavaScript or approval. Review custom CSS before enabling it: styles can change page behavior and request resources. Private definitions and approvals stay temporary and separate.

Source fixtures cover storage, WebKit effects and owned native control logic. Live control colors, focus, accessibility, animations, Arc fidelity and broad website compatibility remain under verification; offscreen renders do not establish visual perfection.

## Manage Spaces

Choose **Spaces → Manage Spaces…**, use the sidebar’s Space menu, or type **Manage Spaces** in the command bar. The manager shows themed cards with saved tab previews beside the current page. It keeps the current website mounted; card previews do not open extra websites. Use a card’s menu or right-click its sidebar icon to rename, change its icon, move it or delete it. Drag a card’s move handle or a sidebar Space icon to reorder; move controls provide a keyboard alternative. Customize retains name/icon/theme controls, with explicit saving for names.

Deleting a Space moves its saved tabs, pins, folder state and theme to **Recently Deleted**. An Undo action is available immediately, and recovery remains available after relaunch. Profile logins and shared Favorites stay intact. Deletion closes Space-owned pages; unsaved forms and page state cannot be recovered. Restoring preserves the owning profile and repairs identity collisions without replacing existing Spaces. If recovery encounters conflicting Space identities, affected saved link routes stay unavailable until you choose the intended destination in Link Routing Settings. Permanent removal requires confirmation. Clearing a profile’s website data/history also removes its deleted Space recovery copies. Private Space recovery stays in memory and ends with that private session.

Space recovery introduced metadata format 4; the current release writes format **11** for live Easels. Supported older documents migrate forward using the existing Keychain key. Older readers refuse newer metadata rather than drop records; quit Alcove before replacing its app bundle, keep a backup, and keep using the newer version after migration.

Only one cooperating Alcove process owns a normal metadata directory at a time. A second copy offers **Try Again** and **Open Private Window** without requesting a key or writing the active copy’s session. Ownership releases on shutdown or process exit. Saves also stop if a held lock or data-folder identity changes; a loaded session cannot follow a retargeted folder alias. This coordinates Alcove instances, without claiming protection against unrelated programs continuously rewriting files with your account’s access.

## Privacy and security

Alcove has no analytics, sync server or account service. Sites you visit receive their normal web requests; ordinary web searches go to DuckDuckGo; configured site searches go to the selected site. No remote search suggestions are sent while you type.

Profiles separate website storage and organization within one Mac account; they are not separate user accounts or protection against someone using the unlocked app.

Alcove metadata is encrypted on disk. WebKit manages cookies, caches, website storage and rendering processes separately; they are **not** covered by Alcove’s metadata encryption. Keep macOS current for WebKit security updates. Encryption does not protect against malicious software already running as you or an unlocked, compromised Mac. It is not a substitute for FileVault and OS account security.

Normal metadata is saved to the app’s sandbox Application Support directory, under `OpenBrowser/session-v2.sealed`. On a standard macOS install this is `~/Library/Containers/dev.openbrowser.mac/Data/Library/Application Support/OpenBrowser/session-v2.sealed`. The key stays in Keychain and is not included in downloads, source, or metadata files. Copying this encrypted file to another Mac alone is insufficient to restore it. If the key cannot be read or the file is corrupt, Alcove disables saving rather than overwrite existing data. Automatic startup performs a noninteractive Keychain lookup in the background. If macOS denies changed unsigned code access, Alcove preserves the existing key and data and offers **Unlock Local Data** to request authorization explicitly. Private browsing stays available. Local saving remains visibly paused until recovery succeeds. Stable access across unsigned app updates and successful changed-app explicit authorization remain qualification gaps.

Private windows do not read/save normal sessions or history. Private windows inherit cosmetic appearance only, and changes inside them are temporary. Per-Space colors and appearance preferences are encrypted with normal metadata. Sidebar width and the last automatic update attempt are ordinary local UI defaults, outside metadata encryption. Downloads you explicitly save remain on disk. Private browsing does not make you anonymous to websites, your network or your provider. OS-level artifacts and website fingerprinting are outside this feature’s guarantees.

Automatic update checks are off until you enable them. Manual checks and opted-in automatic checks request public release metadata from GitHub; GitHub receives the normal connection information, including your IP address. No account token, browsing history, cookies or website credentials are included. Starting with 0.20, Alcove authenticates update offers using its pinned publisher key. **Verify Download** checks a selected installer's length and SHA-256 against the signed manifest. There is no automatic replacement or execution of downloaded apps. Use **Alcove → Check for Updates…** to see release notes and the installer link. Publisher authentication is separate from Apple signing and notarization.

Website protection compares navigation hostnames with a bundled PhishDestroy Primary catalog on your Mac. It does not send browsing addresses to a lookup service. A match holds the request until you choose Go Back or Continue. Settings shows the provider, catalog date and loading/unavailable/stale status. The list is an additional layer with limited coverage: it does not inspect page contents, downloaded files or arbitrary subresource requests. An address absent from the list is not a safety guarantee.

Settings includes profile-specific history deletion and website-data clearing. Clearing website data signs you out and closes that profile’s tabs, pins, Favorites and Quick Browse pages across its windows; other profiles, bookmarks and downloaded files remain. Deleted data may still exist in backups or filesystem snapshots; Alcove does not promise secure erasure.

Camera/microphone requests ask for permission for the focused HTTPS origin. macOS permission controls also apply. Location, web notifications and full site-permission management are not supported in this preview. WebKit’s normal TLS validation is retained; there is no certificate-error bypass.

See [SECURITY.md](SECURITY.md) for the threat model and reporting. This release has received source review and limited automated/manual verification, not an independent security audit.

Site icons are requested only from the already visited website’s origin, rasterized within WebKit, and kept in this window’s memory. No external favicon lookup service is used.

## First-prototype migration

The first `Browser.app` prototype used unsandboxed, plaintext `session.json`. Its data is not silently read from outside the sandbox. To bring those tabs into Alcove, choose **File → Import Preview Session…**, then select `~/Library/Application Support/OpenBrowser/session.json`. Spaces are added without replacing current tabs. The original JSON is kept and contains readable URLs; manage that original file yourself.

The first profile-enabled launch migrates encrypted `session.sealed` into `session-v2.sealed` using the existing Keychain key. The old file is retained, encrypted and untouched, as a migration/recovery copy. Older previews continue using that copy and cannot overwrite the new profile registry. Changes made in an older preview after migration are not automatically merged. Quick Browse advances the document to format 3 in the same `session-v2.sealed` file; 0.5 readers refuse that newer format without rewriting it. Unknown future metadata versions stay locked and are never rewritten. The retained copy may contain older URLs and history; deleting current history does not erase this copy or system backups.

If a legacy `session.json` already exists inside Alcove’s own storage directory, startup migrates it to encrypted metadata before removing that in-container legacy file. Existing unrelated browser profiles are never imported automatically.

The earlier sidebar checkpoint has [historical verification notes](docs/releases/0.9.0-sidebar-preview-verification.md). The combined 0.9 source has [verification notes](docs/releases/0.9.0-preview-verification.md).

Use **File → Export Bookmarks HTML…** for the selected normal profile. It includes Favorites, pinned Space folders and remaining bookmarks, using saved pin addresses. Today and history are excluded. Choose the destination in the save dialog; the resulting HTML is readable outside Alcove's metadata encryption. This feature is included in the public 0.21 preview. See its [verification and remaining checks](docs/bookmark-export-verification.md).

### Import Spaces from Markdown (development branch)

Alcove treats each `#` heading as a new Space and deeper headings as folders. Existing Spaces keep their names and tabs. Imports with matching names get a numbered suffix. The new Spaces open on blank tabs, with the imported links pinned and added to bookmarks. Your active Space stays selected.

Use one HTTP or HTTPS address per line, optionally with a bullet, or a Markdown link like `[Reading](https://example.org/)`. You can also save the output of **Copy All Links as Markdown** to a file. Without headings, the links go into a new **Imported Links** Space. The importer reads UTF-8 files up to 8 MiB with up to 10,000 links. It skips links with embedded credentials and does not render Markdown or visit the sites.

A Favorites section can also contain ordinary links. Alcove keeps the section as a folder in each Space by default. If every Space starts with the same bare addresses under **Favorites**, you can move those matching links into the profile’s shared Favorites row once. Existing Favorites and bookmark titles are preserved. The file contains links, so browsing state, sign-ins and extensions stay behind.

## Build from source

The 0.9 preview upgrades metadata to format 5 for extension identities and permissions. Public 0.8 downloads use format 4 and cannot read format 5. Keep a backup and quit Alcove before replacing its bundle. This source also adds a skippable opening greeting before setup; turning interface animations off or using Reduce Motion bypasses it.

Alcove 0.10 introduced encrypted metadata format 6 to save window layouts and selections. Alcove 0.11 advances to format 7 to preserve nested folders, and 0.12 uses format 8 for saved split groups. Existing tabs, folders and window layouts carry forward. Quit Alcove and keep a backup before installing the new preview. Earlier versions refuse newer metadata and preserve the saved file.

Open **Alcove → Extensions…** from a normal window. Settings, the command bar, the sidebar and Quick Browse also open the manager. In the WebKit development app, select a profile and choose a section.

- **Discover** filters local suggestions as you type. Press Return or choose **Search Store** to send a search to the Chrome Web Store. Choose **Browse Store** with an empty field to open its homepage. **Add to Alcove…** starts a permission review directly from a suggestion or a pasted listing. Cancelling preserves your search and category.
- **Installed** lets you search this profile, enable or disable an extension, edit permissions, open options, check for updates or remove it. **Manage** on a suggestion takes you to its installed copy.
- **Add Manually** accepts a store link or ID, extension folder, ZIP or CRX3. The review shows the version, source, supported permissions and unavailable capabilities.

Private windows cannot edit installations or permissions. Reload controls can attach an already-open approved profile or detach its extensions after consent. Private access is off by default and only spanning extensions can be approved for it. Permission and installation changes stay bound to their initiating browser window and reviewed profile.

Use **Update → Check for Store Update** to check a Chrome Web Store installation in the selected profile. A newer signed version opens a permission review. Approving a replacement keeps the existing enable state and carries forward saved exclusions.

Chrome extension compatibility varies with WebKit and macOS. Full **uBlock Origin is unsupported**; the separate **uBlock Origin Lite** package has passed a real request-blocking check on macOS 26, and its manager installation, popup, dashboard, permission editing, relaunch and removal have been exercised in the development VM. Its declared `offscreen` and `userScripts` APIs are unavailable in this engine; this is not complete vendor compatibility certification. Native extension APIs require macOS 15.4+. On older engines, normal profiles reuse their own registered content controller to apply blocking rules. Request-blocking extensions cannot be approved or attached privately below system WebKit 624.1.16; the manager explains that macOS needs updating and keeps existing private pages intact. Basic private browsing and private access for other supported spanning extensions remain available. This compatibility boundary addresses a confirmed upstream WebKit bug; it is not a claim that every Chrome API works. If an enabled extension cannot start, visible recovery controls keep the existing page mounted. Retry preserves safe navigation requests; forms, frames and downloads must be submitted again from their page. On macOS 14, expected extensions cannot be silently bypassed: Continue Without is an explicit session-only choice.

See the [native extension development checkpoint](docs/releases/0.9.0-extension-development.md) for tested private-window, permission, action and command/menu boundaries and the remaining integration work.

Install Apple Command Line Tools or Xcode with a modern macOS SDK that includes WebExtension APIs (macOS 15.4 or newer), then:

```sh
./scripts/build.sh test
./scripts/build.sh
open build/Alcove.app
```

No package downloads required. `Package.swift` also supports `swift build` on a healthy SwiftPM installation, but that executable is not the sandboxed app bundle: use the build script for app testing. The direct compiler scripts work around the original development machine’s inconsistent SwiftPM installation. `BROWSER_SDK` overrides SDK selection; `BROWSER_ARCH` and `BROWSER_OUTPUT` override architecture and app output. When installed, MacOSX26.5.sdk is preferred on that machine. Minimum target stays macOS 14.

Create verified universal release archives with:

```sh
./scripts/package.sh
```

This runs core/store/profile/window-lifecycle/real-website/appearance/update checks, compiles both architectures, combines the executable, signs it ad hoc with sandbox/hardened-runtime entitlements, verifies signatures/architectures, generates an icon, and produces a ZIP and SHA256SUMS.txt, plus a DMG when disk-image services are available under `dist/`. It does not publish anything or use paid signing credentials. CI requires the live-capture runtime and native UI groups before its complete source checks and universal package job. Matching preview tags publish verified ZIP and DMG downloads. See [RELEASE.md](RELEASE.md).

## Shortcuts

| Shortcut | Action |
| --- | --- |
| Command-L / Command-T | Address bar / new tab (new quick page in a compact window) |
| Command-W / Command-Shift-T | Close / reopen tab |
| Command-Shift-N | New private window |
| Command-N | Open main window |
| Command-Option-N | New Quick Browse |
| Command-Control-N | New Space |
| Command-F | Find in page |
| Command-D | Bookmark page |
| Command-Shift-B | Library |
| Command-comma | Settings |
| Command-Shift-comma | Customize appearance |
| Command-R | Reload |
| Command-S | Toggle sidebar |
| Command-Shift-P | Pin/unpin |
| Command-Shift-D | Split view |
| Control-Tab / Control-Shift-Tab | Next / previous tab |
| Command-Option-Right / Left | Next / previous Space |
| Shift-click a link | Peek preview |
| Command-plus / Command-minus / Command-0 | Zoom in / out / reset |
| Command-[ / Command-] | Back / forward |

## Still needed before a stable release

Broader website/login/media/download compatibility testing, accessibility and keyboard polish, full site-permission management, password-manager integration, independent security review, performance and energy benchmarks, expanded phishing/malware coverage, bookmark portability, Reader compatibility and broader Chrome extension and profile lifecycle testing remain. The public 0.23 preview includes Reader and bookmark export, with combined native/build/package and signed-update verification complete; their broader compatibility and desktop visual/accessibility QA remain open. Publisher-signed updates, bookmark HTML import, Downloads and Playing Tabs are implemented; their broader compatibility and native QA remain part of the release work.

Arc-inspired next steps include more gesture/animation fidelity, automatic site-search discovery, broader Boosts/Easels compatibility and sharing, and media/Mini Player/PiP behavior. Quick Browse supplies the Little Arc-style external-link workflow. Favorites, drag organization and Shift-click Peek are implemented; full Arc parity is not claimed. Encrypted sync and the remaining assisted workflows are still part of the broader browser goal; the developing pinned-title component above is one source increment. No Safari-equivalent speed or complete-security claim is made.

Optional tab suspension unloads idle background pages when a window has more than six live pages. It keeps their tabs and last addresses. Unsaved form entries and other in-memory state can be lost when an idle page unloads. The window can keep more than six live pages when playback, capture, or other activity prevents suspension. Optional archive preserves pinned tabs and each Space’s selected tab, and offers restore from the Library. Quick Browse has its own default six-hour policy and can be turned Off.

## Reader mode

Use **View → Show Reader**, the page's Reader button, or “Toggle Reader Mode” in the command list to read an article without site chrome. Reader works on the focused split pane, Peek and Quick Browse. Its appearance control offers light, sepia and dark paper, serif or sans serif, text size and content width. **Back to Page** or Escape returns to the original live document with its forms and scroll intact. Links return through the original page and its website protection; Shift-click opens Peek. Text processing stays on your Mac and uses the bundled [Mozilla Readability](https://github.com/mozilla/readability), Apache-2.0. Images, media, cross-origin frames, very short pages and oversized documents are outside this first Reader increment; unavailable pages explain why. The original page remains running underneath Reader. Reader closes on navigation, window closure, transfer or profile clearing.

## License

MIT for this repository’s code. Apple frameworks retain their own terms.
