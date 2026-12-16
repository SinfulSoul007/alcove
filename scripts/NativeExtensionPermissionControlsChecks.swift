import AppKit
import BrowserCore

/// Real native manager and accessibility actions; only the vendor mutation and
/// catalog reply boundary are controlled. No actual Chromium execution claimed.
@main struct NativeExtensionPermissionControlsChecks {
    static let id = String(repeating: "a", count: 32)
    static func catalog(available: Bool = true, allowed: Bool = false, modifiable: Bool = true,
                        options: String? = nil, extensionEnabled: Bool = true, blocked: Bool = false,
                        fileAccess: Bool = false, privateAccess: Bool = false) throws -> EngineExtensionCatalog {
        let row: [String: Any] = ["id": id, "name": "Owned user-script fixture", "version": "1", "description": "Controlled permission fixture",
            "state": extensionEnabled ? "enabled" : "disabled", "location": "internal", "enabled": extensionEnabled, "incognito": privateAccess, "fileAccess": fileAccess,
            "userScriptsAvailable": available, "userScripts": allowed, "pinned": false, "mayModify": modifiable,
            "blockedByPolicy": blocked, "permissions": ["userScripts"], "sites": ["https://example.com/*"], "errors": [],
            "siteAccess": NSNull(), "optionsUrl": options as Any? ?? NSNull(), "homepageUrl": NSNull(), "path": NSNull()]
        return try EngineExtensionCatalog(data: JSONSerialization.data(withJSONObject: ["extensions": [row]]))
    }
    @MainActor final class Profile {}
    @MainActor final class Fixture {
        let profile = Profile(), profileID = UUID()
        var valid = true, queue: [@MainActor () -> Void] = [], catalog: EngineExtensionCatalog
        var loads = 0, mutations: [EngineExtensionManagementCommand] = []
        var catalogReply: EngineExtensionManagementSession<Profile>.CatalogCompletion?
        var mutationReply: EngineExtensionManagementSession<Profile>.MutationCompletion?
        var deferCatalog = false
        var optionsURLs:[URL]=[],openOptionsResult=true
        lazy var scope = EngineExtensionCatalogScope(profile: profile, directory: "/original/normal/profile", isCurrent: { [weak self] in self?.valid == true })!
        lazy var model = BrowserNativeExtensionManagerModel(profileID: profileID, profileName: "Original normal profile", openOptionsPage: { [weak self] url in
            guard let self,self.valid else{return false};self.optionsURLs.append(url);return self.openOptionsResult
        }, makeSession: { [unowned self] changed in
            EngineExtensionManagementSession(scope: scope, isReady: { true }, schedule: { [weak self] in self?.queue.append($0) }, startTimeout: { _ in {} },
                load: { [weak self] captured, gate, answer in
                    guard let self, gate() else { return {} }
                    precondition(captured.profile === self.profile && captured.directory == "/original/normal/profile")
                    self.loads += 1; self.catalogReply = answer
                    if !self.deferCatalog { answer(.success(self.catalog)) }
                    return {}
                }, mutate: { [weak self] captured, command, gate, answer in
                    guard let self, gate() else { return {} }
                    precondition(captured.profile === self.profile && captured.directory == "/original/normal/profile")
                    self.mutations.append(command); self.mutationReply = answer; return {}
                }, changed: changed)
        })
        init(_ catalog: EngineExtensionCatalog) { self.catalog = catalog }
        func flush() { var count = 0; while !queue.isEmpty { queue.removeFirst()(); count += 1; precondition(count < 100) } }
        func start() { model.refresh(); flush() }
    }
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Requires qualified disposable macOS 26 / Xcode 26.5 CI.\n", stderr); exit(78) }
        setbuf(stdout, nil)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60) { fputs("FAIL: User-script control fixture timeout\n", stderr); _exit(124) }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run()) } catch { print("FAIL: User-script control fixture precondition", error); exit(2) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws -> Int32 {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print("\(value ? "PASS" : "FAIL"): \(name)") }
        func wait(_ stage: String = "permission control", diagnostics: @MainActor () -> String = { "" },
                  _ condition: @MainActor () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            guard condition() else {
                print("TRACE: wait timeout stage=\(stage) \(diagnostics())")
                throw CocoaError(.userCancelled)
            }
        }
        func attribute(_ node: AnyObject, _ name: NSAccessibility.Attribute) -> Any? {
            let selector = NSSelectorFromString("accessibilityAttributeValue:")
            guard let object = node as? NSObject, object.responds(to: selector) else { return nil }
            return object.perform(selector, with: name.rawValue)?.takeUnretainedValue()
        }
        func elements(_ root: Any) -> [AnyObject] {
            var result: [AnyObject] = [], visited: Set<ObjectIdentifier> = []
            func walk(_ value: Any) {
                let node = value as AnyObject
                guard result.count < 3000, visited.insert(ObjectIdentifier(node)).inserted else { return }
                result.append(node)
                // NSHostingView vends SwiftUI's semantic elements in navigation
                // order. Its backing NSButtons can be ignored and unlabeled.
                // Resolve those public semantic children before inspecting IDs.
                let children=(attribute(node,.children) as? [Any] ?? []) + (node.accessibilityChildren?() ?? [])
                let navigation=modern(node,"accessibilityChildrenInNavigationOrder") as? [Any] ?? []
                let nativeChildren=(node as? NSView)?.subviews ?? []
                let unignored=NSAccessibility.unignoredChildren(from:children + navigation + nativeChildren)
                (children + navigation + unignored + nativeChildren).forEach(walk)
            }
            walk(root); return result
        }
        func toggle(in window: NSWindow?) -> AnyObject? {
            guard let view = window?.contentView else { return nil }
            return elements(view).first {
                let identifier=attribute($0,.identifier) as? String ?? modern($0,"accessibilityIdentifier") as? String ?? ($0 as? NSView)?.identifier?.rawValue
                return identifier == "AlcoveExtensionUserScripts-" + id
            }
        }
        func optionsButton(in window:NSWindow?)->NSButton? {
            guard let view=window?.contentView else{return nil}
            return elements(view).compactMap{$0 as? NSButton}.first{$0.identifier?.rawValue=="AlcoveExtensionOptions-"+id}
        }
        func revocationButton(_ permission:EngineExtensionRevocablePermission,in window:NSWindow?)->NSButton? {
            guard let view=window?.contentView else{return nil}
            let identifier="AlcoveExtensionRevoke-"+permission.rawValue+"-"+id
            return elements(view).compactMap{$0 as? NSButton}.first{$0.identifier?.rawValue==identifier}
        }
        func modern(_ node: AnyObject, _ property: String) -> Any? {
            let selector=NSSelectorFromString(property)
            guard let object=node as? NSObject,object.responds(to:selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        func treeSummary(in window: NSWindow?) -> String {
            guard let window,let root=window.contentView else { return "window or content missing" }
            let ax=elements(root)
            let nodes=ax.prefix(40).map { node in
                let identifier=attribute(node,.identifier) ?? modern(node,"accessibilityIdentifier")
                let role=attribute(node,.role) ?? modern(node,"accessibilityRole")
                let title=attribute(node,.title) ?? modern(node,"accessibilityTitle") ?? modern(node,"accessibilityLabel")
                return "type=\(String(describing:type(of:node))) id=\(String(describing:identifier).prefix(100)) role=\(String(describing:role).prefix(60)) title=\(String(describing:title).prefix(100))"
            }
            var views:[String]=[]
            func walk(_ view:NSView) {
                guard views.count<30 else { return }
                views.append("\(String(describing:type(of:view))) frame=\(view.frame) subviews=\(view.subviews.count) axChildren=\((modern(view,"accessibilityChildren") as? [Any])?.count ?? -1) navigation=\((modern(view,"accessibilityChildrenInNavigationOrder") as? [Any])?.count ?? -1) unignored=\(NSAccessibility.unignoredChildrenForOnlyChild(from:view).count) id=\(String(describing:modern(view,"accessibilityIdentifier")).prefix(100)) label=\(String(describing:modern(view,"accessibilityLabel")).prefix(100)) buttonTitle=\((view as? NSButton)?.title ?? "none")")
                view.subviews.forEach(walk)
            }
            walk(root)
            return "active=\(NSApp.isActive) key=\(NSApp.keyWindow?.windowNumber ?? -1) manager=\(window.windowNumber) visible=\(window.isVisible) frame=\(window.frame) axCount=\(ax.count) AX=[\(nodes.joined(separator:" | "))] VIEWS=[\(views.joined(separator:" | "))]"
        }
        func value(_ node: AnyObject?) -> Int? {
            guard let node else { return nil }
            if let button=node as? NSButton { return button.state.rawValue }
            if let value=attribute(node, .value) as? NSNumber { return value.intValue }
            let selector=NSSelectorFromString("accessibilityValue")
            guard let object=node as? NSObject,object.responds(to:selector) else { return nil }
            return (object.perform(selector)?.takeUnretainedValue() as? NSNumber)?.intValue
        }
        func press(_ node: AnyObject?) {
            guard let node else { return }
            if let button=node as? NSButton { button.performClick(nil); return }
            let names = NSSelectorFromString("accessibilityActionNames"), perform = NSSelectorFromString("accessibilityPerformAction:")
            if let object = node as? NSObject, object.responds(to: names), object.responds(to: perform),
               let actions = object.perform(names)?.takeUnretainedValue() as? [String], actions.contains(NSAccessibility.Action.press.rawValue) {
                _ = object.perform(perform, with: NSAccessibility.Action.press.rawValue)
            } else { _ = node.accessibilityPerformPress?() }
        }
        let source = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 650), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        source.isReleasedWhenClosed = false; defer { source.close() }
        let off = try catalog(), on = try catalog(allowed: true), fixture = Fixture(off); fixture.start()
        let controller = BrowserNativeExtensionManagerWindow(model: fixture.model, sourceWindow: source, closed: {})
        defer { controller.close() }
        controller.surface(); NSApp.activate(ignoringOtherApps: true)
        print("TRACE: manager before checkbox lookup entries=\(fixture.model.catalog?.entries.count ?? -1) available=\(fixture.model.catalog?.entries.first?.userScriptsAvailable ?? false) busy=\(fixture.model.busy) closed=\(fixture.model.isClosed) queued=\(fixture.queue.count) loads=\(fixture.loads)")
        try await wait("initial checkbox lookup", diagnostics: {
            "entries=\(fixture.model.catalog?.entries.count ?? -1) available=\(fixture.model.catalog?.entries.first?.userScriptsAvailable ?? false) busy=\(fixture.model.busy) closed=\(fixture.model.isClosed) error=\(String(describing:fixture.model.errorMessage)) \(treeSummary(in:controller.window))"
        }) { toggle(in: controller.window) != nil }
        guard let permissionControl=toggle(in:controller.window) else{throw CocoaError(.userCancelled)}
        check((permissionControl as? NSButton)?.title == "Allow user scripts" &&
              modern(permissionControl,"accessibilityLabel") as? String == "Allow user scripts" &&
              modern(permissionControl,"accessibilityRole") as? String == NSAccessibility.Role.checkBox.rawValue,
              "The real permission checkbox exposes its native title, accessible label and checkbox role")
        check(value(permissionControl) == 0 && fixture.mutations.isEmpty,
              "The actual native manager shows available user-script access off without auto-enabling it")
        fixture.deferCatalog = true
        press(toggle(in: controller.window)); try await wait("checkbox action starts mutation", diagnostics: { treeSummary(in:controller.window) }) { fixture.model.busy }; fixture.flush()
        check(fixture.mutations == [.setUserScripts(id, true)] && fixture.model.catalog == off && value(toggle(in:controller.window)) == 0,
              "Pressing the real opt-in control dispatches one original-profile grant without claiming changed access")
        fixture.mutationReply?(.success(())); fixture.flush()
        check(fixture.loads == 2 && fixture.model.busy && fixture.model.catalog == off,
              "The native control waits for refreshed registry state after acknowledgement")
        fixture.catalogReply?(.success(on))
        try await wait("refreshed checkbox enabled state", diagnostics: { "catalogAllowed=\(fixture.model.catalog?.entries.first?.userScripts ?? false) busy=\(fixture.model.busy) \(treeSummary(in:controller.window))" }) { value(toggle(in: controller.window)) == 1 && !fixture.model.busy }
        check(fixture.model.catalog == on, "The actual native checkbox reflects the refreshed enabled state")
        press(toggle(in: controller.window)); try await wait("checkbox action starts mutation", diagnostics: { treeSummary(in:controller.window) }) { fixture.model.busy }; fixture.flush()
        check(fixture.mutations == [.setUserScripts(id, true), .setUserScripts(id, false)],
              "Pressing the same real control explicitly revokes user-script access")
        fixture.mutationReply?(.success(())); fixture.flush(); fixture.catalogReply?(.success(off))
        try await wait("refreshed checkbox revoked state", diagnostics: { "catalogAllowed=\(fixture.model.catalog?.entries.first?.userScripts ?? false) busy=\(fixture.model.busy) \(treeSummary(in:controller.window))" }) { value(toggle(in: controller.window)) == 0 && !fixture.model.busy }
        check(fixture.model.catalog == off, "Refreshed native state confirms the revoked permission")
        controller.close()
        let unavailable = Fixture(try catalog(available: false)); unavailable.start()
        let unavailableWindow = BrowserNativeExtensionManagerWindow(model: unavailable.model, sourceWindow: source, closed: {})
        defer { unavailableWindow.close() }; unavailableWindow.surface()
        check(toggle(in: unavailableWindow.window) == nil && !unavailable.model.canChangeUserScripts(unavailable.catalog.entries[0]),
              "An unavailable extension offers no actionable user-script grant control")
        unavailable.model.perform(.setUserScripts(id, true)); unavailable.flush()
        check(unavailable.mutations.isEmpty && unavailable.model.errorMessage == "User scripts are unavailable for this extension.",
              "A stale unavailable action reports the native capability limit without granting permission")
        unavailableWindow.close()
        let policy = Fixture(try catalog(modifiable: false)); policy.start()
        let policyWindow = BrowserNativeExtensionManagerWindow(model: policy.model, sourceWindow: source, closed: {})
        defer { policyWindow.close() }; policyWindow.surface()
        try await wait("policy checkbox lookup", diagnostics: { treeSummary(in:policyWindow.window) }) { toggle(in: policyWindow.window) != nil }
        press(toggle(in: policyWindow.window)); policy.flush()
        check(!policy.model.canChangeUserScripts(policy.catalog.entries[0]) && policy.mutations.isEmpty,
              "The actual policy-disabled user-script control cannot modify the extension")
        policyWindow.close()
        let revoked = Fixture(off); revoked.start(); revoked.model.perform(.setUserScripts(id, true)); revoked.valid = false; revoked.flush()
        check(revoked.model.isClosed && revoked.mutations.isEmpty,
              "Revoking the held normal-profile scope before deferred dispatch prevents the grant")
        let optionsURL="chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options.html?mode=advanced#filters"
        let options=Fixture(try catalog(available:false,modifiable:false,options:optionsURL));options.start()
        let optionsWindow=BrowserNativeExtensionManagerWindow(model:options.model,sourceWindow:source,closed:{})
        defer{optionsWindow.close()};optionsWindow.surface()
        try await wait("native options button",diagnostics:{treeSummary(in:optionsWindow.window)}){optionsButton(in:optionsWindow.window) != nil}
        let original=options.model.catalog!.entries[0]
        check(optionsButton(in:optionsWindow.window)?.title=="Options…" && optionsButton(in:optionsWindow.window)?.isEnabled==true && options.optionsURLs.isEmpty,
              "The actual native options button is available without modifying the extension or opening it automatically")
        press(optionsButton(in:optionsWindow.window))
        check(options.optionsURLs.map(\.absoluteString)==[optionsURL] && options.model.profileID==options.profileID,
              "The real native options action submits the exact extension resource to its captured original profile route")
        options.catalog=try catalog(available:false,options:optionsURL,blocked:true);options.model.refresh();options.flush()
        try await wait("policy-disabled options button"){optionsButton(in:optionsWindow.window)?.isEnabled==false}
        press(optionsButton(in:optionsWindow.window));options.model.openOptions(original)
        check(options.optionsURLs.count==1 && !options.model.canOpenOptions(options.catalog.entries[0]),
              "Policy blocking and a stale catalog entry prevent native options navigation")
        options.catalog=try catalog(available:false,options:optionsURL,extensionEnabled:false);options.model.refresh();options.flush()
        check(!options.model.canOpenOptions(options.catalog.entries[0]),"Disabled extensions cannot open native options")
        options.catalog=try catalog(available:false,options:optionsURL);options.model.refresh();options.flush()
        options.openOptionsResult=false;options.model.openOptions(options.catalog.entries[0])
        check(options.model.errorMessage != nil,"A refused original-profile options route is visibly unavailable")
        options.openOptionsResult=true;options.valid=false;options.model.openOptions(options.catalog.entries[0])
        check(options.optionsURLs.count==2,"A revoked original-profile options capability never reaches navigation")
        options.model.close();options.model.openOptions(original)
        check(options.optionsURLs.count==2 && options.model.isClosed,"Closing the native manager retires its options action")
        optionsWindow.close()
        let foreign=Fixture(try catalog(available:false,options:"chrome-extension://bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/options.html"));foreign.start()
        let foreignWindow=BrowserNativeExtensionManagerWindow(model:foreign.model,sourceWindow:source,closed:{})
        defer{foreignWindow.close()};foreignWindow.surface()
        check(optionsButton(in:foreignWindow.window)==nil && !foreign.model.canOpenOptions(foreign.catalog.entries[0]),
              "Foreign extension options metadata exposes no actionable native control")
        foreignWindow.close()

        let active=try catalog(available:false,fileAccess:true,privateAccess:true)
        let privateOnly=try catalog(available:false,privateAccess:true)
        let access=Fixture(active);access.start()
        let accessWindow=BrowserNativeExtensionManagerWindow(model:access.model,sourceWindow:source,closed:{})
        defer{accessWindow.close()};accessWindow.surface()
        try await wait("native access removal buttons") {
            revocationButton(.fileAccess,in:accessWindow.window) != nil && revocationButton(.privateAccess,in:accessWindow.window) != nil
        }
        guard let fileButton=revocationButton(.fileAccess,in:accessWindow.window),
              let privateButton=revocationButton(.privateAccess,in:accessWindow.window) else{throw CocoaError(.userCancelled)}
        check(fileButton.title=="Remove file URL access" && fileButton.accessibilityLabel()==fileButton.title &&
              fileButton.accessibilityRole() == .button && fileButton.accessibilityIdentifier()=="AlcoveExtensionRevoke-fileAccess-"+id &&
              privateButton.title=="Remove private access" && privateButton.accessibilityLabel()==privateButton.title &&
              privateButton.accessibilityRole() == .button && privateButton.accessibilityIdentifier()=="AlcoveExtensionRevoke-incognito-"+id,
              "The native manager exposes distinct accessible button roles, labels and identifiers for active grants")
        let pressed=fileButton.accessibilityPerformPress()
        check(pressed,"The AppKit accessibility action reports that it delivered the original button action")
        func accessRouteReady() -> Bool {
            access.flush()
            return access.loads==2 && access.mutations==[.revokePermission(id,.fileAccess)] && access.model.catalog==active
        }
        try await wait("file access AX route",diagnostics:{
            "delivered=\(pressed) loads=\(access.loads) mutations=\(access.mutations.count) catalogUnchanged=\(access.model.catalog==active)"
        }) {accessRouteReady()}
        check(accessRouteReady(),
              "The native accessibility press uses the captured normal profile and waits for native readback")
        access.deferCatalog=true
        access.mutationReply?(.success(()));access.flush()
        check(access.loads==3 && access.model.busy && access.model.catalog==active,"The real manager does not remove the reported grant on acknowledgement alone")
        access.catalogReply?(.success(privateOnly))
        try await wait("remove inactive file control after readback") {
            revocationButton(.fileAccess,in:accessWindow.window)==nil && revocationButton(.privateAccess,in:accessWindow.window)?.isEnabled==true
        }
        access.model.revoke(.privateAccess,from:active.entries[0]);access.flush()
        check(access.mutations==[.revokePermission(id,.fileAccess)] && !access.model.canRevoke(.fileAccess,from:privateOnly.entries[0]),
              "A stale row cannot perform another permission mutation or expose a grant action")
        accessWindow.close()

        let policyAccess=Fixture(try catalog(available:false,modifiable:false,fileAccess:true,privateAccess:true));policyAccess.start()
        let policyAccessWindow=BrowserNativeExtensionManagerWindow(model:policyAccess.model,sourceWindow:source,closed:{})
        defer{policyAccessWindow.close()};policyAccessWindow.surface()
        try await wait("policy removal buttons are present",diagnostics:{
            let row=policyAccess.model.catalog?.entries.first
            return "source=\(source.windowNumber) visible=\(source.isVisible) closed=\(policyAccess.model.isClosed) busy=\(policyAccess.model.busy) rows=\(policyAccess.model.catalog?.entries.count ?? -1) file=\(String(describing:row?.fileAccess)) private=\(String(describing:row?.incognito)) mayModify=\(String(describing:row?.mayModify)) \(treeSummary(in:policyAccessWindow.window))"
        }) {
            revocationButton(.fileAccess,in:policyAccessWindow.window) != nil &&
            revocationButton(.privateAccess,in:policyAccessWindow.window) != nil
        }
        guard let policyFileButton=revocationButton(.fileAccess,in:policyAccessWindow.window),
              let policyPrivateButton=revocationButton(.privateAccess,in:policyAccessWindow.window) else{throw CocoaError(.userCancelled)}
        let policyFileNativeEnabled=policyFileButton.isEnabled,policyPrivateNativeEnabled=policyPrivateButton.isEnabled
        let policyFileAXEnabled=policyFileButton.isAccessibilityEnabled(),policyPrivateAXEnabled=policyPrivateButton.isAccessibilityEnabled()
        let policyFilePressed=policyFileButton.accessibilityPerformPress(),policyPrivatePressed=policyPrivateButton.accessibilityPerformPress()
        policyAccess.model.revoke(.privateAccess,from:policyAccess.catalog.entries[0]);policyAccess.flush()
        print("TRACE: policy removal native=\(policyFileNativeEnabled)/\(policyPrivateNativeEnabled) AX=\(policyFileAXEnabled)/\(policyPrivateAXEnabled) pressed=\(policyFilePressed)/\(policyPrivatePressed) writes=\(policyAccess.mutations.count)")
        check(!policyFileNativeEnabled && !policyPrivateNativeEnabled && !policyFileAXEnabled && !policyPrivateAXEnabled &&
              !policyFilePressed && !policyPrivatePressed && policyAccess.mutations.isEmpty,
              "A policy-managed active grant is visible and cannot be removed through native accessibility or the application model")
        print("Native extension permission and options controls: \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
