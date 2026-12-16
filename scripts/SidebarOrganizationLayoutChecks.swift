import AppKit
import SwiftUI
import WebKit
import BrowserCore

@MainActor private final class SidebarGestureFixtureWindow: NSWindow {
    var claimsKeyForGestures = false
    override var isKeyWindow: Bool { claimsKeyForGestures || super.isKeyWindow }
}

@main struct SidebarOrganizationLayoutChecks {
    @MainActor private static func checkBadges(_ check: (Bool, String) -> Void) throws {
        let mark = SiteMonogram(URL(string: "https://www.Example.org/news"))
        check(mark?.letter == "E" && mark == SiteMonogram(URL(string: "http://example.org/elsewhere")),
              "Site initials and colors stay consistent across paths, schemes and a www prefix")
        check(SiteMonogram(URL(string: "file:///example")) == nil && SiteMonogram(URL(string: "about:blank")) == nil,
              "Local files and blank tabs use system symbols")
        check(SiteMonogram.colors.allSatisfy { ThemeColor.white.contrast(with: $0) >= 4.5 },
              "Every site initial has at least 4.5 to 1 contrast")
        let sites = ["https://example.org", "https://swift.org", "https://developer.apple.com", "https://github.com",
                     "https://wikipedia.org", "https://news.ycombinator.com", "file:///example", "about:blank"]
        for large in [false, true] {
            let side = large ? 25 : 18
            check(sites.allSatisfy {
                let badge = ImageRenderer(content: SiteBadge(url: $0, large: large, image: nil)).cgImage
                return badge?.width == side && badge?.height == side
            }, "Badges reserve the same \(side)-point square with a letter or a symbol")
        }
        guard let output = ProcessInfo.processInfo.environment["ALCOVE_SIDEBAR_SCREENSHOT_DIR"] else { return }
        let preview = VStack(spacing: 0) {
            ForEach([SidebarTheme.sage, .midnight]) { theme in
                VStack(spacing: 14) {
                    ForEach([true, false], id: \.self) { large in
                        HStack(spacing: 12) {
                            ForEach(sites, id: \.self) { url in
                                SiteBadge(url: url, large: large, image: nil).frame(width: 32)
                            }
                        }
                    }
                }.padding().foregroundStyle(theme.ink).background(AppearanceTheme(palette: theme.palette).surface)
            }
        }
        let renderer = ImageRenderer(content: preview)
        renderer.scale = 2
        if let image = renderer.cgImage {
            let directory = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                .write(to: directory.appendingPathComponent("site-badges.png"))
        }
    }

    @MainActor private static func checkIconLoading(_ store: BrowserStore, id: UUID, web: WKWebView,
                                                   check: (Bool, String) -> Void) async throws {
        // Instrument only the fixture page's isolated world. A generated PNG exercises
        // the real WebKit conversion and the async native callback without a remote site.
        guard web.url?.host == "127.0.0.1" else {
            check(false, "The icon fixture uses the local server")
            return
        }
        _ = try await web.evaluateJavaScript("""
            globalThis.requests = 0;
            globalThis.fetch = async () => {
                requests++;
                const canvas = document.createElement('canvas');
                canvas.width = canvas.height = 16;
                const blob = await new Promise(resolve => canvas.toBlob(resolve, 'image/png'));
                return new Response(blob);
            };
            true
            """, contentWorld: .defaultClient)
        let original = store.appearance
        defer { store.appearance = original }
        store.siteIcons.removeValue(forKey: id)
        store.appearance.showFavicons = false
        // Give SwiftUI a separate render pass before flipping the setting back.
        try await Task.sleep(for: .milliseconds(120))
        store.loadSiteIcon(web)
        let requests = try await web.evaluateJavaScript("requests", contentWorld: .defaultClient) as? Int
        check(requests == 0, "Turning off website icons skips Alcove's icon fetch")
        store.appearance.showFavicons = true
        for _ in 0..<200 {
            if store.siteIcons[id] != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        check(store.siteIcons[id] != nil, "Turning icons back on refreshes the visible tab without reloading it")
        let previous = store.siteIcons[id]
        store.webView(web, didStartProvisionalNavigation: nil)
        check(previous != nil && store.siteIcons[id] === previous, "Provisional navigation preserves the displayed site's icon")
        store.webView(web, didCommit: nil)
        check(store.siteIcons[id] == nil, "A committed document never inherits the previous site's icon")
        store.loadSiteIcon(web)
        store.invalidateDocumentIdentity(for: web)
        let started = try await web.evaluateJavaScript("requests", contentWorld: .defaultClient) as? Int
        try await Task.sleep(for: .milliseconds(200))
        check((started ?? 0) >= 2 && store.siteIcons[id] == nil, "A late icon from an earlier document at the same URL is ignored")
    }

    @MainActor private static func checkEdgeVisibility(_ check: (Bool, String) -> Void) {
        let viewport = CGRect(x: 0, y: 0, width: 220, height: 56)
        let row = CGRect(x: 8, y: 0, width: 204, height: 34)
        let opacity = (-34...0).map { SidebarRowVisibility.opacity(row.offsetBy(dx: 0, dy: Double($0)), in: viewport) }
        check(opacity == opacity.sorted() && opacity.first! < 0.2 && opacity.last == 1 &&
              SidebarRowVisibility.opacity(row.offsetBy(dx: 0, dy: 22), in: viewport) == 1,
              "Clipped labels fade continuously and complete rows stay opaque at either edge")
        check(SidebarRowVisibility.opacity(row, in: CGRect(x: 0, y: 0, width: 220, height: 22)) == 1 &&
              SidebarRowVisibility.opacity(row.offsetBy(dx: 0, dy: 48), in: viewport) == opacity[8],
              "The edge treatment is symmetric and keeps a row readable in a short viewport")
    }

    @MainActor private static func checkResizeReadiness(_ first: WKWebView, _ second: WKWebView,
                                                        _ check: (Bool, String) -> Void) async throws {
        let readiness = SidebarResizeReadiness()
        var replies: [@MainActor () -> Void] = []
        readiness.wait(at: 240, for: []) { _, reply in replies.append(reply) }
        check(readiness.heldWidth == nil && replies.isEmpty, "Ready pages resize without waiting")
        readiness.wait(at: 316, for: [first, second]) { _, reply in replies.append(reply) }
        replies[1]()
        replies[1]()
        check(readiness.heldWidth == 316, "A split keeps its current size until both loading panes respond")
        readiness.arm()
        replies[0]()
        check(readiness.heldWidth == nil && readiness.awaitingMovement,
              "The last split pane releases its width without disarming the next gesture")
        readiness.wait(at: 316, for: [first]) { _, reply in replies.append(reply) }
        readiness.wait(at: 212, for: [first]) { _, reply in replies.append(reply) }
        replies[2]()
        check(readiness.heldWidth == 212, "A previous drag cannot release a new drag on the same tab")
        readiness.cancel()
        replies[3]()
        check(readiness.heldWidth == nil, "Cancelling the drag discards a late page response")
        var hides = 0
        readiness.wait(at: 268, for: [first], completion: { hides += 1 }) { _, reply in replies.append(reply) }
        readiness.cancel()
        replies[4]()
        check(hides == 0, "Repinning prevents an old loading pane from hiding the sidebar")
        readiness.wait(at: 268, for: [first], completion: { hides += 1 }) { _, reply in replies.append(reply) }
        readiness.finish()
        replies[5]()
        check(hides == 1, "A pane change releases a pending hide exactly once")
        readiness.wait(at: 268, for: [second], limit: .milliseconds(15), completion: { hides += 1 }) { _, _ in }
        for _ in 0..<50 where readiness.heldWidth != nil { try await Task.sleep(for: .milliseconds(10)) }
        check(readiness.heldWidth == nil && hides == 2, "An unresponsive tab cannot hold the divider indefinitely")
    }

    @MainActor static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited);setbuf(stdout,nil)
        var failures = 0
        func check(_ value:Bool,_ name:String) {print("\(value ? "PASS" : "FAIL"): \(name)");if !value {failures += 1}}
        func descendants<T:NSView>(_ root:NSView,_ type:T.Type) -> [T] {(root as? T).map{[$0]} ?? root.subviews.flatMap{descendants($0,type)}}
        func settle() async {for _ in 0..<15 {try? await Task.sleep(for:.milliseconds(10))}}
        try checkBadges(check)
        checkEdgeVisibility(check)
        let attachment = EdgeToEdgeWebHost(frame:NSRect(x:0,y:0,width:600,height:400))
        let configuration = WKWebViewConfiguration();configuration.websiteDataStore = .nonPersistent()
        let attached = WKWebView(frame:.zero,configuration:configuration)
        attachment.setContent(attached)
        check(attached.frame == attachment.bounds,"A newly attached website immediately fills its existing native host")
        attachment.setFrameSize(NSSize(width:800,height:500))
        check(attached.frame == attachment.bounds,"Native host resizing immediately sizes its website without a deferred layout pass")
        let replacement = WKWebView(frame:.zero,configuration:configuration);attachment.setContent(replacement)
        check(replacement.frame == attachment.bounds && attached.superview == nil,"Replacing an attached document immediately fills the same viewport and detaches only the old view")
        try await checkResizeReadiness(attached, replacement, check)
        // At minimum width the address shares its row with Reader and Extensions.
        // Measure the native control with both website actions, without loading a page.
        do {
            let sample = BrowserStore(isPrivate: true)
            defer { sample.shutdown() }
            sample.update(sample.selectedID!) { $0.url = "https://example.org/" }
            let address = NSHostingView(rootView: BrowserAddressControl(store: sample, inTitlebar: false, compactInsets: true)
                .fixedSize(horizontal: true, vertical: true))
            // The other 70 points are the row margins (16), buttons (24 + 22) and gaps (8).
            let available: CGFloat = 126
            let required = address.fittingSize.width
            check(sample.sidebarAddressURL?.host == "example.org" && required > 60 && required <= available,
                  "A short host fits beside the connection, copy, reader and extension controls at 196 points")
            if required > available { print("Address needs \(required) points with \(available) available") }
            var pin = sample.tab(sample.selectedID!)!
            pin.title = "Example Domain"
            pin.pinned = true
            pin.homeURL = pin.url
            pin.folder = "Reading"
            var settings = sample.appearance
            settings.alwaysShowCloseButtons = true
            let row = NSHostingView(rootView: SidebarTabRow(tab: pin, spaceID: sample.space.id, store: sample,
                theme: sample.activeTheme, appearance: settings, motion: nil)
                .fixedSize(horizontal: true, vertical: true))
            // The pinned list has 8-point margins and indents its first folder by 11.
            let rowSpace: CGFloat = 169
            let rowWidth = row.fittingSize.width
            check(rowWidth > 110 && rowWidth <= rowSpace,
                  "A short selected tab title fits a first-level folder with the close button visible")
            if rowWidth > rowSpace { print("Folder row needs \(rowWidth) points with \(rowSpace) available") }
            for axis in [BrowserSplitAxis.columns, .rows] {
                let other = UUID()
                let group = BrowserSplitLayout(spaceID: sample.space.id, axis: axis, tabIDs: [pin.id, other])
                sample.splitGroups = [group]
                for alwaysClose in [true, false] {
                    settings.alwaysShowCloseButtons = alwaysClose
                    let split = NSHostingView(rootView: SidebarTabRow(tab: pin, spaceID: sample.space.id, store: sample,
                        theme: sample.activeTheme, appearance: settings, motion: nil).fixedSize())
                    let required = split.fittingSize.width
                    print("Split folder row", axis, "always close", alwaysClose, "needs", required, "of", rowSpace)
                    check(sample.splitGroup(containing: pin.id)?.axis == axis && required > 110 && required <= rowSpace,
                          "A short \(axis) split title fits the minimum folder width with always-visible close set to \(alwaysClose)")
                }
            }
        }
        for width in [196.0, 223.0, 236.0] {
            let chromeStore = BrowserStore(isPrivate: true)
            let domain = "Alcove.SidebarChrome.\(UUID())"
            let chromeDefaults = UserDefaults(suiteName: domain)!
            chromeDefaults.set(width, forKey: "sidebarWidth")
            chromeStore.onboardingVisible = false
            let chromeHost = NSHostingView(rootView: BrowserUI(store: chromeStore, sidebarDefaults: chromeDefaults)
                .environmentObject(UpdateController(installedTag: "test")))
            chromeHost.safeAreaRegions = []
            chromeHost.sizingOptions = []
            let chromeWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                                        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                        backing: .buffered, defer: false)
            chromeWindow.isReleasedWhenClosed = false
            chromeWindow.contentView = chromeHost
            defer {
                chromeWindow.contentView = nil
                chromeWindow.close()
                chromeStore.shutdown()
                chromeDefaults.removePersistentDomain(forName: domain)
            }
            await settle()
            chromeHost.layoutSubtreeIfNeeded()
            let extensions = descendants(chromeHost, NSButton.self).filter { $0.toolTip == "Extensions" }
            let frame = extensions.first.map { $0.convert($0.bounds, to: nil) } ?? .zero
            let zoom = chromeWindow.standardWindowButton(.zoomButton)
            let lights = zoom.map { $0.convert($0.bounds, to: nil) } ?? .zero
            let expectedRow = width == 196 ? lights.midY - frame.midY >= 24 : abs(lights.midY - frame.midY) < 3
            check(extensions.count == 1 && frame.minX >= 8 && frame.maxX <= width - 6 && expectedRow,
                  "Extensions stay inside the sidebar at \(Int(width)) points")
            if !(extensions.count == 1 && frame.maxX <= width - 6 && expectedRow) {
                print("Extension button frame \(frame), traffic lights \(lights)")
            }
        }
        let store = BrowserStore(isPrivate:true),suite = "Alcove.SavedSidebar.\(UUID())",defaults = UserDefaults(suiteName:suite)!
        defer {defaults.removePersistentDomain(forName:suite);store.shutdown()}
        store.onboardingVisible = false
        var settings = store.appearance;settings.animationsEnabled = false;store.appearance = settings
        settings.favoriteColumns = 3
        let pageID = store.selectedID!;store.update(pageID){$0.url = "about:blank"}
        let web = store.view(for:pageID)
        var library = store.library;library.favoriteTabs = (0..<24).map {i in
            var tab = BrowserCore.Tab(title:"Favorite \(i)",url:"about:blank",pinned:true);tab.favorite = true;return tab
        };store.library = library
        for i in 0..<90 {
            var tab = BrowserCore.Tab(title:"Page \(i)",url:"about:blank",pinned:i < 45)
            if i < 20 {tab.folder = "Projects"};store.session.spaces[store.spaceIndex].tabs.append(tab)
        }
        let emptyFolder = try store.createTabFolder(name:"Empty folder",in:store.space.id)
        let nestedFolder = try store.createTabFolder(name: "Current projects", in: store.space.id, parent: "Projects")
        let row = SidebarSavedLayout(space: store.space).folders.first { $0.name == nestedFolder }
        check(row?.depth == 1, "The mounted sidebar receives the child folder with one level of indentation")
        let expandedHeight = SidebarSavedLayout(space: store.space).height(rowHeight: store.appearance.rowHeight)
        try store.setTabFolderExpanded("Projects", expanded: false, in: store.space.id)
        let collapsed = SidebarSavedLayout(space: store.space)
        check(!collapsed.folders.contains { $0.name == nestedFolder } &&
              collapsed.height(rowHeight: store.appearance.rowHeight) < expandedHeight,
              "Collapsed descendants no longer reserve pinned-sidebar space")
        try store.setTabFolderExpanded("Projects", expanded: true, in: store.space.id)
        let descendant = store.sidebarLists.saved.tabsByFolder["Projects"]!.first!
        try store.moveTabToFolder(descendant.id, folder: nestedFolder, in: store.space.id)
        func collapsedSelection() -> SidebarSavedSelection? {
            store.sidebarLists.saved.collapsedSelection(for: store.selectedTab, shelfCollapsed: store.space.pinnedShelfCollapsed == true)
        }
        store.selectAny(descendant.id)
        try store.setTabFolderExpanded(nestedFolder, expanded: false, in: store.space.id)
        check(collapsedSelection() == .folder(nestedFolder), "A collapsed child folder represents its active tab")
        try store.setTabFolderExpanded("Projects", expanded: false, in: store.space.id)
        check(collapsedSelection() == .folder("Projects"), "The visible ancestor represents an active tab in an already-collapsed child")
        try store.setPinnedShelfCollapsed(true, in: store.space.id)
        check(collapsedSelection() == .shelf, "The closed Pinned shelf represents its active tab even inside nested folders")
        if let favorite = store.favorites.first {
            store.selectAny(favorite.id)
            check(collapsedSelection() == nil, "A Favorite never marks a closed Pinned shelf")
        }
        store.selectAny(pageID)
        check(collapsedSelection() == nil, "A Today tab never marks a closed Pinned shelf")
        try store.setPinnedShelfCollapsed(false, in: store.space.id)
        try store.setTabFolderExpanded("Projects", expanded: true, in: store.space.id)
        try store.setTabFolderExpanded(nestedFolder, expanded: true, in: store.space.id)
        store.selectAny(descendant.id)
        check(collapsedSelection() == nil, "An expanded path needs only the active tab's own selection")
        store.selectAny(pageID)
        try store.setTabFolderExpanded(nestedFolder, expanded: false, in: store.space.id)
        let enteredSplit = store.openInSplit(descendant.id)
        check(enteredSplit && store.selectedID == pageID && collapsedSelection() == .folder(nestedFolder),
              "The collapsed-folder marker follows the focused Split View pane")
        store.focusPane(pageID)
        check(collapsedSelection() == nil, "Focusing another Split View pane clears the marker")
        store.clearSplit()
        try store.setTabFolderExpanded(nestedFolder, expanded: true, in: store.space.id)
        let hosting = NSHostingView(rootView:BrowserUI(store:store,sidebarDefaults:defaults).environmentObject(UpdateController(installedTag:"test")))
        hosting.safeAreaRegions = [];hosting.sizingOptions = []
        let window = SidebarGestureFixtureWindow(contentRect:NSRect(x:0,y:0,width:1260,height:820),styleMask:[.titled,.closable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false;window.titlebarAppearsTransparent = true;window.titleVisibility = .hidden;window.contentView = hosting
        defer {window.contentView = nil;window.close()}
        for scale in [1.0,1.35] {
            settings.textScale = scale;store.appearance = settings
            for (width,height) in [(1260.0,820.0),(960,494),(760,400)] {
                window.setContentSize(NSSize(width:width,height:height));await settle();hosting.layoutSubtreeIfNeeded()
                let bounds = hosting.convert(hosting.bounds,to:nil),name = "\(Int(width))×\(Int(height)), text\(scale)"
                let scrolls = descendants(hosting,NSScrollView.self).filter {
                    let frame = $0.convert($0.bounds,to:nil)
                    return frame.width > 100 && frame.height > 30 && frame.maxX < 245
                }.sorted {$0.convert($0.bounds,to:nil).minY < $1.convert($1.bounds,to:nil).minY}
                check(scrolls.count == 3,"Favorites, Pinned and Today have independent native scroll regions at \(name)")
                check(scrolls.allSatisfy {let r = $0.convert($0.bounds,to:nil);return r.minY >= bounds.minY && r.maxY <= bounds.maxY && r.height >= 31},"All saved and daily scroll regions fit the viewport at \(name)")
                let menus = descendants(hosting,NSPopUpButton.self)
                check(menus.count >= 2 && menus.allSatisfy {let r = $0.convert($0.bounds,to:nil);return r.minY >= bounds.minY && r.maxY <= bounds.maxY},"Space and footer controls remain reachable at \(name)")
                if scrolls.count == 3 {
                    let today = scrolls[0],pins = scrolls[1],favorites = scrolls[2]
                    // Measure the mounted grid independently of the height calculation.
                    // All three widths fit three columns, even at the larger text scale.
                    let rows = CGFloat(store.favorites.count / settings.favoriteColumns)
                    let stride = ((favorites.documentView?.bounds.height ?? 0) + 7) / rows
                    let extent = favorites.contentView.bounds.height + 7
                    let visibleRows = (extent / stride).rounded()
                    let expectedRows: CGFloat = height == 820 ? 4 : (height == 494 ? 2 : 1)
                    check(visibleRows == expectedRows && (32.5...48.5).contains(stride - 7) &&
                          abs(extent - stride * visibleRows) <= 1,
                          "Favorites shows whole rows at \(name) (height \(extent - 7), row pitch \(stride))")
                    let pinnedFrame = pins.convert(pins.bounds,to:nil),pinOffset = pins.contentView.bounds.origin,favoriteOffset = favorites.contentView.bounds.origin
                    let travel = max(0,(today.documentView?.bounds.height ?? 0) - today.contentView.bounds.height)
                    today.contentView.scroll(to:NSPoint(x:0,y:travel));today.reflectScrolledClipView(today.contentView);await settle()
                    check(travel > 0 && today.contentView.bounds.origin.y > 0 && pins.convert(pins.bounds,to:nil) == pinnedFrame && pins.contentView.bounds.origin == pinOffset && favorites.contentView.bounds.origin == favoriteOffset,"Scrolling Today keeps the separate saved shelf fixed at \(name)")
                    check((pins.documentView?.bounds.height ?? 0) > pins.contentView.bounds.height,"Crowded folders and pins remain scrollable within their shelf at \(name)")
                }
                check(store.space.folderNames.contains(emptyFolder) && store.views[pageID] === web && web.window === window,"Resizing retains empty folders and the mounted page at \(name)")
                if let output = ProcessInfo.processInfo.environment["ALCOVE_SIDEBAR_SCREENSHOT_DIR"],scale == 1 {
                    let dir = URL(fileURLWithPath:output);try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
                    if let bitmap = hosting.bitmapImageRepForCachingDisplay(in:hosting.bounds) {
                        hosting.cacheDisplay(in:hosting.bounds,to:bitmap)
                        try bitmap.representation(using:.png,properties:[:])?.write(to:dir.appendingPathComponent("sidebar-\(Int(width))x\(Int(height)).png"))
                    }
                }
            }
        }
        window.setContentSize(NSSize(width: 960, height: 540))
        await settle(); hosting.layoutSubtreeIfNeeded()
        let overflowShelves = descendants(hosting, NSScrollView.self).filter {
            let frame = $0.convert($0.bounds, to: nil)
            return frame.width > 100 && frame.height > 30 && frame.maxX < 245
        }.sorted { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
        func overflowButton(_ direction: String) -> NSButton? {
            descendants(hosting, NSButton.self).first {
                $0.toolTip == "Show active tab" && $0.image?.accessibilityDescription == "Active tab \(direction)"
            }
        }
        func scroll(_ shelf: NSScrollView, to y: CGFloat) async {
            shelf.contentView.scroll(to: NSPoint(x: 0, y: y))
            shelf.reflectScrolledClipView(shelf.contentView)
            await settle(); hosting.layoutSubtreeIfNeeded()
        }
        func waitForLayout(_ predicate: () -> Bool) async -> Bool {
            for _ in 0..<100 {
                hosting.layoutSubtreeIfNeeded()
                if predicate() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            hosting.layoutSubtreeIfNeeded()
            return predicate()
        }
        func capture(_ name: String) throws {
            guard let output = ProcessInfo.processInfo.environment["ALCOVE_SIDEBAR_SCREENSHOT_DIR"],
                  let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to:
                URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
        }
        if overflowShelves.count == 3 {
            let today = overflowShelves[0], pins = overflowShelves[1], favorites = overflowShelves[2]
            let pinOffset = pins.contentView.bounds.origin, favoriteOffset = favorites.contentView.bounds.origin
            let bottom = max(0, (today.documentView?.bounds.height ?? 0) - today.contentView.bounds.height)
            await scroll(today, to: bottom)
            let above = overflowButton("above")
            check(above != nil, "Scrolling the active Today tab out of view shows its return control above")
            if above != nil, let output = ProcessInfo.processInfo.environment["ALCOVE_SIDEBAR_SCREENSHOT_DIR"],
               let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to:
                    URL(fileURLWithPath: output).appendingPathComponent("active-tab-above.png"))
            }
            above?.performClick(nil)
            await settle(); hosting.layoutSubtreeIfNeeded()
            check(above != nil && today.contentView.bounds.origin.y < bottom / 2 && store.selectedID == pageID &&
                  pins.contentView.bounds.origin == pinOffset && favorites.contentView.bounds.origin == favoriteOffset,
                  "The control reveals the existing selection in Today without moving either saved shelf")
            check(overflowButton("above") == nil, "The return control disappears once the active row is visible")
            await scroll(today, to: store.appearance.rowHeight * 0.75)
            check(overflowButton("above") != nil, "An active row with only a clipped edge visible offers a return control")
            await scroll(today, to: 0)
            if let last = store.sidebarLists.today.last?.id {
                store.selectAny(last)
                await settle(); hosting.layoutSubtreeIfNeeded()
                check(today.contentView.bounds.origin.y > bottom / 2 && overflowButton("below") == nil &&
                      pins.contentView.bounds.origin == pinOffset && favorites.contentView.bounds.origin == favoriteOffset,
                      "Choosing a distant Today tab reveals it without scrolling Pinned or Favorites")
                await scroll(today, to: 0)
                check(overflowButton("below") != nil, "An unmounted active Today row below the viewport shows the lower control")
                store.update(last) { $0.title = "Updated title" }
                await settle(); hosting.layoutSubtreeIfNeeded()
                check(today.contentView.bounds.origin.y == 0 && overflowButton("below") != nil,
                      "A page title update preserves a manual scroll away from the current tab")
            }
            if let pinned = store.sidebarLists.saved.tabsByFolder["Projects"]?.last?.id {
                store.selectAny(pinned)
                await settle(); hosting.layoutSubtreeIfNeeded()
                check(pins.contentView.bounds.origin.y > 0 && overflowButton("below") == nil &&
                      today.contentView.bounds.origin.y == 0 && favorites.contentView.bounds.origin == favoriteOffset,
                      "Choosing a distant pin reveals it in the folder without moving the other shelves")
                await scroll(pins, to: 0)
                let button = overflowButton("below")
                button?.performClick(nil)
                await settle(); hosting.layoutSubtreeIfNeeded()
                check(button != nil && pins.contentView.bounds.origin.y > 0 && store.selectedID == pinned,
                      "The return control reveals the active tab inside an expanded pinned folder")
                try store.setTabFolderExpanded("Projects", expanded: false, in: store.space.id)
                // Finish the focus change before a separate, deliberate manual scroll.
                await settle(); hosting.layoutSubtreeIfNeeded()
                await scroll(pins, to: 0)
                let collapsedReturnAppeared = await waitForLayout { overflowButton("below") != nil }
                let collapsedReturn = overflowButton("below")
                check(collapsedReturnAppeared && overflowButton("above") == nil && store.selectedID == pinned &&
                      store.space.collapsedFolders?.contains("Projects") == true && collapsedSelection() == .folder("Projects"),
                      "An offscreen collapsed folder offers a return control while preserving its active tab")
                let collapsedOffset = pins.contentView.bounds.origin.y
                collapsedReturn?.performClick(nil)
                let collapsedHeaderVisible = await waitForLayout {
                    overflowButton("above") == nil && overflowButton("below") == nil
                }
                check(collapsedReturn != nil && collapsedHeaderVisible && pins.contentView.bounds.origin.y > collapsedOffset &&
                      store.selectedID == pinned && store.space.collapsedFolders?.contains("Projects") == true &&
                      collapsedSelection() == .folder("Projects"),
                      "Returning to the active folder reveals its header without opening it or changing selection")
                try store.setTabFolderExpanded("Projects", expanded: true, in: store.space.id)
            }
            if let favorite = store.favorites.last?.id {
                store.selectAny(favorite)
                await settle(); hosting.layoutSubtreeIfNeeded()
                check(favorites.contentView.bounds.origin.y > 0 && overflowButton("below") == nil,
                      "Changing focus to a distant Favorite reveals its grid row")
                await scroll(favorites, to: 0)
                let button = overflowButton("below")
                button?.performClick(nil)
                await settle(); hosting.layoutSubtreeIfNeeded()
                check(button != nil && favorites.contentView.bounds.origin.y > 0 && store.selectedID == favorite,
                      "The return control reveals the active Favorite in its own shelf")
            }
            store.selectAny(descendant.id)
            try store.setTabFolderExpanded(nestedFolder, expanded: false, in: store.space.id)
            await settle(); hosting.layoutSubtreeIfNeeded()
            check(overflowButton("below") == nil && overflowButton("above") == nil &&
                  store.space.collapsedFolders?.contains(nestedFolder) == true && store.focusedID == descendant.id,
                  "A selected hidden pin reveals the closed subfolder without expanding it")
            await scroll(pins, to: 0)
            let childReturn = overflowButton("below")
            childReturn?.performClick(nil)
            await settle(); hosting.layoutSubtreeIfNeeded()
            check(childReturn != nil && pins.contentView.bounds.origin.y > 0 && overflowButton("below") == nil &&
                  store.space.collapsedFolders?.contains(nestedFolder) == true && store.focusedID == descendant.id,
                  "The return control reveals the collapsed child without opening it or changing the active tab")
            try capture("active-tab-in-collapsed-subfolder")
            try store.setTabFolderExpanded("Projects", expanded: false, in: store.space.id)
            await settle(); hosting.layoutSubtreeIfNeeded()
            await scroll(pins, to: 0)
            let parentReturn = overflowButton("below")
            parentReturn?.performClick(nil)
            await settle(); hosting.layoutSubtreeIfNeeded()
            check(parentReturn != nil && pins.contentView.bounds.origin.y > 0 && overflowButton("below") == nil &&
                  store.space.collapsedFolders?.contains("Projects") == true && store.focusedID == descendant.id,
                  "The return control reveals the nearest visible collapsed ancestor")
            try capture("active-tab-in-collapsed-parent")
            try store.setPinnedShelfCollapsed(true, in: store.space.id)
            await settle(); hosting.layoutSubtreeIfNeeded()
            try capture("active-tab-in-closed-pinned-shelf")
            try store.setPinnedShelfCollapsed(false, in: store.space.id)
            try store.setTabFolderExpanded("Projects", expanded: true, in: store.space.id)
            try store.setTabFolderExpanded(nestedFolder, expanded: true, in: store.space.id)
            store.selectAny(pageID)
        } else {
            check(false, "The overflow fixture receives all three native shelves")
        }
        window.setContentSize(NSSize(width: 760, height: 400))
        store.togglePin(pageID)
        await settle(); hosting.layoutSubtreeIfNeeded()
        func sidebarScrollHeights() -> [CGFloat] {
            descendants(hosting, NSScrollView.self).compactMap { scroll in
                let frame = scroll.convert(scroll.bounds, to: nil)
                return frame.width > 100 && frame.height > 30 && frame.maxX < 245 ? frame : nil
            }.sorted { $0.minY < $1.minY }.map(\.height)
        }
        let openShelf = sidebarScrollHeights()
        try store.setPinnedShelfCollapsed(true, in: store.space.id)
        await settle(); hosting.layoutSubtreeIfNeeded()
        let closedShelf = sidebarScrollHeights()
        check(openShelf.count == 3 && closedShelf.count == 2 &&
              (closedShelf.first ?? 0) > (openShelf.first ?? 0) + 20,
              "Closing the compact Pinned shelf gives its independent scroll area to Today")
        check(store.selectedID == pageID && store.views[pageID] === web && web.window === window,
              "Collapsing the Pinned section keeps its selected page live")
        try store.setPinnedShelfCollapsed(false, in: store.space.id)
        await settle(); hosting.layoutSubtreeIfNeeded()
        check(sidebarScrollHeights().count == 3, "Opening the Pinned shelf restores its independently scrollable list")
        store.togglePin(pageID)
        // Match the app's hosting and animated command submission path after the root already exists.
        window.setContentSize(NSSize(width:1260,height:820));await settle()
        hosting.sizingOptions = [.minSize]
        settings.animationsEnabled = true;store.appearance = settings
        guard let address = ProcessInfo.processInfo.environment["ALCOVE_EXTENSION_FIXTURE_URL"],let fixture = URL(string:address) else {throw CocoaError(.fileNoSuchFile)}
        for index in 0..<2 {
            store.showCommand(new:true);await settle()
            store.navigate(fixture.appendingPathComponent("dynamic-\(index)").absoluteString)
            let id = store.selectedID!
            await settle()
            guard let added = store.views[id] else {check(false,"A newly selected tab constructs its native page");continue}
            for _ in 0..<500 {
                if (try? await added.evaluateJavaScript("document.getElementById('owned-form') !== null")) as? Bool == true {break}
                try await Task.sleep(for:.milliseconds(10))
            }
            await settle()
            let frame = added.convert(added.bounds,to:hosting)
            check(added.window === window && added.isDescendant(of:hosting) && frame.width > 300 && frame.height > 200,"New tab \(index + 1) mounts at a visible size without unrelated layout changes")
            var visible = !added.isHiddenOrHasHiddenAncestor,ancestor:NSView? = added
            while let current = ancestor {visible = visible && current.alphaValue > 0.99 && (current.layer?.opacity ?? 1) > 0.99;ancestor = current.superview}
            check(visible,"New command tab \(index + 1) finishes its native visibility transition")
            if index == 1 { try await checkIconLoading(store, id: id, web: added, check: check) }
            if added.window !== window || frame.height <= 200 {print("DYNAMIC FRAME",frame,"HOST",added.superview?.bounds as Any)}
        }
        do {
            let showcase = try store.createSpace(name: "Research")
            store.selectSpace(showcase)
            let showcaseTab = store.newTab(url: URL(string: "about:blank")!)
            store.update(showcaseTab) { $0.title = "Reading list" }
            try store.createTabFolder(name: "Projects", in: showcase)
            try store.createTabFolder(name: "Field notes", in: showcase, parent: "Projects", adding: showcaseTab)
            try store.createTabFolder(name: "Reference", in: showcase, parent: "Field notes")
            try store.createTabFolder(name: "Archive", in: showcase)
            store.select(showcaseTab)
            window.setContentSize(NSSize(width: 800, height: 540))
            await settle(); hosting.layoutSubtreeIfNeeded()
            let shelves = descendants(hosting, NSScrollView.self).filter {
                let frame = $0.convert($0.bounds, to: hosting)
                return frame.width > 100 && frame.height >= 25 && frame.maxX < 245
            }.sorted { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
            // The empty Today scroll region can have no intrinsic width. Pinned is directly below Favorites.
            let pinnedHeight = shelves.dropLast().last?.bounds.height ?? 0
            let mounted = store.views[showcaseTab]?.window === window
            if pinnedHeight < 155 || !mounted {
                print("Sparse sidebar shelf heights: \(shelves.map { $0.bounds.height }), page mounted: \(mounted)")
            }
            check(pinnedHeight >= 155 && mounted,
                  "An empty Today section yields room for nested pins without disturbing the mounted page")
            if let output = ProcessInfo.processInfo.environment["ALCOVE_SIDEBAR_SCREENSHOT_DIR"],
               let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output).appendingPathComponent("sidebar-nested.png"))
                for title in ["Research notes", "Project roadmap", "Design review", "Reference library", "Reading list"] {
                    let id = store.newTab(url: URL(string: "about:blank")!)
                    store.update(id) { $0.title = title }
                }
                _ = store.advanceRecentTab(1)
                await settle(); hosting.layoutSubtreeIfNeeded()
                if let switcher = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                    hosting.cacheDisplay(in: hosting.bounds, to: switcher)
                    try switcher.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output).appendingPathComponent("recent-tabs.png"))
                }
                store.cancelRecentTabSwitcher()
            }
        }

        if let gesture = descendants(hosting, SidebarSpaceSwipeRegion.Host.self).first,
           let first = store.session.spaces.first?.id, store.space.id != first {
            let second = store.space.id
            let originalTab = store.selectedID
            window.claimsKeyForGestures = true
            store.selectSpace(first)
            await settle()
            hosting.layoutSubtreeIfNeeded()
            let frame = gesture.convert(gesture.bounds.intersection(gesture.visibleRect), to: nil)
            check(frame.width > 100 && frame.height > 120 && frame.minY > 28 && frame.maxX < 245,
                  "The mounted Space gesture covers the sidebar tab shelves and excludes the footer and page")
            let shelf = NSPoint(x: frame.midX, y: frame.midY)
            let footer = NSPoint(x: frame.midX, y: frame.minY - 16)
            let page = NSPoint(x: frame.maxX + 90, y: frame.midY)
            func send(_ phase: CGScrollPhase, x: Int32 = 0, y: Int32 = 0,
                      at point: NSPoint, units: CGScrollEventUnit = .pixel,
                      flags: CGEventFlags = []) -> Bool {
                guard let cgEvent = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2,
                                            wheel1: y, wheel2: x, wheel3: 0) else { return false }
                // Avoid inheriting modifier flags from unrelated keyboard activity in the VM.
                cgEvent.flags = flags
                cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
                let expected: NSEvent.Phase
                switch phase {
                case .began: expected = .began
                case .changed: expected = .changed
                case .ended: expected = .ended
                case .cancelled: expected = .cancelled
                case .mayBegin: expected = .mayBegin
                @unknown default: return false
                }
                guard let event = NSEvent(cgEvent: cgEvent), event.phase == expected,
                      event.hasPreciseScrollingDeltas == (units == .pixel) else {
                    check(false, "Core Graphics preserves the fixture's scroll phase and precision")
                    return false
                }
                return gesture.route(event, in: window, at: point) == nil
            }
            check(!send(.began, x: -22, at: footer) &&
                  !send(.changed, x: -95, at: shelf) && !send(.ended, at: shelf) && store.space.id == first,
                  "A gesture starting on the footer retains footer scrolling after crossing into the tab list")
            check(!send(.began, x: -25, at: page) &&
                  !send(.changed, x: -95, at: shelf) && !send(.ended, at: shelf) && store.space.id == first,
                  "A gesture starting on the webpage cannot switch Spaces by crossing the sidebar")
            check(!send(.began, y: -30, at: shelf) &&
                  !send(.changed, x: -110, y: -14, at: shelf) && !send(.ended, at: shelf) && store.space.id == first,
                  "Native vertical scrolling passes through the shelf without selecting a Space")
            check(!send(.began, x: -24, at: shelf, units: .line) &&
                  !send(.changed, x: -100, at: shelf, units: .line) && store.space.id == first,
                  "Coarse wheel events leave Space navigation untouched")
            check(!send(.began, x: -83, at: shelf, flags: .maskShift) &&
                  !send(.ended, at: shelf) && store.space.id == first,
                  "Using a modifier during a scroll gesture leaves Space navigation untouched")
            func captureSwipe(_ name: String) async throws {
                guard let output = ProcessInfo.processInfo.environment["ALCOVE_SIDEBAR_SCREENSHOT_DIR"] else { return }
                await settle()
                hosting.layoutSubtreeIfNeeded()
                guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to:
                    URL(fileURLWithPath: output).appendingPathComponent("space-swipe-" + name + ".png"))
            }
            check(send(.began, x: -20, at: shelf), "A horizontal swipe starts inside the Space shelves")
            try await captureSwipe("short")
            check(send(.changed, x: -88, at: shelf) && store.space.id == first,
                  "A mounted horizontal gesture tracks without switching before release")
            try await captureSwipe("ready")
            check(send(.ended, at: shelf) && store.space.id == second && store.selectedID == originalTab,
                  "Releasing a sidebar swipe selects the adjacent Space and its saved tab")
            await settle()
            check(send(.began, x: 24, at: shelf) && send(.changed, x: 89, at: shelf),
                  "A reverse swipe can reach the previous Space without committing")
            try await captureSwipe("reverse")
            check(send(.cancelled, at: shelf) && store.space.id == second,
                  "Cancelling a native reverse swipe leaves the current Space selected")
            try await captureSwipe("cancelled")
            let previousAppearance = store.appearance
            store.appearance.animationsEnabled = false
            await settle()
            try await captureSwipe("still")
            check(send(.began, x: 73, at: shelf) && store.space.id == second && store.selectedID == originalTab,
                  "A no-motion swipe leaves the current Space and its active tab intact while tracking")
            try await captureSwipe("still-ready")
            check(send(.changed, x: -50, at: shelf) && send(.ended, at: shelf) &&
                  store.space.id == second && store.selectedID == originalTab,
                  "Retreating below the release threshold cancels the destination even without animations")
            store.appearance = previousAppearance
            await settle()
            check(send(.began, x: 32, at: shelf) && send(.changed, x: 92, at: shelf) &&
                  send(.ended, at: shelf) && store.space.id == first,
                  "Swiping back across the mounted sidebar returns to the original Space")
            await settle()
            check(send(.began, x: -74, at: shelf), "A mounted sidebar can begin a swipe before its Space order changes")
            try store.moveSpace(second, to: 0)
            _ = send(.ended, at: shelf)
            check(store.space.id == first, "A swipe cannot select a Space moved to the opposite side before the next render")
            try store.moveSpace(second, to: 1)
            store.selectSpace(first)
            await settle()
            check(send(.began, x: -74, at: shelf), "A fresh stable sidebar can begin another native swipe")
            store.showCommand()
            await settle()
            check(!send(.ended, at: shelf) && store.space.id == first,
                  "Opening the command overlay cancels a pending Space switch")
            store.dismissCommand()
            await settle()

            // Release in the same turn as the keyboard action, before SwiftUI can refresh the gesture region.
            check(send(.began, x: -74, at: shelf), "A swipe begins before the new-tab command opens")
            store.showCommand(new: true)
            store.command = "Keep this draft"
            _ = send(.ended, at: shelf)
            check(store.space.id == first && store.commandVisible && store.commandOpensNewTab && store.command == "Keep this draft",
                  "An immediate swipe release preserves the new-tab command and its draft in the original Space")
            store.dismissCommand()
            if store.space.id != first { store.selectSpace(first) }
            await settle()

            check(send(.began, x: -74, at: shelf), "A swipe begins before the recent-tab switcher opens")
            let openedSwitcher = store.advanceRecentTab(1)
            let highlightedTab = store.visibleRecentTabSwitcher?.selected.id
            _ = send(.ended, at: shelf)
            check(openedSwitcher && highlightedTab != nil && store.space.id == first &&
                  store.visibleRecentTabSwitcher?.selected.id == highlightedTab,
                  "An immediate swipe release preserves the recent-tab switcher and its highlighted tab")
            store.cancelRecentTabSwitcher()
            if store.space.id != first { store.selectSpace(first) }
            await settle()

            let menu = NSMenu(title: "Owned sidebar menu")
            check(send(.began, x: -75, at: shelf), "A mounted native menu fixture begins with an active swipe")
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
            check(!send(.changed, x: -22, at: shelf) && !send(.began, x: -82, at: shelf),
                  "Native menu tracking cancels the active swipe and rejects new gestures")
            NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
            check(!send(.ended, at: shelf) && store.space.id == first,
                  "Ending native menu tracking cannot commit a swipe started before the menu")
            if let current = store.currentView, let source = try? BoostEditSource(store: store, web: current) {
                check(send(.began, x: -74, at: shelf), "A fresh swipe can start after the menu stops tracking")
                let boost = SiteBoost(content: BoostContent(name: "Owned swipe picker", host: source.host))
                store.boostPicker = BoostPickerSession(source: source, boost: boost)
                _ = send(.ended, at: shelf)
                check(store.space.id == first && store.boostPicker?.source === source,
                      "Opening the element picker preserves its Space and mounted document during a swipe")
                store.cancelBoostPicker()
            } else {
                check(false, "The swipe interruption probe has an owned web document for its element picker")
            }
            store.selectSpace(second)
            await settle()
            window.claimsKeyForGestures = false
        } else {
            check(false, "The multi-Space browser exposes a native sidebar gesture region")
        }
        let splitTabs = (1...4).map { index in
            store.newTab(url: URL(string: "about:blank#split-layout-\(index)"))
        }
        store.select(splitTabs[0])
        for id in splitTabs.dropFirst() { store.openInSplit(id) }
        await settle(); hosting.layoutSubtreeIfNeeded()
        let pages = splitTabs.compactMap { store.views[$0] }
        let pageTitles = ["Field Notes", "Project Plan", "Reference", "Reading List"]
        for (index, page) in pages.enumerated() {
            let title = pageTitles[index]
            page.loadHTMLString("""
                <!doctype html><meta name="viewport" content="width=device-width"><title>\(title)</title>
                <style>body { background: #f7f4ee; color: #202031; font: 16px system-ui; margin: 20px; }
                h1 { font-size: clamp(16px, 6vw, 27px); font-weight: 600; } input { width: min(100%, 14em); box-sizing: border-box; }</style>
                <h1>\(title)</h1><input id="split-note" aria-label="Note">
                """, baseURL: nil)
        }
        for (index, page) in pages.enumerated() {
            for _ in 0..<100 {
                if (try? await page.evaluateJavaScript("document.getElementById('split-note') !== null")) as? Bool == true { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            _ = try await page.evaluateJavaScript("document.getElementById('split-note').value = 'Draft \(index + 1)'")
        }
        for (size, axis) in [(NSSize(width: 760, height: 400), BrowserSplitAxis.columns),
                             (NSSize(width: 960, height: 540), BrowserSplitAxis.rows)] {
            if store.splitLayout?.axis != axis { store.flipSplit() }
            window.setContentSize(size); await settle(); hosting.layoutSubtreeIfNeeded()
            let frames = pages.map { $0.convert($0.bounds, to: hosting) }
            check(pages.count == 4 && zip(splitTabs, pages).allSatisfy { id, page in
                store.views[id] === page && page.window === window && page.isDescendant(of: hosting)
            }, "Four \(axis) use the same mounted WebKit views after resizing and rotation")
            let ordered = zip(frames, frames.dropFirst()).allSatisfy { a, b in
                if axis == .columns { return a.maxX <= b.minX + 1 }
                return hosting.isFlipped ? a.maxY <= b.minY + 1 : b.maxY <= a.minY + 1
            }
            let hostedBounds = hosting.bounds.insetBy(dx: -1, dy: -1)
            let allVisible = frames.allSatisfy { $0.width >= 64 && $0.height >= 64 && hostedBounds.contains($0) }
            if !ordered || !allVisible { print("Split \(axis) frames: \(frames), host: \(hostedBounds)") }
            check(frames.count == 4 && ordered && allVisible, "Four \(axis) remain visible inside the window at \(Int(size.width))×\(Int(size.height))")
        }
        store.flipSplit()
        window.setContentSize(NSSize(width: 1260, height: 820)); await settle(); hosting.layoutSubtreeIfNeeded()
        if let split = descendants(hosting, NSSplitView.self).first(where: { $0.isVertical && $0.arrangedSubviews.count == 4 }) {
            let before = split.arrangedSubviews[0].frame.maxX
            split.setPosition(before + 20, ofDividerAt: 0)
            await settle(); hosting.layoutSubtreeIfNeeded()
            let moved = split.arrangedSubviews[0].frame.maxX
            store.focusPane(splitTabs[2])
            await settle(); hosting.layoutSubtreeIfNeeded()
            check(abs(moved - before) >= 8 && abs(split.arrangedSubviews[0].frame.maxX - moved) <= 2,
                  "The native divider resizes the panes and keeps its position after a focus change")
        } else { check(false, "Four columns expose a native, movable divider") }
        if var savedSizes = store.splitLayout {
            func matchesSavedSizes(_ axis: BrowserSplitAxis) -> Bool {
                let columns = axis == .columns
                guard let split = descendants(hosting, NSSplitView.self).first(where: {
                    $0.isVertical == columns && $0.arrangedSubviews.count == 4
                }) else { return false }
                let extent = columns ? split.bounds.width : split.bounds.height
                let available = extent - 3 * split.dividerThickness
                let minimum = min(columns ? 160.0 : 112.0, max(0, available / 4 - 1))
                let actual = split.arrangedSubviews.map { columns ? $0.frame.width : $0.frame.height }
                guard let expected = savedSizes.fittedPaneLengths(available: available, minimum: minimum) else { return false }
                let matches = zip(actual, expected).allSatisfy { abs($0 - $1) <= 3 }
                if !matches { print("Split \(axis) size restoration. Expected \(expected), got \(actual)") }
                return matches
            }
            check(savedSizes.paneFractions == nil, "Programmatic native divider adjustment does not record a user resize")
            savedSizes.rememberPaneSizes([320, 180, 260, 240])
            store.splitLayout = savedSizes
            await settle(); hosting.layoutSubtreeIfNeeded()
            check(matchesSavedSizes(.columns), "Four live native columns apply unequal proportions from the model")
            store.select(pageID)
            await settle(); hosting.layoutSubtreeIfNeeded()
            store.select(splitTabs[0])
            await settle(); hosting.layoutSubtreeIfNeeded()
            check(matchesSavedSizes(.columns), "Selecting a saved split again restores all three divider positions")
            window.setContentSize(NSSize(width: 760, height: 400)); await settle(); hosting.layoutSubtreeIfNeeded()
            check(matchesSavedSizes(.columns) && store.splitLayout?.paneFractions == savedSizes.paneFractions,
                  "A narrow window temporarily fits four panes without changing the saved proportions")
            window.setContentSize(NSSize(width: 1260, height: 820)); await settle(); hosting.layoutSubtreeIfNeeded()
            check(matchesSavedSizes(.columns), "Widening the window recovers the user’s divider proportions")
            store.flipSplit()
            await settle(); hosting.layoutSubtreeIfNeeded()
            check(matchesSavedSizes(.rows), "Four stacked panes restore the same proportions along the new axis")
        } else { check(false, "Split size restoration can find the selected split group") }
        var drafts: [String] = []
        for page in pages {
            let draft = try await page.evaluateJavaScript("document.getElementById('split-note').value") as? String
            drafts.append(draft ?? "")
        }
        check(drafts == ["Draft 1", "Draft 2", "Draft 3", "Draft 4"], "All four unsaved forms survive two orientation changes and divider resizing")
        if let output = ProcessInfo.processInfo.environment["ALCOVE_SIDEBAR_SCREENSHOT_DIR"],
           let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output).appendingPathComponent("four-pane.png"))
        }
        _ = try store.createSpace(name: "Empty Pinned fixture")
        window.setContentSize(NSSize(width: 800, height: 540))
        await settle()
        hosting.layoutSubtreeIfNeeded()
        let emptyShelfOverflow = descendants(hosting, NSScrollView.self).contains { scroll in
            let frame = scroll.convert(scroll.bounds, to: hosting)
            return frame.maxX < 245 && frame.height >= 25 && frame.height <= 40 &&
                (scroll.documentView?.bounds.height ?? 0) > scroll.contentView.bounds.height + 1
        }
        check(!emptyShelfOverflow, "An empty pinned shelf has no overflowing scroll view")
        print("Sidebar organization layout checks: \(failures) failures");exit(failures == 0 ? 0 : 1)
    }
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("SIDEBAR_APPKIT_FIXTURE_ERROR", error); exit(1) }
        }
        NSApp.run()
    }

}
