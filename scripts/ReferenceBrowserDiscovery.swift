import AppKit
import ApplicationServices
import ScreenCaptureKit
import CryptoKit

private enum DiscoveryError: Error { case refused(String), timeout(String), capture, action(Int32) }
private struct FolderInput { let sheet:AXUIElement;let field:AXUIElement }
private struct ControlledFixture { let base:URL;let nonce:String;let urls:[String:URL];let rules:String }
private struct OriginalRow { let root:AXUIElement;let label:AXUIElement;let toggle:AXUIElement }
private struct OriginalPrompt {
    let root:AXUIElement
    let add:AXUIElement
    let cancel:AXUIElement
    let markers:[AXUIElement]
    let warnings:[String]
    let buttonFrame:CGRect
    let windowFrame:CGRect
    let point:CGPoint
}

@main struct ReferenceBrowserDiscovery {
    @MainActor static var application: NSRunningApplication?
    @MainActor static var evidence: URL!
    @MainActor static var checks: [String] = []
    @MainActor static var images: [[String: Any]] = []
    @MainActor static var extensionChecks:[String] = []
    @MainActor static var extensionImages:[[String:Any]] = []
    @MainActor static var extensionIdentity:[String:Any] = [:]
    @MainActor static var diagnosticImages: [[String:Any]] = []
    @MainActor static var snapshots: [[String: Any]] = []
    @MainActor static var actions: [[String: Any]] = []
    @MainActor static var originalFolder: URL!
    @MainActor private static var fixtureState:URL!
    @MainActor static var lastTraversalComplete = false
    @MainActor static var permissionTexts: [String] = []
    @MainActor static var lastPromptMatch: [String:Any] = [:]
    static func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var value = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty { value.update(data: data) }
        return value.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }
    static func text(_ element: AXUIElement, _ name: String) -> String { attribute(element, name) as? String ?? "" }
    @MainActor static func check(_ result: Bool, _ name: String) throws {
        guard result else { throw DiscoveryError.refused(name) }
        checks.append(name); print("PASS:", name)
    }
    @MainActor static func extensionCheck(_ result:Bool,_ name:String) throws {
        guard result else { throw DiscoveryError.refused(name) }
        extensionChecks.append(name);print("PASS extension:",name)
    }
    @MainActor static func pause(_ milliseconds: Int = 100) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
    @MainActor static func nodes(_ app: NSRunningApplication, roots: [AXUIElement]? = nil) -> [AXUIElement] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        var seeds = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        seeds += attribute(root, kAXChildrenAttribute) as? [AXUIElement] ?? []
        if let menu = attribute(root, kAXMenuBarAttribute), CFGetTypeID(menu) == AXUIElementGetTypeID() {
            seeds.append(unsafeBitCast(menu, to: AXUIElement.self))
        }
        var queue = (roots ?? seeds).map { ($0, 0) }
        var visited: [AXUIElement] = [], result: [AXUIElement] = []
        var depthTruncated = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !queue.isEmpty && result.count < 1500 && ContinuousClock.now < deadline {
            let (element, depth) = queue.removeFirst()
            if visited.contains(where: { CFEqual($0, element) }) { continue }
            visited.append(element)
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success, pid == app.processIdentifier else { continue }
            result.append(element)
            let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            if depth < 40 { queue += children.map { ($0, depth + 1) } }
            else if !children.isEmpty { depthTruncated = true }
        }
        lastTraversalComplete = queue.isEmpty && !depthTruncated
        return result
    }
    static func labels(_ element: AXUIElement) -> [String] {
        let secure = text(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
        return [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute].map {
            $0 == kAXValueAttribute && secure ? "[protected value omitted]" : String(text(element, $0).prefix(240))
        }
    }
    static func enabledEvidence(_ element: AXUIElement) -> [String: Any] {
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &raw)
        var result: [String: Any] = ["status": status.rawValue, "available": status == .success && raw != nil, "hasRawValue": raw != nil]
        if let raw {
            result["typeID"] = CFGetTypeID(raw)
            result["isBoolean"] = CFGetTypeID(raw) == CFBooleanGetTypeID()
            if CFGetTypeID(raw) == CFBooleanGetTypeID() { result["boolean"] = (raw as? Bool) as Any? ?? NSNull() }
        }
        return result
    }
    static func actionEvidence(_ element: AXUIElement) -> [String: Any] {
        var raw: CFArray?
        let status = AXUIElementCopyActionNames(element, &raw)
        return ["status": status.rawValue, "names": raw as? [String] ?? []]
    }
    static func frameEvidence(_ element: AXUIElement) -> [String: Any] {
        var point = CGPoint.zero, size = CGSize.zero
        guard let p = attribute(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size) else { return [:] }
        return ["x": Double(point.x), "y": Double(point.y), "width": Double(size.width), "height": Double(size.height)]
    }
    @MainActor static func snapshot(_ app: NSRunningApplication, _ name: String) throws {
        let tree: [[String: Any]] = nodes(app).map { element in
            var rawNames: CFArray?
            let namesStatus = AXUIElementCopyAttributeNames(element, &rawNames)
            return ["role": text(element, kAXRoleAttribute), "subrole": text(element, kAXSubroleAttribute),
                    "labels": labels(element), "enabled": enabledEvidence(element), "actions": actionEvidence(element),
                    "attributeNamesStatus": namesStatus.rawValue, "attributeNames": rawNames as? [String] ?? [],
                    "frame": frameEvidence(element), "url": urlText(element)]
        }
        try JSONSerialization.data(withJSONObject: tree, options: [.prettyPrinted, .sortedKeys])
            .write(to: evidence.appendingPathComponent(name + "-ax.json"), options: .atomic)
        snapshots.append(["name": name, "nodes": tree.count,
                          "active": app.isActive, "frontmostPID": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1])
    }
    @MainActor static func press(_ element: AXUIElement, app: NSRunningApplication, name: String, expectedURL: URL, expectedHash: String, sourceButton: Bool = false, contextWindow: AXUIElement? = nil) throws {
        var pid: pid_t = 0
        let beforeLabels = labels(element), beforeRole = text(element, kAXRoleAttribute)
        let enabled = enabledEvidence(element), supported = actionEvidence(element)
        let pressSupported = supported["status"] as? Int32 == AXError.success.rawValue &&
            (supported["names"] as? [String] ?? []).contains(kAXPressAction)
        let allowed = sourceButton && beforeRole == kAXButtonRole ?
            referenceCustomButtonMayPress(enabledStatus: enabled["status"] as? Int32 ?? Int32.min,
                                          enabledValue: enabled["boolean"] as? Bool, supportedPress: pressSupported, enabledValueAbsent: enabled["hasRawValue"] as? Bool == false) :
            enabled["status"] as? Int32 == AXError.success.rawValue && enabled["isBoolean"] as? Bool == true &&
            enabled["boolean"] as? Bool == true && pressSupported
        guard app.bundleURL?.standardizedFileURL == expectedURL.standardizedFileURL,
              app.bundleIdentifier == "com.ardia.browser", let executable = app.executableURL,
              (try hash(executable)) == expectedHash,
              app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              AXUIElementGetPid(element, &pid) == .success, pid == app.processIdentifier,
              allowed, contextWindow.map({ focusMatches(app,$0) }) ?? !sourceButton else {
            throw DiscoveryError.refused("fresh enabled supported owned action: " + name)
        }
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        actions.append(["name": name, "role": beforeRole, "labels": beforeLabels,
                        "enabled": enabled, "supported": supported, "result": result.rawValue, "pid": pid, "sourceButtonPolicy": sourceButton])
        guard result == .success else { throw DiscoveryError.action(result.rawValue) }
    }
    @MainActor static func capture(_ app: NSRunningApplication, _ name: String, target: AXUIElement? = nil, extensionImage:Bool = false) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw DiscoveryError.refused("preexisting screen access lost") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let expectedFrame = target.map(frameEvidence)
        let expectedTitle = target.map { text($0, kAXTitleAttribute) }
        if let target {
            var pid: pid_t = 0
            guard AXUIElementGetPid(target, &pid) == .success, pid == app.processIdentifier,
                  expectedFrame?.count == 4 else { throw DiscoveryError.refused("owned capture target") }
        }
        let candidates = content.windows.filter {
            $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 &&
            $0.frame.width >= 400 && $0.frame.height >= 300 && (target == nil || (
                $0.title == expectedTitle && abs($0.frame.minX - (expectedFrame?["x"] as? Double ?? .infinity)) <= 1 &&
                abs($0.frame.minY - (expectedFrame?["y"] as? Double ?? .infinity)) <= 1 &&
                abs($0.frame.width - (expectedFrame?["width"] as? Double ?? .infinity)) <= 1 &&
                abs($0.frame.height - (expectedFrame?["height"] as? Double ?? .infinity)) <= 1))
        }
        guard candidates.count == 1, let window = candidates.first else {
            throw DiscoveryError.timeout("owned reference window")
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width.rounded(.up)); configuration.height = Int(window.frame.height.rounded(.up))
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
        guard image.width == configuration.width && image.height == configuration.height,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw DiscoveryError.capture }
        let file = name + ".png"
        try png.write(to: evidence.appendingPathComponent(file), options: .atomic)
        let record:[String:Any] = ["file": file, "ownedProcessID": app.processIdentifier, "ownedWindowID": window.windowID,
                       "width": image.width, "height": image.height,
                       "sha256": SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined(),
                       "method": "SCScreenshotManager.desktopIndependentWindow", "permissionRequested": false]
        if extensionImage { extensionImages.append(record) } else { images.append(record) }
    }
    @MainActor static func captureDisposableDisplay(_ name:String) async {
        let env=ProcessInfo.processInfo.environment
        guard env["GITHUB_ACTIONS"] == "true",env["RUNNER_OS"] == "macOS",env["RUNNER_ENVIRONMENT"] == "github-hosted",CGPreflightScreenCaptureAccess() else {
            actions.append(["name":"CI display diagnostic unavailable","phase":name,"reason":"GitHub-hosted CI-only existing capture access required"]);return
        }
        do {
            let content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
            guard content.displays.count == 1,let display=content.displays.first,display.width>0,display.height>0,
                  display.width<=4096,display.height<=4096 else { throw DiscoveryError.refused("one bounded disposable display") }
            let configuration=SCStreamConfiguration()
            configuration.width=display.width;configuration.height=display.height;configuration.showsCursor=true
            let image=try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(display:display,excludingWindows:[]),configuration:configuration)
            guard image.width == display.width,image.height == display.height,
                  let png=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else { throw DiscoveryError.capture }
            let file="ci-physical-"+name+".png"
            try png.write(to:evidence.appendingPathComponent(file),options:.atomic)
            diagnosticImages.append(["file":file,"displayID":display.displayID,"width":image.width,"height":image.height,
                "sha256":SHA256.hash(data:png).map{String(format:"%02x",$0)}.joined(),"permissionRequested":false,
                "method":"SCScreenshotManager.display","scope":"Single disposable GitHub Actions Mac display; never host or personal desktop",
                "countsTowardBrowserAcceptance":false])
        } catch { actions.append(["name":"CI display diagnostic unavailable","phase":name,"error":String(describing:error)]) }
    }
    @MainActor static func ownedWindow(_ app: NSRunningApplication, title: String) throws -> AXUIElement {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let matches = windows.filter { text($0, kAXRoleAttribute) == kAXWindowRole && text($0, kAXTitleAttribute) == title }
        guard matches.count == 1 else { throw DiscoveryError.refused("unique owned window " + title) }
        return matches[0]
    }
    @MainActor static func windowTree(_ app: NSRunningApplication, _ window: AXUIElement) throws -> [AXUIElement] {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success, pid == app.processIdentifier else { throw DiscoveryError.refused("window PID") }
        let result = nodes(app, roots: [window])
        guard lastTraversalComplete else { throw DiscoveryError.refused("incomplete owned subtree") }
        return result
    }
    @MainActor static func focusMatches(_ app: NSRunningApplication, _ window: AXUIElement) -> Bool {
        guard app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              let focused = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        return CFEqual(focused, window)
    }
    @MainActor static func openMenu(_ app: NSRunningApplication, parent: String, item: String, url: URL, hash: String) async throws {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let menu = attribute(root, kAXMenuBarAttribute), CFGetTypeID(menu) == AXUIElementGetTypeID() else { throw DiscoveryError.refused("native menu bar") }
        let bar = unsafeBitCast(menu, to: AXUIElement.self)
        func parentItem() throws -> AXUIElement {
            let children = attribute(bar, kAXChildrenAttribute) as? [AXUIElement] ?? []
            let matches = children.filter { text($0, kAXRoleAttribute) == kAXMenuBarItemRole && text($0, kAXTitleAttribute) == parent }
            guard matches.count == 1 else { throw DiscoveryError.refused("unique native menu " + parent) }
            return matches[0]
        }
        try press(parentItem(), app: app, name: "menu-" + parent, expectedURL: url, expectedHash: hash)
        await pause(150)
        let branch = nodes(app, roots: [try parentItem()])
        guard lastTraversalComplete else { throw DiscoveryError.refused("incomplete native menu") }
        let items = branch.filter { text($0, kAXRoleAttribute) == kAXMenuItemRole && text($0, kAXTitleAttribute) == item }
        guard items.count == 1 else { throw DiscoveryError.refused("unique menu item " + item) }
        try press(items[0], app: app, name: item, expectedURL: url, expectedHash: hash)
    }
    @MainActor static func manager(_ app: NSRunningApplication, url: URL, hash: String) async throws -> AXUIElement {
        let readyDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        while ContinuousClock.now < readyDeadline {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            if app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
               let bar = attribute(root,kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
               (attribute(unsafeBitCast(bar,to:AXUIElement.self),kAXChildrenAttribute) as? [AXUIElement] ?? []).contains(where: { text($0,kAXTitleAttribute) == "Extensions" }) { break }
            await pause()
        }
        try await openMenu(app, parent: "Extensions", item: "Manage Extensions…", url: url, hash: hash)
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while ContinuousClock.now < deadline && !app.isTerminated {
            if let window = try? ownedWindow(app, title: "Settings"), let tree = try? windowTree(app, window),
               tree.contains(where: { labels($0).contains("Extensions") }),
               tree.contains(where: { text($0, kAXRoleAttribute) == kAXButtonRole && labels($0).contains("Open Web Store") }) {
                return window
            }
            await pause()
        }
        throw DiscoveryError.timeout("ordinary extension manager")
    }
    @MainActor static func liveCustomButton(_ app: NSRunningApplication, window: AXUIElement, title: String) throws -> AXUIElement {
        guard focusMatches(app, window) else { throw DiscoveryError.refused("focused owned Settings window") }
        let tree = try windowTree(app, window)
        let buttons = tree.filter { text($0, kAXRoleAttribute) == kAXButtonRole && labels($0).contains(title) }
        guard buttons.count == 1 else { throw DiscoveryError.refused("unique source button " + title) }
        return buttons[0]
    }
    @MainActor static func keyboard(_ key: CGKeyCode, flags: CGEventFlags = [], app: NSRunningApplication, url: URL, hash: String, window: AXUIElement, field: AXUIElement? = nil) throws {
        guard app.bundleURL?.standardizedFileURL == url.standardizedFileURL, app.bundleIdentifier == "com.ardia.browser",
              let executable = app.executableURL, (try self.hash(executable)) == hash,
              focusMatches(app,window), field.map({ focused in
                  guard let raw = attribute(AXUIElementCreateApplication(app.processIdentifier),kAXFocusedUIElementAttribute),CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
                  return CFEqual(raw,focused)
              }) ?? true,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { throw DiscoveryError.refused("owned keyboard context") }
        down.flags = flags; up.flags = flags
        guard CGPreflightPostEventAccess() else { throw DiscoveryError.refused("preexisting keyboard synthesis access") }
        down.post(tap:.cghidEventTap); up.post(tap:.cghidEventTap)
        actions.append(["name": "ordinary-keyboard", "keyCode": key, "flags": flags.rawValue, "pid": app.processIdentifier,
                        "method":"CGEvent.cghid.keyboard","postAccess":true])
    }
    @MainActor static func clickExtensionsMore(_ app:NSRunningApplication,window:AXUIElement,url:URL,hash:String) async throws {
        func resolve() throws -> AXUIElement {
            let tree = try windowTree(app,window)
            let headings = tree.filter { [kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute)) && labels($0).contains("Extensions") }
            guard headings.count == 1 else { throw DiscoveryError.refused("fresh Extensions heading for mouse") }
            let heading = frameEvidence(headings[0])
            let center = (heading["y"] as? Double ?? -.infinity)+(heading["height"] as? Double ?? 0)/2
            let matches = tree.filter { element in
                guard text(element,kAXRoleAttribute) == kAXButtonRole && labels(element).contains("More") else { return false }
                let f = frameEvidence(element)
                return abs((f["y"] as? Double ?? .infinity)+(f["height"] as? Double ?? 0)/2-center)<=12 &&
                    (f["x"] as? Double ?? -.infinity)>(heading["x"] as? Double ?? .infinity)
            }
            guard matches.count == 1 else { throw DiscoveryError.refused("fresh unique source More icon") }
            return matches[0]
        }
        func rect(_ element:AXUIElement) throws -> CGRect {
            let f = frameEvidence(element)
            guard let x=f["x"] as? Double,let y=f["y"] as? Double,let width=f["width"] as? Double,let height=f["height"] as? Double else { throw DiscoveryError.refused("mouse frame") }
            return CGRect(x:x,y:y,width:width,height:height)
        }
        let more = try resolve()
        let buttonFrame = try rect(more),windowFrame = try rect(window)
        guard let point = referenceOwnedButtonCenter(button:buttonFrame,window:windowFrame),
              let captured = images.last(where:{$0["file"] as? String == "extensions-before.png"}),
              let expectedWindowID = captured["ownedWindowID"] as? CGWindowID else { throw DiscoveryError.refused("captured owned More geometry") }
        var cgHit:[String:Any] = [:]
        var axHit:[String:Any] = [:]
        func hitOwnedWindow() -> Bool {
            guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else { return false }
            var candidates:[ReferenceWindowCandidate] = []
            var applicationNames:[UInt32:String] = [:]
            for info in windows {
                guard let alpha=info[kCGWindowAlpha as String] as? NSNumber,
                      let layer=info[kCGWindowLayer as String] as? NSNumber,
                      let b=info[kCGWindowBounds as String] as? [String:NSNumber],let x=b["X"],let y=b["Y"],let width=b["Width"],let height=b["Height"] else { continue }
                if let identifier=info[kCGWindowNumber as String] as? NSNumber {
                    applicationNames[identifier.uint32Value]=info[kCGWindowOwnerName as String] as? String ?? ""
                }
                candidates.append(ReferenceWindowCandidate(layer:layer.intValue,
                    pid:(info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? -1,
                    windowID:(info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0,
                    frame:CGRect(x:x.doubleValue,y:y.doubleValue,width:width.doubleValue,height:height.doubleValue),alpha:alpha.doubleValue))
            }
            let higher = candidates.filter { $0.layer > 0 && $0.alpha > 0 && $0.frame.contains(point) }
            cgHit=["higherLayersAtPoint":higher.prefix(8).map { value -> [String:Any] in ["pid":Int64(value.pid),"windowID":Int64(value.windowID),"layer":Int64(value.layer),"ownerApplication":applicationNames[value.windowID] ?? ""] },
                   "expectedWindowID":expectedWindowID,"expectedPID":app.processIdentifier]
            guard let selected=referenceNormalWindowAtPoint(candidates,point:point) else { return false }
            cgHit["normalPID"]=selected.pid;cgHit["normalWindowID"]=selected.windowID;cgHit["normalLayer"]=selected.layer
            cgHit["normalFrame"]=["x":Double(selected.frame.origin.x),"y":Double(selected.frame.origin.y),"width":Double(selected.frame.size.width),"height":Double(selected.frame.size.height)]
            return selected.pid == app.processIdentifier && selected.windowID == expectedWindowID
        }
        var hitEvidence:[[String:Any]] = []
        func hitOwnedControl(_ element:AXUIElement) -> Bool {
            var raw:AXUIElement?
            let copyStatus=AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&raw)
            axHit=["copyStatus":copyStatus.rawValue,"returned":raw != nil]
            guard copyStatus == .success,var current=raw else { return false }
            var lineage:[[String:Any]] = []
            for _ in 0..<16 {
                var pid:pid_t = 0
                let pidStatus=AXUIElementGetPid(current,&pid)
                axHit["lastPIDStatus"]=pidStatus.rawValue;axHit["lastPID"]=pid
                guard pidStatus == .success,pid == app.processIdentifier else { return false }
                lineage.append(["pid":pid,"role":text(current,kAXRoleAttribute),"labels":labels(current)])
                axHit["lineage"]=lineage
                if CFEqual(current,element) { hitEvidence=lineage;axHit["matchedMore"]=true;return true }
                if text(current,kAXRoleAttribute) == kAXWindowRole { return false }
                guard let parent=attribute(current,kAXParentAttribute),CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
                current=unsafeBitCast(parent,to:AXUIElement.self)
            }
            return false
        }
        func ready(_ element:AXUIElement) throws -> Bool {
            let state=enabledEvidence(element),supported=actionEvidence(element)
            let currentButton=try rect(element),currentWindow=try rect(window)
            let ownerHash=app.executableURL.flatMap { try? self.hash($0) }
            let windowHit=hitOwnedWindow(),controlHit=hitOwnedControl(element)
            let conditions:[String:Bool]=[
                "bundleURL":app.bundleURL?.standardizedFileURL == url.standardizedFileURL,
                "bundleID":app.bundleIdentifier == "com.ardia.browser",
                "ownerHash":ownerHash == hash,"focusedOwnedWindow":focusMatches(app,window),
                "rawEnabledAbsent":state["hasRawValue"] as? Bool == false,
                "permittedUnavailableStatus":[-25200,-25205].contains(state["status"] as? Int32 ?? Int32.min),
                "actionQuerySuccess":supported["status"] as? Int32 == AXError.success.rawValue,
                "actionsActuallyEmpty":(supported["names"] as? [String])?.isEmpty == true,
                "buttonFrameStable":currentButton == buttonFrame,"windowFrameStable":currentWindow == windowFrame,
                "topmostNormalWindowMatches":windowHit,"AXHitMatchesMore":controlHit]
            actions.append(["name":"More input readiness observation","pid":app.processIdentifier,"point":["x":point.x,"y":point.y],
                            "conditions":conditions,"CGHit":cgHit,"AXHit":axHit,"AXWindowFrame":frameEvidence(window),"enabled":state,"supported":supported])
            return conditions.values.allSatisfy({$0})
        }
        await captureDisposableDisplay("before-input")
        guard try ready(more),let move=CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:point,mouseButton:.left),
              let down=referenceSingleClickEvent(type:.leftMouseDown,point:point),
              let up=referenceSingleClickEvent(type:.leftMouseUp,point:point) else { throw DiscoveryError.refused("owned More mouse readiness") }
        func eventMetadata(_ event:CGEvent?) -> Any {
            guard let event else { return NSNull() }
            return ["type":event.type.rawValue,"clickState":event.getIntegerValueField(.mouseEventClickState),
                    "flags":event.flags.rawValue,"timestamp":event.timestamp,"sourceStateID":event.getIntegerValueField(.eventSourceStateID),
                    "position":["x":Double(event.location.x),"y":Double(event.location.y)]] as [String:Any]
        }
        func inputState() -> [String:Any] {
            let current=CGEvent(source:nil)
            return ["postAccess":CGPreflightPostEventAccess(),"AXTrusted":AXIsProcessTrusted(),
                    "cursor":current.map{["x":Double($0.location.x),"y":Double($0.location.y)]} as Any? ?? NSNull(),
                    "leftButtonCombinedState":CGEventSource.buttonState(.combinedSessionState,button:.left)]
        }
        let beforeInput=inputState()
        let defaultDown=CGEvent(mouseEventSource:nil,mouseType:.leftMouseDown,mouseCursorPosition:point,mouseButton:.left)
        let defaultUp=CGEvent(mouseEventSource:nil,mouseType:.leftMouseUp,mouseCursorPosition:point,mouseButton:.left)
        actions.append(["name":"More event preflight","state":beforeInput,"constructedDefaultDown":eventMetadata(defaultDown),
                        "constructedDefaultUp":eventMetadata(defaultUp),"actualDown":eventMetadata(down),"actualUp":eventMetadata(up)])
        guard beforeInput["postAccess"] as? Bool == true else { throw DiscoveryError.refused("preexisting event synthesis access") }
        move.post(tap:.cghidEventTap);await pause(60)
        let afterMoveInput=inputState()
        actions.append(["name":"More after mouse move observation","state":afterMoveInput])
        guard afterMoveInput["postAccess"] as? Bool == true else { throw DiscoveryError.refused("event synthesis access lost after move") }
        let fresh=try resolve()
        guard CFEqual(more,fresh),try ready(fresh) else { throw DiscoveryError.refused("More changed before mouse click") }
        let beforeClickInput=inputState()
        actions.append(["name":"More before click posting","state":beforeClickInput])
        guard beforeClickInput["postAccess"] as? Bool == true else { throw DiscoveryError.refused("event synthesis access lost before click") }
        down.post(tap:.cghidEventTap);up.post(tap:.cghidEventTap)
        actions.append(["name":"More immediately after click posting","state":inputState(),"actualDown":eventMetadata(down),"actualUp":eventMetadata(up)])
        actions.append(["name":"Extensions More ordinary mouse","method":"CGEvent.cghid.leftMouse","pid":app.processIdentifier,
                        "windowID":expectedWindowID,"point":["x":point.x,"y":point.y],"frame":frameEvidence(fresh),
                        "enabled":enabledEvidence(fresh),"supported":actionEvidence(fresh),"sent":true,
                        "windowUnderPointVerified":true,"controlUnderPointVerified":true,"hitLineage":hitEvidence,"supportedAXPressClaimed":false])
        await captureDisposableDisplay("after-input")
    }
    @MainActor static func observePopupFocus(_ app:NSRunningApplication,window:AXUIElement,more:AXUIElement,url:URL,hash:String) {
        let env=ProcessInfo.processInfo.environment
        var windowPID:pid_t=0
        guard env["GITHUB_ACTIONS"] == "true",env["RUNNER_OS"] == "macOS",env["RUNNER_ENVIRONMENT"] == "github-hosted",
              app.isActive,NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              app.bundleURL?.standardizedFileURL == url.standardizedFileURL,
              let executable=app.executableURL,(try? self.hash(executable)) == hash,
              AXUIElementGetPid(window,&windowPID) == .success,windowPID == app.processIdentifier,
              text(window,kAXTitleAttribute) == "Settings" else {
            actions.append(["name":"Popup focus diagnostic unavailable","reason":"disposable runner and fresh active owner required"]);return
        }
        let deadline=ContinuousClock.now.advanced(by:.seconds(8))
        func lineage(_ seed:AXUIElement) -> [[String:Any]] {
            var current:AXUIElement?=seed,seen:[AXUIElement]=[],result:[[String:Any]]=[]
            while let element=current,seen.count<8,ContinuousClock.now<deadline {
                if seen.contains(where:{CFEqual($0,element)}) { break }
                seen.append(element);AXUIElementSetMessagingTimeout(element,0.15)
                var pid:pid_t=0
                let pidStatus=AXUIElementGetPid(element,&pid)
                var row:[String:Any]=["pid":pid,"pidStatus":pidStatus.rawValue,"role":text(element,kAXRoleAttribute),
                    "labels":labels(element),"frame":frameEvidence(element),"enabled":enabledEvidence(element),"supported":actionEvidence(element)]
                if let owner=NSRunningApplication(processIdentifier:pid) { row["bundleID"]=owner.bundleIdentifier ?? "" }
                result.append(row)
                guard let parent=attribute(element,kAXParentAttribute),CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                current=unsafeBitCast(parent,to:AXUIElement.self)
            }
            return result
        }
        let root=AXUIElementCreateApplication(app.processIdentifier),system=AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(root,0.15)
        guard AXUIElementSetMessagingTimeout(system,0.15) == .success else {
            actions.append(["name":"Popup focus diagnostic unavailable","reason":"bounded system messaging timeout unavailable"]);return
        }
        // A system-wide object's timeout applies globally to this process.
        // Restore the unchanged default before any install action can resume.
        defer {
            let reset=AXUIElementSetMessagingTimeout(system,0)
            actions.append(["name":"Popup diagnostic global timeout reset","status":reset.rawValue])
        }
        var focused:[[String:Any]]=[]
        for (scope,element) in [("application",root),("system",system)] where ContinuousClock.now<deadline {
            var raw:CFTypeRef?
            let status=AXUIElementCopyAttributeValue(element,kAXFocusedUIElementAttribute as CFString,&raw)
            var row:[String:Any]=["scope":scope,"status":status.rawValue,"returned":raw != nil]
            if let raw,CFGetTypeID(raw) == AXUIElementGetTypeID() { row["lineage"]=lineage(unsafeBitCast(raw,to:AXUIElement.self)) }
            focused.append(row)
        }
        let frame=frameEvidence(more)
        var samples:[[String:Any]]=[]
        if let x=frame["x"] as? Double,let y=frame["y"] as? Double,
           let width=frame["width"] as? Double,let height=frame["height"] as? Double,
           [x,y,width,height].allSatisfy({$0.isFinite}),width>0,height>0 {
            // Read-only probes derived from the authenticated 1024x768 display.
            // These points never become action targets or acceptance evidence.
            let points=[CGPoint(x:x+width/2,y:y+height/2),CGPoint(x:x+width/2+32,y:y+height/2+12),CGPoint(x:x+width/2+32,y:y+height/2+36)]
            let windows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
            for point in points where ContinuousClock.now<deadline {
                var hit:AXUIElement?
                let status=AXUIElementCopyElementAtPosition(system,Float(point.x),Float(point.y),&hit)
                var row:[String:Any]=["point":["x":point.x,"y":point.y],"status":status.rawValue,"returned":hit != nil]
                if let hit { row["lineage"]=lineage(hit) }
                row["intersectingWindows"]=Array(windows.filter { info in
                    guard let raw=info[kCGWindowBounds as String] as? NSDictionary,let rect=CGRect(dictionaryRepresentation:raw) else { return false }
                    return rect.contains(point)
                }.prefix(8)).map { info in
                    Dictionary(uniqueKeysWithValues:[kCGWindowOwnerPID,kCGWindowNumber,kCGWindowLayer,kCGWindowBounds,kCGWindowOwnerName].compactMap { key in
                        info[key as String].map { (key as String,$0) }
                    })
                }
                samples.append(row)
            }
        }
        actions.append(["name":"Popup focus and point diagnostic","focused":focused,"samples":samples,
            "timeBudgetExpired":ContinuousClock.now>=deadline,"scope":"Read-only disposable GitHub-hosted display metadata; not action ownership or browser acceptance"])
    }
    @MainActor static func popupMenu(_ app: NSRunningApplication,at point:CGPoint? = nil) -> AXUIElement? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var candidates = (attribute(root,kAXChildrenAttribute) as? [AXUIElement] ?? []).filter { text($0,kAXRoleAttribute) == kAXMenuRole }
        if let raw = attribute(root,kAXFocusedUIElementAttribute),CFGetTypeID(raw) == AXUIElementGetTypeID() {
            var current = unsafeBitCast(raw,to:AXUIElement.self)
            var menu:AXUIElement?, hasBar = false
            for _ in 0..<12 {
                let role = text(current,kAXRoleAttribute)
                if role == kAXMenuRole && menu == nil { menu = current }
                if [kAXMenuBarRole,kAXMenuBarItemRole].contains(role) { hasBar = true;break }
                guard let parent = attribute(current,kAXParentAttribute),CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                current = unsafeBitCast(parent,to:AXUIElement.self)
            }
            if let menu, !hasBar, !candidates.contains(where: { CFEqual($0,menu) }) { candidates.append(menu) }
        }
        if let point,app.isActive,NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
            var hit:AXUIElement?
            if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,let hit {
                var current:AXUIElement?=hit,chain:[AXUIElement]=[],records:[ReferencePopupAncestor]=[]
                let deadline=ContinuousClock.now.advanced(by:.seconds(2))
                while let element=current,chain.count<8,ContinuousClock.now<deadline {
                    if chain.contains(where:{CFEqual($0,element)}) { break }
                    guard AXUIElementSetMessagingTimeout(element,0.15) == .success else { break }
                    defer { AXUIElementSetMessagingTimeout(element,0) }
                    var pid:pid_t=0
                    guard AXUIElementGetPid(element,&pid) == .success,pid == app.processIdentifier else { break }
                    let role=text(element,kAXRoleAttribute),f=frameEvidence(element)
                    let frame=CGRect(x:f["x"] as? Double ?? .nan,y:f["y"] as? Double ?? .nan,
                                     width:f["width"] as? Double ?? .nan,height:f["height"] as? Double ?? .nan)
                    chain.append(element);records.append(ReferencePopupAncestor(role:role,pid:pid,frame:frame))
                    if role == kAXApplicationRole { break }
                    guard let raw=attribute(element,kAXParentAttribute),CFGetTypeID(raw) == AXUIElementGetTypeID() else { break }
                    current=unsafeBitCast(raw,to:AXUIElement.self)
                }
                if let index=referenceOwnedPopupMenuIndex(records,expectedPID:app.processIdentifier,point:point),
                   !candidates.contains(where:{CFEqual($0,chain[index])}) { candidates.append(chain[index]) }
            }
        }
        candidates = candidates.filter { menu in
            var pid:pid_t = 0;let frame = frameEvidence(menu)
            return AXUIElementGetPid(menu,&pid) == .success && pid == app.processIdentifier &&
                (frame["width"] as? Double ?? 0)>0 && (frame["height"] as? Double ?? 0)>0
        }
        return candidates.count == 1 ? candidates[0] : nil
    }
    @MainActor static func observePickerFocus(_ app:NSRunningApplication,panel:AXUIElement,url:URL,hash:String) {
        let env=ProcessInfo.processInfo.environment
        var panelPID:pid_t=0
        guard env["GITHUB_ACTIONS"] == "true",env["RUNNER_OS"] == "macOS",env["RUNNER_ENVIRONMENT"] == "github-hosted",
              app.isActive,NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              app.bundleURL?.standardizedFileURL == url.standardizedFileURL,
              let executable=app.executableURL,(try? self.hash(executable)) == hash,
              AXUIElementGetPid(panel,&panelPID) == .success,panelPID == app.processIdentifier else {
            actions.append(["name":"Picker focus diagnostic unavailable","reason":"fresh active reference owner required"]);return
        }
        let deadline=ContinuousClock.now.advanced(by:.seconds(8))
        // Each IPC query checks the common deadline and owns its timeout scope.
        // No global timeout or later action object's setting survives a query.
        func bounded<T>(_ element:AXUIElement,_ body:()->T) -> T? {
            var pid:pid_t=0
            guard ContinuousClock.now<deadline,AXUIElementGetPid(element,&pid) == .success,pid == app.processIdentifier,
                  AXUIElementSetMessagingTimeout(element,0.15) == .success else { return nil }
            defer { AXUIElementSetMessagingTimeout(element,0) }
            return body()
        }
        func query(_ element:AXUIElement,_ name:String) -> (Int32,CFTypeRef?)? {
            bounded(element) {
                var raw:CFTypeRef?
                let status=AXUIElementCopyAttributeValue(element,name as CFString,&raw)
                return (status.rawValue,raw)
            }
        }
        func value(_ element:AXUIElement,_ name:String) -> CFTypeRef? {
            guard let result=query(element,name),result.0 == AXError.success.rawValue else { return nil }
            return result.1
        }
        func string(_ element:AXUIElement,_ name:String) -> String { String((value(element,name) as? String ?? "").prefix(240)) }
        func describe(_ element:AXUIElement) -> [String:Any]? {
            guard ContinuousClock.now<deadline else { return nil }
            let role=string(element,kAXRoleAttribute)
            guard !role.isEmpty else { return nil }
            let subrole=string(element,kAXSubroleAttribute)
            var names=[kAXTitleAttribute,kAXDescriptionAttribute,kAXHelpAttribute]
            if [kAXStaticTextRole,kAXTextAreaRole].contains(role),subrole != kAXSecureTextFieldSubrole { names.append(kAXValueAttribute) }
            let labels=names.map { string(element,$0) }
            let focus=query(element,kAXFocusedAttribute)
            var result:[String:Any]=["pid":app.processIdentifier,"role":role,"labels":labels,"sameAsPanel":CFEqual(element,panel),
                "focusedStatus":focus?.0 as Any? ?? NSNull(),"focused":NSNull()]
            if let raw=focus?.1 {
                result["focusedTypeID"]=CFGetTypeID(raw)
                if CFGetTypeID(raw) == CFBooleanGetTypeID() { result["focused"]=raw as? Bool as Any? ?? NSNull() }
            }
            if let p=value(element,kAXPositionAttribute),let size=value(element,kAXSizeAttribute),
               CFGetTypeID(p) == AXValueGetTypeID(),CFGetTypeID(size) == AXValueGetTypeID() {
                var point=CGPoint.zero,dimensions=CGSize.zero
                if AXValueGetValue(unsafeBitCast(p,to:AXValue.self),.cgPoint,&point),
                   AXValueGetValue(unsafeBitCast(size,to:AXValue.self),.cgSize,&dimensions),
                   [point.x,point.y,dimensions.width,dimensions.height].allSatisfy({$0.isFinite}) {
                    result["frame"]=["x":point.x,"y":point.y,"width":dimensions.width,"height":dimensions.height]
                }
            }
            if let set=bounded(element, { () -> (Int32,Bool) in
                var settable=DarwinBoolean(false)
                let status=AXUIElementIsAttributeSettable(element,kAXValueAttribute as CFString,&settable)
                return (status.rawValue,settable.boolValue)
            }) { result["valueSettableStatus"]=set.0;result["valueSettable"]=set.1 }
            if let raw=value(element,kAXWindowAttribute),CFGetTypeID(raw) == AXUIElementGetTypeID() { result["AXWindowIsPanel"]=CFEqual(raw,panel) }
            return result
        }
        let panelRow=describe(panel)
        let root=AXUIElementCreateApplication(app.processIdentifier)
        var focused:[[String:Any]]=[]
        for name in [kAXFocusedWindowAttribute,kAXFocusedUIElementAttribute] where ContinuousClock.now<deadline {
            let result=query(root,name)
            var entry:[String:Any]=["attribute":name,"status":result?.0 as Any? ?? NSNull(),"returned":result?.1 != nil]
            if let raw=result?.1,CFGetTypeID(raw) == AXUIElementGetTypeID() {
                var current:AXUIElement?=unsafeBitCast(raw,to:AXUIElement.self),seen:[AXUIElement]=[],chain:[[String:Any]]=[]
                while let element=current,seen.count<8,ContinuousClock.now<deadline {
                    if seen.contains(where:{CFEqual($0,element)}) { break }
                    guard let row=describe(element) else { break }
                    seen.append(element);chain.append(row)
                    guard let parent=value(element,kAXParentAttribute),CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                    current=unsafeBitCast(parent,to:AXUIElement.self)
                }
                entry["lineage"]=chain
            }
            focused.append(entry)
        }
        var sheets:[[String:Any]]=[],queue:[(AXUIElement,Int?,Int)]=[(panel,nil,0)],visited:[AXUIElement]=[]
        var truncated=false
        while !queue.isEmpty,visited.count<96,ContinuousClock.now<deadline {
            let (element,inSheet,depth)=queue.removeFirst()
            if visited.contains(where:{CFEqual($0,element)}) { continue }
            visited.append(element)
            let role=string(element,kAXRoleAttribute)
            var index=inSheet
            if role == kAXSheetRole,sheets.count<2 {
                index=sheets.count
                sheets.append(["sheet":describe(element) as Any? ?? NSNull(),"titles":[String](),"fields":[[String:Any]]()])
            }
            if let index,[kAXStaticTextRole,kAXTextAreaRole].contains(role) {
                var titles=sheets[index]["titles"] as? [String] ?? []
                if titles.count<8 { titles.append(string(element,kAXValueAttribute));sheets[index]["titles"]=titles }
            }
            if let index,[kAXTextFieldRole,kAXComboBoxRole].contains(role) {
                var fields=sheets[index]["fields"] as? [[String:Any]] ?? []
                if fields.count<8,let row=describe(element) { fields.append(row);sheets[index]["fields"]=fields }
            }
            let childRead=bounded(element) { () -> (AXError,[AXUIElement]?) in
                var raw:CFArray?
                let status=AXUIElementCopyAttributeValues(element,kAXChildrenAttribute as CFString,0,33,&raw)
                return (status,raw as? [AXUIElement])
            }
            guard let childRead else { truncated=true;continue }
            let children:[AXUIElement]
            if childRead.0 == .success,let returned=childRead.1 { children=returned }
            else if childRead.0 == .attributeUnsupported || childRead.0 == .noValue { children=[] }
            else { truncated=true;continue }
            if depth<12 {
                let room=max(0,128-queue.count)
                queue += children.prefix(min(32,room)).map { ($0,index,depth+1) }
                if children.count>min(32,room) { truncated=true }
            } else if !children.isEmpty { truncated=true }
        }
        actions.append(["name":"Picker field focus diagnostic","panel":panelRow as Any? ?? NSNull(),"focused":focused,"sheetsInPanelSubtree":sheets,
            "panelTraversalComplete":queue.isEmpty && !truncated && ContinuousClock.now<deadline,"visited":visited.count,"timeBudgetExpired":ContinuousClock.now>=deadline,
            "scope":"Read-only owned reference panel metadata; no field values, actions or acceptance waiver"])
    }
    @MainActor static func folderFocusWindow(_ app:NSRunningApplication,panel:AXUIElement,sheet:AXUIElement) -> AXUIElement? {
        var panelPID:pid_t=0,sheetPID:pid_t=0
        guard app.isActive,NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              AXUIElementGetPid(panel,&panelPID) == .success,panelPID == app.processIdentifier,
              AXUIElementGetPid(sheet,&sheetPID) == .success,sheetPID == app.processIdentifier,
              text(panel,kAXRoleAttribute) == kAXWindowRole,
              let parent=attribute(sheet,kAXParentAttribute),CFGetTypeID(parent) == AXUIElementGetTypeID(),
              let owner=attribute(sheet,kAXWindowAttribute),CFGetTypeID(owner) == AXUIElementGetTypeID(),
              let raw=attribute(AXUIElementCreateApplication(app.processIdentifier),kAXFocusedWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let focused=unsafeBitCast(raw,to:AXUIElement.self)
        let kind:ReferenceFolderFocusedWindow=CFEqual(focused,panel) ? .panel : CFEqual(focused,sheet) ? .sheet : .other
        guard referenceOwnedFolderFocus(expectedPID:app.processIdentifier,panelPID:panelPID,sheetPID:sheetPID,
            sheetRole:text(sheet,kAXRoleAttribute),parentIsPanel:CFEqual(parent,panel),windowIsPanel:CFEqual(owner,panel),focused:kind) else { return nil }
        return focused
    }
    @MainActor private static func validateFolderInput(_ app:NSRunningApplication,panel:AXUIElement,input:FolderInput) throws -> AXUIElement {
        guard let window=folderFocusWindow(app,panel:panel,sheet:input.sheet) else { throw DiscoveryError.refused("owned attached folder sheet focus") }
        var fieldPID:pid_t=0,focusedValue:CFTypeRef?
        guard AXUIElementGetPid(input.field,&fieldPID) == .success,fieldPID == app.processIdentifier else { throw DiscoveryError.refused("owned native folder field") }
        let focusStatus=AXUIElementCopyAttributeValue(input.field,kAXFocusedAttribute as CFString,&focusedValue)
        guard [kAXTextFieldRole,kAXComboBoxRole].contains(text(input.field,kAXRoleAttribute)),
              let raw=attribute(AXUIElementCreateApplication(app.processIdentifier),kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID(),CFEqual(raw,input.field),focusStatus == .success,
              let focusedValue,CFGetTypeID(focusedValue) == CFBooleanGetTypeID(),focusedValue as? Bool == true else {
            throw DiscoveryError.refused("same focused native folder input")
        }
        let branch=nodes(app,roots:[input.sheet])
        guard lastTraversalComplete,branch.contains(where:{CFEqual($0,input.field)}) else { throw DiscoveryError.refused("folder field retained in owned sheet") }
        return window
    }
    @MainActor private static func goToFolderInput(_ app: NSRunningApplication, panel: AXUIElement) throws -> FolderInput {
        let sheets = try windowTree(app,panel).filter { element in
            guard text(element,kAXRoleAttribute) == kAXSheetRole else { return false }
            let branch = nodes(app,roots:[element])
            return lastTraversalComplete && branch.contains { labels($0).contains { ["Go to the folder:","Go to Folder"].contains($0) } }
        }
        guard sheets.count == 1,let raw = attribute(AXUIElementCreateApplication(app.processIdentifier),kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { throw DiscoveryError.refused("owned GoToFolder sheet/focus") }
        let field = unsafeBitCast(raw,to:AXUIElement.self)
        let input=FolderInput(sheet:sheets[0],field:field)
        _=try validateFolderInput(app,panel:panel,input:input)
        return input
    }
    @MainActor static func picker(_ app: NSRunningApplication) -> AXUIElement? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let matches = windows.filter { window in
            guard let tree = try? windowTree(app, window) else { return false }
            return tree.contains { labels($0).contains("Choose an extension folder (with a manifest.json)") } &&
                tree.contains { text($0, kAXRoleAttribute) == kAXButtonRole && labels($0).contains("Select") }
        }
        return matches.count == 1 ? matches[0] : nil
    }
    @MainActor private static func uiRect(_ element:AXUIElement) -> CGRect? {
        let f=frameEvidence(element)
        guard let x=f["x"] as? Double,let y=f["y"] as? Double,let w=f["width"] as? Double,let h=f["height"] as? Double,
              [x,y,w,h].allSatisfy({$0.isFinite}),w>0,h>0 else { return nil }
        return CGRect(x:x,y:y,width:w,height:h)
    }
    @MainActor private static func readOriginalPrompt(_ app:NSRunningApplication,root:AXUIElement,window:AXUIElement,tree:[AXUIElement]) -> OriginalPrompt? {
        let texts=tree.filter { [kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute)) }
        func unique(_ value:String) -> AXUIElement? {
            let matches=texts.filter { labels($0).contains(value) }
            return matches.count == 1 ? matches[0] : nil
        }
        let buttons=tree.filter { text($0,kAXRoleAttribute) == kAXButtonRole }
        let adds=buttons.filter { labels($0).contains("Add Extension") },cancels=buttons.filter { labels($0).contains("Cancel") }
        guard adds.count == 1,cancels.count == 1,
              let title=unique("Add “uBlock Origin”?"),let heading=unique("It can:"),let path=unique("Loaded from "+originalFolder.path),
              let windowFrame=uiRect(window),let buttonFrame=uiRect(adds[0]),let cancelFrame=uiRect(cancels[0]),
              let point=referenceOriginalAddPoint(button:buttonFrame,window:windowFrame),windowFrame.contains(cancelFrame) else {
            lastPromptMatch=["reason":"unique prompt markers or visible controls absent","adds":adds.count,"cancels":cancels.count];return nil
        }
        let expected=Set(["Read and change all your data on all websites","Change your privacy-related settings"])
        var warningViews:[(AXUIElement,[String])]=[]
        for candidate in tree where text(candidate,kAXRoleAttribute) == kAXScrollAreaRole {
            guard let frame=uiRect(candidate),frame.height<=200,frame.width>=200,windowFrame.contains(frame) else { continue }
            let branch=nodes(app,roots:[candidate]);guard lastTraversalComplete,branch.count<=100 else { continue }
            let values=branch.filter { [kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute)) }
                .map { text($0,kAXValueAttribute) }.filter { !$0.isEmpty && $0 != "•" }
            if values.count == 2,Set(values) == expected { warningViews.append((candidate,values)) }
        }
        guard warningViews.count == 1 else { lastPromptMatch=["reason":"exact visible warning scroll area absent or ambiguous","warningViews":warningViews.count];return nil }
        let markers=[title,heading,path,warningViews[0].0]
        guard markers.allSatisfy({ element in uiRect(element).map(windowFrame.contains) ?? false }) else {
            lastPromptMatch=["reason":"prompt marker outside owned window"];return nil
        }
        permissionTexts=[text(title,kAXValueAttribute),text(heading,kAXValueAttribute)]+warningViews[0].1+[text(path,kAXValueAttribute)]
        return OriginalPrompt(root:root,add:adds[0],cancel:cancels[0],markers:markers,warnings:warningViews[0].1,buttonFrame:buttonFrame,windowFrame:windowFrame,point:point)
    }
    @MainActor private static func originalPrompt(_ app:NSRunningApplication,window:AXUIElement) throws -> OriginalPrompt? {
        let tree=try windowTree(app,window)
        let adds=tree.filter { text($0,kAXRoleAttribute) == kAXButtonRole && labels($0).contains("Add Extension") }
        lastPromptMatch=["reason":"Add control count","addControls":adds.count,"windowNodes":tree.count]
        guard adds.count<=1 else { throw DiscoveryError.refused("ambiguous Add Extension dialog") }
        guard adds.count == 1 else { return nil }
        var current=adds[0]
        for _ in 0..<12 {
            guard let raw=attribute(current,kAXParentAttribute),CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            current=unsafeBitCast(raw,to:AXUIElement.self)
            var pid:pid_t=0
            guard AXUIElementGetPid(current,&pid) == .success,pid == app.processIdentifier else { return nil }
            let role=text(current,kAXRoleAttribute)
            if role == kAXWindowRole && !CFEqual(current,window) { return nil }
            let branch=nodes(app,roots:[current]),complete=lastTraversalComplete
            if referenceOriginalPromptAncestor(role:role,pid:pid,expectedPID:app.processIdentifier,isExpectedWindow:CFEqual(current,window),descendants:branch.count,complete:complete),
               let prompt=readOriginalPrompt(app,root:current,window:window,tree:branch) {
                lastPromptMatch=["reason":"matched exact original prompt","role":role,"descendants":branch.count];return prompt
            }
            if role == kAXWindowRole {
                if branch.count>250 || !complete { lastPromptMatch=["reason":"window prompt exceeds complete bounded scope","descendants":branch.count,"complete":complete] }
                return nil
            }
        }
        return nil
    }
    @MainActor private static func sameOriginalPrompt(_ a:OriginalPrompt,_ b:OriginalPrompt) -> Bool {
        CFEqual(a.root,b.root) && CFEqual(a.add,b.add) && CFEqual(a.cancel,b.cancel) && a.markers.count == b.markers.count &&
            zip(a.markers,b.markers).allSatisfy({CFEqual($0.0,$0.1)}) && a.warnings == b.warnings &&
            a.buttonFrame == b.buttonFrame && a.windowFrame == b.windowFrame && a.point == b.point
    }
    @MainActor private static func clickOriginalAdd(_ app:NSRunningApplication,window:AXUIElement,expected:OriginalPrompt,url:URL,hash:String) async throws {
        func resolve() throws -> OriginalPrompt {
            guard app.bundleURL?.standardizedFileURL == url.standardizedFileURL,app.bundleIdentifier == "com.ardia.browser",
                  let executable=app.executableURL,(try self.hash(executable)) == hash,focusMatches(app,window),
                  let prompt=try originalPrompt(app,window:window),sameOriginalPrompt(expected,prompt) else { throw DiscoveryError.refused("fresh original confirmation ownership") }
            for button in [prompt.add,prompt.cancel] {
                let enabled=enabledEvidence(button)
                guard enabled["status"] as? Int32 == 0,enabled["isBoolean"] as? Bool == true,enabled["boolean"] as? Bool == true else { throw DiscoveryError.refused("explicit enabled original prompt controls") }
            }
            return prompt
        }
        let first=try resolve(),supported=actionEvidence(first.add)
        guard supported["status"] as? Int32 == 0,let names=supported["names"] as? [String] else { throw DiscoveryError.refused("original Add actions unavailable") }
        if names.contains(kAXPressAction) {
            try press(first.add,app:app,name:"Add original uBlock Extension",expectedURL:url,expectedHash:hash,contextWindow:window);return
        }
        guard names.isEmpty,let capture=images.last(where:{$0["file"] as? String == "original-permissions.png"}),
              let windowID=capture["ownedWindowID"] as? CGWindowID else { throw DiscoveryError.refused("source-backed original Add without AXPress") }
        let point=first.point
        func pointOwned(_ button:AXUIElement) -> Bool {
            let infos=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
            let candidates=infos.compactMap { info -> ReferenceWindowCandidate? in
                guard let bounds=info[kCGWindowBounds as String] as? NSDictionary,let frame=CGRect(dictionaryRepresentation:bounds),
                      let pid=info[kCGWindowOwnerPID as String] as? NSNumber,let identifier=info[kCGWindowNumber as String] as? NSNumber,
                      let layer=info[kCGWindowLayer as String] as? NSNumber,let alpha=info[kCGWindowAlpha as String] as? NSNumber else { return nil }
                return ReferenceWindowCandidate(layer:layer.intValue,pid:pid.int32Value,windowID:identifier.uint32Value,frame:frame,alpha:alpha.doubleValue)
            }
            guard let top=referenceNormalWindowAtPoint(candidates,point:point),top.pid == app.processIdentifier,top.windowID == windowID else { return false }
            var hit:AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,var current=hit else { return false }
            var seen:[AXUIElement]=[],roles:[String]=[]
            for _ in 0..<8 {
                var pid:pid_t=0
                guard !seen.contains(where:{CFEqual($0,current)}),AXUIElementGetPid(current,&pid) == .success,pid == app.processIdentifier else { break }
                seen.append(current);roles.append(text(current,kAXRoleAttribute))
                if CFEqual(current,button) { actions.append(["name":"Original Add point ownership","matched":true,"roles":roles]);return true }
                guard let raw=attribute(current,kAXParentAttribute),CFGetTypeID(raw) == AXUIElementGetTypeID() else { break }
                current=unsafeBitCast(raw,to:AXUIElement.self)
            }
            actions.append(["name":"Original Add point ownership","matched":false,"roles":roles]);return false
        }
        guard pointOwned(first.add),CGPreflightPostEventAccess(),
              let move=CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:point,mouseButton:.left),
              let down=referenceSingleClickEvent(type:.leftMouseDown,point:point),let up=referenceSingleClickEvent(type:.leftMouseUp,point:point) else { throw DiscoveryError.refused("owned original Add mouse readiness") }
        move.post(tap:.cghidEventTap);await pause(60)
        let fresh=try resolve(),freshActions=actionEvidence(fresh.add)
        guard sameOriginalPrompt(first,fresh),freshActions["status"] as? Int32 == 0,(freshActions["names"] as? [String])?.isEmpty == true,
              pointOwned(fresh.add),CGPreflightPostEventAccess() else { throw DiscoveryError.refused("original confirmation changed before click") }
        down.post(tap:.cghidEventTap);up.post(tap:.cghidEventTap)
        actions.append(["name":"Add original uBlock Extension","method":"CGEvent.cghid.leftMouse","pid":app.processIdentifier,
            "windowID":windowID,"point":["x":point.x,"y":point.y],"sent":true,"supportedAXPressClaimed":false,"permissionWarnings":fresh.warnings])
    }
    @MainActor private static func originalRow(_ app: NSRunningApplication, window: AXUIElement) throws -> OriginalRow? {
        let tree = try windowTree(app,window)
        var rows:[OriginalRow] = []
        for label in tree where [kAXTextAreaRole,kAXStaticTextRole].contains(text(label,kAXRoleAttribute)) && labels(label).contains(where:{$0.contains("uBlock Origin")}) {
            var current = label
            for _ in 0..<10 {
                let part = nodes(app,roots:[current]);guard lastTraversalComplete else { throw DiscoveryError.refused("incomplete original row") }
                let values = part.filter { [kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute)) }.map { text($0,kAXValueAttribute) }
                let switches = part.filter { [kAXCheckBoxRole,"AXSwitch"].contains(text($0,kAXRoleAttribute)) }
                let toggles = switches.map { (attribute($0,kAXValueAttribute) as? NSNumber)?.intValue ?? -1 }
                if part.count<=100 && referenceOriginalRowMatches(textValues:values,toggleValues:toggles) {
                    if !rows.contains(where:{CFEqual($0.toggle,switches[0])}) {
                        rows.append(OriginalRow(root:current,label:label,toggle:switches[0]))
                    }
                    break
                }
                guard let parent = attribute(current,kAXParentAttribute),CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                current = unsafeBitCast(parent,to:AXUIElement.self)
                if text(current,kAXRoleAttribute) == kAXWindowRole { break }
            }
        }
        return rows.count == 1 ? rows[0] : nil
    }
    @MainActor static func originalInstalled(_ app:NSRunningApplication,window:AXUIElement) throws -> Bool {
        try originalRow(app,window:window) != nil
    }
    static func rect(_ element:AXUIElement) -> CGRect? {
        let f=frameEvidence(element)
        guard let x=f["x"] as? Double,let y=f["y"] as? Double,let w=f["width"] as? Double,let h=f["height"] as? Double,
              [x,y,w,h].allSatisfy({$0.isFinite}),w>0,h>0 else { return nil }
        return CGRect(x:x,y:y,width:w,height:h)
    }
    static func urlText(_ element:AXUIElement) -> String {
        guard let raw=attribute(element,kAXURLAttribute) else { return "" }
        if let url=raw as? URL { return url.absoluteString }
        return raw as? String ?? ""
    }
    @MainActor static func ownerReady(_ app:NSRunningApplication,window:AXUIElement,url:URL,hash expectedHash:String) -> Bool {
        guard !app.isTerminated,app.bundleURL?.standardizedFileURL == url.standardizedFileURL,
              app.bundleIdentifier == "com.ardia.browser",let executable=app.executableURL,
              (try? hash(executable)) == expectedHash,focusMatches(app,window) else { return false }
        return true
    }
    @MainActor static func scrollAncestor(_ app:NSRunningApplication,element:AXUIElement,window:AXUIElement) throws -> AXUIElement {
        var current=element,seen:[AXUIElement]=[]
        for _ in 0..<16 {
            var pid:pid_t=0
            guard !seen.contains(where:{CFEqual($0,current)}),AXUIElementGetPid(current,&pid) == .success,pid == app.processIdentifier else { break }
            seen.append(current)
            if text(current,kAXRoleAttribute) == kAXScrollAreaRole {
                let part=try windowTree(app,current)
                guard part.contains(where:{CFEqual($0,element)}),let viewport=rect(current),let wf=rect(window),wf.contains(viewport) else { break }
                return current
            }
            if CFEqual(current,window) { break }
            guard let raw=attribute(current,kAXParentAttribute),CFGetTypeID(raw) == AXUIElementGetTypeID() else { break }
            current=unsafeBitCast(raw,to:AXUIElement.self)
        }
        throw DiscoveryError.refused("owned scroll ancestor")
    }
    @MainActor static func wheelViewport(_ app:NSRunningApplication,window:AXUIElement,scroll:AXUIElement,target:AXUIElement,
                                         url:URL,hash:String,name:String,resolve:() throws -> AXUIElement?) async throws {
        guard ownerReady(app,window:window,url:url,hash:hash),let viewport=rect(scroll),let wf=rect(window),let tf=rect(target),
              wf.contains(viewport),viewport.width>=200,viewport.height>=200,tf.height<viewport.height,
              tf.minX>=viewport.minX,tf.maxX<=viewport.maxX,!viewport.insetBy(dx:1,dy:1).contains(tf) else {
            throw DiscoveryError.refused("owned wheel viewport "+name)
        }
        let point=CGPoint(x:viewport.midX,y:viewport.midY)
        let distance=Int32(min(440,(viewport.height*0.75).rounded(.down))),delta=tf.midY<viewport.midY ? distance : -distance
        guard CGPreflightScreenCaptureAccess() else { throw DiscoveryError.refused("existing screen access for wheel ownership") }
        let content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        let candidates=content.windows.filter { $0.owningApplication?.processID==app.processIdentifier && $0.windowLayer==0 &&
            $0.title==text(window,kAXTitleAttribute) && abs($0.frame.minX-wf.minX)<=1 && abs($0.frame.minY-wf.minY)<=1 &&
            abs($0.frame.width-wf.width)<=1 && abs($0.frame.height-wf.height)<=1 }
        guard candidates.count==1,let owned=candidates.first else { throw DiscoveryError.refused("unique native wheel window") }
        func ready() throws -> Bool {
            guard ownerReady(app,window:window,url:url,hash:hash),rect(window)==wf,rect(scroll)==viewport,
                  let fresh=try resolve(),CFEqual(fresh,target),rect(fresh)==tf,
                  (try windowTree(app,scroll)).contains(where:{CFEqual($0,target)}),CGPreflightPostEventAccess() else { return false }
            let infos=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
            let windows=infos.compactMap { info -> ReferenceWindowCandidate? in
                guard let bounds=info[kCGWindowBounds as String] as? NSDictionary,let frame=CGRect(dictionaryRepresentation:bounds),
                      let pid=info[kCGWindowOwnerPID as String] as? NSNumber,let identifier=info[kCGWindowNumber as String] as? NSNumber,
                      let layer=info[kCGWindowLayer as String] as? NSNumber,let alpha=info[kCGWindowAlpha as String] as? NSNumber else { return nil }
                return ReferenceWindowCandidate(layer:layer.intValue,pid:pid.int32Value,windowID:identifier.uint32Value,frame:frame,alpha:alpha.doubleValue)
            }
            guard let top=referenceNormalWindowAtPoint(windows,point:point),top.pid==app.processIdentifier,top.windowID==owned.windowID else { return false }
            var hit:AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,var current=hit else { return false }
            var seen:[AXUIElement]=[]
            for _ in 0..<16 {
                var pid:pid_t=0
                guard !seen.contains(where:{CFEqual($0,current)}),AXUIElementGetPid(current,&pid) == .success,pid==app.processIdentifier else { break }
                seen.append(current)
                if CFEqual(current,scroll) { return true }
                guard let raw=attribute(current,kAXParentAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { break }
                current=unsafeBitCast(raw,to:AXUIElement.self)
            }
            return false
        }
        guard try ready(),let move=CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:point,mouseButton:.left),
              let wheel=referencePixelScrollEvent(point:point,delta:delta) else { throw DiscoveryError.refused("fresh native wheel ownership "+name) }
        move.post(tap:.cghidEventTap);await pause(60)
        guard try ready() else { throw DiscoveryError.refused("wheel target changed before event "+name) }
        wheel.post(tap:.cghidEventTap);await pause(300)
        guard ownerReady(app,window:window,url:url,hash:hash),let after=try resolve(),let afterFrame=rect(after),rect(scroll)==viewport,
              (delta<0 ? afterFrame.minY<tf.minY-1 : afterFrame.minY>tf.minY+1) else {
            throw DiscoveryError.refused("native wheel did not move target "+name)
        }
        actions.append(["name":"Reveal "+name,"method":"CGEvent.cghid.pixelScroll","delta":delta,"point":["x":point.x,"y":point.y],
                        "windowID":owned.windowID,"pid":app.processIdentifier,"beforeY":tf.minY,"afterY":afterFrame.minY,
                        "measuredMovement":true,"supportedAXScrollClaimed":false])
    }
    @MainActor static func reveal(_ app:NSRunningApplication,window:AXUIElement,url:URL,hash:String,
                                  name:String,resolve:() throws -> AXUIElement?) async throws -> AXUIElement {
        var wheelFallback=false
        for attempt in 0...8 {
            guard ownerReady(app,window:window,url:url,hash:hash),let element=try resolve(),let frame=rect(element) else {
                throw DiscoveryError.refused("fresh scroll target "+name)
            }
            let scroll=try scrollAncestor(app,element:element,window:window)
            guard let viewport=rect(scroll) else { throw DiscoveryError.refused("scroll viewport") }
            if viewport.insetBy(dx:1,dy:1).contains(frame) { return scroll }
            guard attempt<8,frame.size.height<viewport.size.height else { break }
            let action=frame.midY<viewport.midY ? "AXScrollUpByPage" : "AXScrollDownByPage"
            let supported=actionEvidence(scroll)
            guard supported["status"] as? Int32 == 0,(supported["names"] as? [String] ?? []).contains(action) else {
                throw DiscoveryError.refused("supported native scroll "+name)
            }
            if !wheelFallback {
                let result=AXUIElementPerformAction(scroll,action as CFString)
                actions.append(["name":"Reveal "+name,"action":action,"result":result.rawValue,"targetFrame":frameEvidence(element),"viewport":frameEvidence(scroll)])
                if referenceWheelFallback(status:result.rawValue,advertised:true) { wheelFallback=true }
                else if result != .success { throw DiscoveryError.action(result.rawValue) }
            }
            if wheelFallback {
                try await wheelViewport(app,window:window,scroll:scroll,target:element,url:url,hash:hash,name:name,resolve:resolve)
            } else { await pause(250) }
        }
        throw DiscoveryError.timeout("visible scroll target "+name)
    }
    @MainActor static func clickSourceControl(_ app:NSRunningApplication,window:AXUIElement,url:URL,hash:String,
                                              name:String,captureName:String,point:CGPoint,pageButton:Bool=false,nativeToggle:Bool=false,resolve:() throws -> AXUIElement?) async throws {
        guard let first=try resolve(),let firstRect=rect(first),firstRect.contains(point),
              let image=(images+extensionImages).last(where:{$0["file"] as? String == captureName+".png"}),
              let windowID=image["ownedWindowID"] as? CGWindowID,image["ownedProcessID"] as? pid_t == app.processIdentifier else {
            throw DiscoveryError.refused("captured native source control "+name)
        }
        let firstLabels=labels(first),firstRole=text(first,kAXRoleAttribute)
        func fresh() throws -> AXUIElement {
            guard ownerReady(app,window:window,url:url,hash:hash),let element=try resolve(),CFEqual(first,element),
                  labels(element)==firstLabels,text(element,kAXRoleAttribute)==firstRole,rect(element)==firstRect,
                  (!pageButton || !nativeToggle),([kAXUnknownRole,kAXButtonRole].contains(firstRole) || nativeToggle && firstRole==kAXCheckBoxRole),
                  let wf=rect(window),wf.insetBy(dx:1,dy:1).contains(firstRect) else {
                throw DiscoveryError.refused("source control changed "+name)
            }
            let enabled=enabledEvidence(element)
            let present=enabled["status"] as? Int32 == 0 && enabled["isBoolean"] as? Bool == true && enabled["boolean"] as? Bool == true
            let absent=[Int32(-25200),Int32(-25205)].contains(enabled["status"] as? Int32 ?? Int32.min) && enabled["hasRawValue"] as? Bool == false
            guard pageButton ? (present && firstRole==kAXButtonRole) : nativeToggle ? (present && firstRole==kAXCheckBoxRole) : (present || absent) else { throw DiscoveryError.refused("source control explicitly enabled or absent "+name) }
            return element
        }
        func pointOwned(_ element:AXUIElement) -> Bool {
            let infos=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
            let candidates=infos.compactMap { info -> ReferenceWindowCandidate? in
                guard let bounds=info[kCGWindowBounds as String] as? NSDictionary,let frame=CGRect(dictionaryRepresentation:bounds),
                      let pid=info[kCGWindowOwnerPID as String] as? NSNumber,let identifier=info[kCGWindowNumber as String] as? NSNumber,
                      let layer=info[kCGWindowLayer as String] as? NSNumber,let alpha=info[kCGWindowAlpha as String] as? NSNumber else { return nil }
                return ReferenceWindowCandidate(layer:layer.intValue,pid:pid.int32Value,windowID:identifier.uint32Value,frame:frame,alpha:alpha.doubleValue)
            }
            guard let top=referenceNormalWindowAtPoint(candidates,point:point),top.pid == app.processIdentifier,top.windowID == windowID else { return false }
            var hit:AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,var current=hit else { return false }
            var seen:[AXUIElement]=[],roles:[String]=[]
            for _ in 0..<10 {
                var pid:pid_t=0
                guard !seen.contains(where:{CFEqual($0,current)}),AXUIElementGetPid(current,&pid) == .success,pid == app.processIdentifier else { break }
                seen.append(current);roles.append(text(current,kAXRoleAttribute))
                if CFEqual(current,element) { actions.append(["name":name+" point ownership","matched":true,"roles":roles]);return true }
                guard let raw=attribute(current,kAXParentAttribute),CFGetTypeID(raw) == AXUIElementGetTypeID() else { break }
                current=unsafeBitCast(raw,to:AXUIElement.self)
            }
            actions.append(["name":name+" point ownership","matched":false,"roles":roles]);return false
        }
        let firstFresh=try fresh(),supported=actionEvidence(firstFresh)
        guard supported["status"] as? Int32 == 0 else { throw DiscoveryError.refused("native action discovery "+name) }
        let names=supported["names"] as? [String] ?? []
        if names.contains(kAXPressAction),firstRole == kAXButtonRole || nativeToggle && firstRole==kAXCheckBoxRole {
            try press(firstFresh,app:app,name:name,expectedURL:url,expectedHash:hash,sourceButton:firstRole==kAXButtonRole,contextWindow:window);return
        }
        func mayUsePointer(_ element:AXUIElement,_ supported:[String:Any]) -> Bool {
            if !pageButton { return supported["status"] as? Int32 == 0 && (supported["names"] as? [String])?.isEmpty == true }
            let enabled=enabledEvidence(element)
            return referencePageButtonFallback(role:text(element,kAXRoleAttribute),enabledStatus:enabled["status"] as? Int32 ?? Int32.min,
                isBoolean:enabled["isBoolean"] as? Bool == true,enabled:enabled["boolean"] as? Bool,
                actionsStatus:supported["status"] as? Int32 ?? Int32.min,names:supported["names"] as? [String] ?? [])
        }
        guard mayUsePointer(firstFresh,supported),pointOwned(firstFresh),CGPreflightPostEventAccess(),
              let move=CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:point,mouseButton:.left),
              let down=referenceSingleClickEvent(type:.leftMouseDown,point:point),let up=referenceSingleClickEvent(type:.leftMouseUp,point:point) else {
            throw DiscoveryError.refused("normal native click "+name)
        }
        move.post(tap:.cghidEventTap);await pause(60)
        let second=try fresh(),secondActions=actionEvidence(second)
        guard mayUsePointer(second,secondActions),pointOwned(second),CGPreflightPostEventAccess() else { throw DiscoveryError.refused("source control changed before click "+name) }
        down.post(tap:.cghidEventTap);up.post(tap:.cghidEventTap)
        actions.append(["name":name,"method":"CGEvent.cghid.leftMouse","point":["x":point.x,"y":point.y],
                        "pid":app.processIdentifier,"windowID":windowID,"sent":true,"supportedAXPressClaimed":false])
    }
    @MainActor static func completeReferenceWelcome(_ app:NSRunningApplication,url:URL,hash:String) async throws {
        let titles=["Where are you coming from?","Where do your tabs go?","Pick a color","Glass or classic?",
                    "Where's the address bar?","Where does ⌘L open?","What does ⌘T open?","Where do new tabs go?",
                    "What does ⌃Tab do?","What about old tabs?","When you quit and come back?","Two windows, same tabs?",
                    "A few more tab habits","Light or dark?","How much frame?","Let sites tint the tab bar?",
                    "A few finishing touches","Search with what?","Help us fix what breaks","Keep your favorite apps handy",
                    "Make Ardia your default?","Where do links from other apps open?","Want the extras?",
                    "Welcome to your new home on the internet"]
        func normalized(_ value:String) -> String { value.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ") }
        let deadline=ContinuousClock.now.advanced(by:.seconds(90));var previousIndex = -1,pressed=0
        func current() throws -> (AXUIElement,AXUIElement,AXUIElement,Int)? {
            let ax=AXUIElementCreateApplication(app.processIdentifier)
            guard let raw=attribute(ax,kAXFocusedWindowAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { return nil }
            let window=unsafeBitCast(raw,to:AXUIElement.self)
            guard ownerReady(app,window:window,url:url,hash:hash),let wf=rect(window) else { return nil }
            let tree=try windowTree(app,window)
            let buttons=tree.filter { text($0,kAXRoleAttribute)==kAXButtonRole && labels($0).contains(where:{["Skip","Get Started"].contains($0)}) }
            guard buttons.count==1,let bf=rect(buttons[0]) else { return nil }
            let headings=tree.compactMap { element -> (AXUIElement,Int)? in
                guard [kAXTextAreaRole,kAXStaticTextRole].contains(text(element,kAXRoleAttribute)),
                      let index=titles.firstIndex(of:normalized(text(element,kAXValueAttribute))),let hf=rect(element),
                      referenceWelcomeControl(heading:hf,button:bf,window:wf) else { return nil }
                return (element,index)
            }
            guard let firstIndex=referenceWelcomeHeadingIndex(headings.map{($0.1,rect($0.0)?.minY ?? .nan)}),
                  let (heading,index)=headings.first(where:{$0.1==firstIndex}) else { return nil }
            guard labels(buttons[0]).contains(index==titles.count-1 ? "Get Started" : "Skip") else { return nil }
            return (window,heading,buttons[0],index)
        }
        while ContinuousClock.now<deadline && pressed<32 {
            guard let first=try current() else { await pause(150);continue }
            if first.3<=previousIndex { await pause(150);continue }
            guard previousIndex>=0 || first.3==0 else { throw DiscoveryError.refused("normal welcome starts at source step") }
            let headingFrame=rect(first.1),buttonFrame=rect(first.2)
            await pause(180)
            guard let fresh=try current(),CFEqual(fresh.0,first.0),CFEqual(fresh.1,first.1),CFEqual(fresh.2,first.2),
                  fresh.3==first.3,rect(fresh.1)==headingFrame,rect(fresh.2)==buttonFrame else { continue }
            let final=fresh.3==titles.count-1
            if final {
                try snapshot(app,"reference-welcome-outro");try await capture(app,"reference-welcome-outro",target:fresh.0,extensionImage:true)
                guard let after=try current(),after.3==fresh.3,CFEqual(after.0,fresh.0),CFEqual(after.1,fresh.1),CFEqual(after.2,fresh.2),
                      rect(after.1)==headingFrame,rect(after.2)==buttonFrame else { throw DiscoveryError.refused("welcome changed during outro capture") }
            }
            try press(fresh.2,app:app,name:final ? "Finish normal reference welcome" : "Skip normal reference welcome: "+titles[fresh.3],
                      expectedURL:url,expectedHash:hash,sourceButton:true,contextWindow:fresh.0)
            pressed += 1;previousIndex=fresh.3
            actions.append(["name":"Normal welcome progress","heading":titles[fresh.3],"index":fresh.3,"button":final ? "Get Started" : "Skip","presses":pressed])
            await pause(700)
            if final {
                let goneDeadline=ContinuousClock.now.advanced(by:.seconds(10))
                while ContinuousClock.now<goneDeadline {
                    let ax=AXUIElementCreateApplication(app.processIdentifier)
                    if let raw=attribute(ax,kAXFocusedWindowAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() {
                        let focused=unsafeBitCast(raw,to:AXUIElement.self)
                        if ownerReady(app,window:focused,url:url,hash:hash) {
                            let tree=try windowTree(app,focused)
                            let welcomeHeadings=tree.filter{[kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute)) && titles.contains(normalized(text($0,kAXValueAttribute)))}
                            if welcomeHeadings.isEmpty {
                                extensionIdentity["welcomeCompletedNormally"]=true;extensionIdentity["welcomePresses"]=pressed
                                try extensionCheck(true,"reference-welcome-completed");return
                            }
                        }
                    }
                    await pause(150)
                }
                throw DiscoveryError.timeout("normal welcome dismissal")
            }
        }
        throw DiscoveryError.timeout("normal reference welcome completion")
    }
    @MainActor private static func controlledFixture() throws -> ControlledFixture {
        guard fixtureState.standardizedFileURL==evidence.deletingLastPathComponent().appendingPathComponent("fixture-state.json").standardizedFileURL,
              let state=try JSONSerialization.jsonObject(with:Data(contentsOf:fixtureState)) as? [String:Any],
              state["version"] as? Int==1,let nonce=state["nonce"] as? String,nonce.range(of:"^[0-9a-f]{32}$",options:.regularExpression) != nil,
              let baseString=state["baseURL"] as? String,let base=URL(string:baseString),let c=URLComponents(url:base,resolvingAgainstBaseURL:false),
              c.scheme=="http",c.host=="127.0.0.1",let port=c.port,port>0,port<=65535,c.user==nil,c.password==nil,c.query==nil,c.fragment==nil,c.path.isEmpty,
              let rawURLs=state["urls"] as? [String:String] else { throw DiscoveryError.refused("owned loopback fixture configuration") }
        let phases=["baseline","filtered","disabled","reenabled","restarted"]
        var urls:[String:URL]=[:]
        for phase in phases {
            let expected=baseString+"/case/"+nonce+"/"+phase
            guard rawURLs[phase]==expected,let parsed=URL(string:expected) else { throw DiscoveryError.refused("nonce fixture URL") }
            urls[phase]=parsed
        }
        let rules="|"+baseString+"/resource/"+nonce+"/*/target.js|$script\n127.0.0.1##[data-alcove-filter=\""+nonce+"\"]\n"
        guard state["rules"] as? String==rules else { throw DiscoveryError.refused("exact owned fixture rules") }
        return ControlledFixture(base:base,nonce:nonce,urls:urls,rules:rules)
    }
    @MainActor private static func normalOpen(_ page:URL,app:NSRunningApplication,url:URL,hash:String,fixture:ControlledFixture) async throws {
        let allowed=fixture.urls.values.contains(page)
        guard allowed,app.isActive,NSWorkspace.shared.frontmostApplication?.processIdentifier==app.processIdentifier,
              app.bundleURL?.standardizedFileURL==url.standardizedFileURL,let executable=app.executableURL,
              (try self.hash(executable))==hash else { throw DiscoveryError.refused("owned normal Open URL route") }
        let configuration=NSWorkspace.OpenConfiguration();configuration.activates=true
        let opened:NSRunningApplication=try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.open([page],withApplicationAt:url,configuration:configuration) { running,error in
                if let running { continuation.resume(returning:running) }
                else { continuation.resume(throwing:error ?? DiscoveryError.refused("normal Open With URL")) }
            }
        }
        guard opened.processIdentifier==app.processIdentifier,opened.bundleURL?.standardizedFileURL==url.standardizedFileURL,
              let executable=opened.executableURL,(try self.hash(executable))==hash else { throw DiscoveryError.refused("same normally opened browser") }
        actions.append(["name":"Normal Open With URL","url":page.absoluteString,"pid":app.processIdentifier,"method":"NSWorkspace.openURLs.withApplicationAt","launchArguments":[]])
    }
    @MainActor static func visibleArea(_ app:NSRunningApplication,window:AXUIElement,area:AXUIElement,expected:String,url:URL,hash:String,windowID:CGWindowID?=nil) throws -> Bool {
        guard ownerReady(app,window:window,url:url,hash:hash),urlText(area)==expected,
              (try windowTree(app,window)).contains(where:{CFEqual($0,area)}),let wf=rect(window),let frame=rect(area),
              frame.width>=300,frame.height>=200,wf.contains(frame) else { return false }
        let point=CGPoint(x:frame.midX,y:frame.midY)
        let infos=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
        let candidates=infos.compactMap { info -> ReferenceWindowCandidate? in
            guard let bounds=info[kCGWindowBounds as String] as? NSDictionary,let bounds=CGRect(dictionaryRepresentation:bounds),
                  let pid=info[kCGWindowOwnerPID as String] as? NSNumber,let identifier=info[kCGWindowNumber as String] as? NSNumber,
                  let layer=info[kCGWindowLayer as String] as? NSNumber,let alpha=info[kCGWindowAlpha as String] as? NSNumber else { return nil }
            return ReferenceWindowCandidate(layer:layer.intValue,pid:pid.int32Value,windowID:identifier.uint32Value,frame:bounds,alpha:alpha.doubleValue)
        }
        guard let top=referenceNormalWindowAtPoint(candidates,point:point),top.pid==app.processIdentifier,
              windowID.map({$0==top.windowID}) ?? (abs(top.frame.minX-wf.minX)<=1 && abs(top.frame.minY-wf.minY)<=1 && abs(top.frame.width-wf.width)<=1 && abs(top.frame.height-wf.height)<=1) else { return false }
        var hit:AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,var current=hit else { return false }
        var seen:[AXUIElement]=[]
        for _ in 0..<32 {
            var pid:pid_t=0
            guard !seen.contains(where:{CFEqual($0,current)}),AXUIElementGetPid(current,&pid) == .success,pid==app.processIdentifier else { break }
            seen.append(current)
            if CFEqual(current,area) { return true }
            guard let raw=attribute(current,kAXParentAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { break }
            current=unsafeBitCast(raw,to:AXUIElement.self)
        }
        return false
    }
    @MainActor static func focusedArea(_ app:NSRunningApplication,expected:String,url:URL,hash:String) throws -> (AXUIElement,AXUIElement)? {
        let ax=AXUIElementCreateApplication(app.processIdentifier)
        guard let raw=attribute(ax,kAXFocusedWindowAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { return nil }
        let window=unsafeBitCast(raw,to:AXUIElement.self)
        guard ownerReady(app,window:window,url:url,hash:hash) else { return nil }
        let tree=try windowTree(app,window),areas=tree.filter{text($0,kAXRoleAttribute)=="AXWebArea" && urlText($0)==expected}
        guard areas.count==1,try visibleArea(app,window:window,area:areas[0],expected:expected,url:url,hash:hash) else { return nil }
        return (window,areas[0])
    }
    @MainActor private static func observeFixture(_ phase:String,fixture:ControlledFixture,app:NSRunningApplication,url:URL,hash:String,installedID:String) async throws {
        guard let page=fixture.urls[phase] else { throw DiscoveryError.refused("known fixture phase") }
        try await normalOpen(page,app:app,url:url,hash:hash,fixture:fixture)
        let deadline=ContinuousClock.now.advanced(by:.seconds(20))
        while ContinuousClock.now<deadline {
            if let (window,area)=try focusedArea(app,expected:page.absoluteString,url:url,hash:hash),
               let state=try JSONSerialization.jsonObject(with:Data(contentsOf:fixtureState)) as? [String:Any],state["nonce"] as? String==fixture.nonce,
               let phases=state["phases"] as? [String:[String:Any]],let row=phases[phase],let reports=row["reports"] as? [[String:Any]],reports.count==1 {
                let report=reports[0]
                if report["nonce"] as? String==fixture.nonce,report["phase"] as? String==phase,report["ready"] as? Bool==true,
                   let allowed=report["allowedEvent"] as? String,let target=report["targetEvent"] as? String,let display=report["cosmeticDisplay"] as? String {
                    let expected="Fixture "+fixture.nonce+" "+phase+" allowed="+allowed+" target="+target+" cosmetic="+display+" recorded"
                    if (try windowTree(app,area)).flatMap(labels).contains(expected) {
                        let name="fixture-"+phase
                        try snapshot(app,name);try await capture(app,name,target:window,extensionImage:true)
                        guard let identifier=extensionImages.last?["ownedWindowID"] as? CGWindowID,
                              try visibleArea(app,window:window,area:area,expected:page.absoluteString,url:url,hash:hash,windowID:identifier),
                              (try windowTree(app,area)).flatMap(labels).contains(expected) else { throw DiscoveryError.refused("fixture page changed during capture") }
                        actions.append(["name":"Controlled fixture observed","phase":phase,"url":page.absoluteString,"nonce":fixture.nonce,
                                        "windowID":identifier,"visibleText":expected,"report":report,"serverAllowedRequests":row["allowedRequests"] ?? NSNull(),
                                        "serverTargetRequests":row["targetRequests"] ?? NSNull()])
                        try extensionCheck(true,"fixture-"+phase+"-observed")
                        guard try visibleArea(app,window:window,area:area,expected:page.absoluteString,url:url,hash:hash,windowID:identifier) else { throw DiscoveryError.refused("owned fixture before normal close") }
                        guard let primaryID=extensionIdentity[phase=="restarted" ? "coldOptionsOwnedWindowID" : "optionsOwnedWindowID"] as? CGWindowID,identifier != primaryID else {
                            throw DiscoveryError.refused("fixture must be the separate owned external window before close")
                        }
                        try keyboard(13,flags:.maskCommand,app:app,url:url,hash:hash,window:window)
                        let closeDeadline=ContinuousClock.now.advanced(by:.seconds(5));var closed=false
                        while ContinuousClock.now<closeDeadline && !app.isTerminated {
                            let ax=AXUIElementCreateApplication(app.processIdentifier)
                            var raw:CFTypeRef?
                            let status=AXUIElementCopyAttributeValue(ax,kAXWindowsAttribute as CFString,&raw)
                            if status == .success,let raw,CFGetTypeID(raw)==CFArrayGetTypeID(),let windows=raw as? [AXUIElement],
                               !windows.contains(where:{CFEqual($0,window)}) { closed=true;break }
                            await pause(80)
                        }
                        guard closed,!app.isTerminated else { throw DiscoveryError.timeout("normal owned fixture tab close") }
                        actions.append(["name":"Closed owned fixture tab normally","phase":phase,"url":page.absoluteString,"pid":app.processIdentifier,"method":"Command-W"])
                        return
                    }
                }
            }
            await pause(150)
        }
        throw DiscoveryError.timeout("visible controlled fixture "+phase)
    }
    @MainActor static func editorField(_ app:NSRunningApplication,window:AXUIElement,iframe:AXUIElement,url:URL,hash:String) -> AXUIElement? {
        guard ownerReady(app,window:window,url:url,hash:hash),let raw=attribute(AXUIElementCreateApplication(app.processIdentifier),kAXFocusedUIElementAttribute),
              CFGetTypeID(raw)==AXUIElementGetTypeID() else { return nil }
        let field=unsafeBitCast(raw,to:AXUIElement.self),enabled=enabledEvidence(field)
        guard [kAXTextAreaRole,kAXTextFieldRole].contains(text(field,kAXRoleAttribute)),attribute(field,kAXFocusedAttribute) as? Bool==true,
              enabled["isBoolean"] as? Bool==true,enabled["boolean"] as? Bool==true else { return nil }
        var current=field,seen:[AXUIElement]=[]
        for _ in 0..<32 {
            var pid:pid_t=0
            guard !seen.contains(where:{CFEqual($0,current)}),AXUIElementGetPid(current,&pid) == .success,pid==app.processIdentifier else { return nil }
            seen.append(current)
            if CFEqual(current,iframe) { return field }
            guard let raw=attribute(current,kAXParentAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { return nil }
            current=unsafeBitCast(raw,to:AXUIElement.self)
        }
        return nil
    }
    @MainActor private static func openControlledEditor(_ fixture:ControlledFixture,app:NSRunningApplication,settings:AXUIElement,
                                                        captureName:String,url:URL,hash:String,installedID:String) async throws -> (AXUIElement,AXUIElement) {
        try await raiseOwnedWindow(app,window:settings,url:url,hash:hash,requiredTitle:"Settings")
        func optionsButton() throws -> AXUIElement? {
            guard ownerReady(app,window:settings,url:url,hash:hash),let wf=rect(settings) else { return nil }
            let tree=try windowTree(app,settings)
            let values=tree.filter{[kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute))}.map{text($0,kAXValueAttribute)}
            guard values.filter({$0=="ID "+installedID}).count==1,values.filter({$0=="uBlock Origin"}).count==1,
                  values.filter({$0=="Version 1.77.4 · Unpacked"}).count==1 else { return nil }
            let headings=tree.filter{[kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute)) && text($0,kAXValueAttribute)=="Extension options"}
            guard headings.count==1,let hf=rect(headings[0]),wf.contains(hf) else { return nil }
            let buttons=tree.filter { element in
                guard text(element,kAXRoleAttribute)==kAXButtonRole,labels(element).contains("Open"),let bf=rect(element) else { return false }
                return wf.insetBy(dx:2,dy:2).contains(bf) && bf.width>=44 && bf.width<=160 && bf.height>=20 && bf.height<=48 &&
                    bf.minX>=hf.maxX+4 && abs(bf.midY-hf.midY)<24
            }
            actions.append(["name":"Actual original Options row match","matches":buttons.count,"labelFrame":frameEvidence(headings[0]),
                            "buttonFrames":buttons.map(frameEvidence),"installedID":installedID])
            return buttons.count==1 ? buttons[0] : nil
        }
        guard let open=try optionsButton() else { throw DiscoveryError.refused("actual original Options for editor return") }
        try press(open,app:app,name:"Return original editor through Options",expectedURL:url,expectedHash:hash,sourceButton:true,contextWindow:settings)
        let expected="chrome-extension://"+installedID+"/1p-filters.html",settingsURL="chrome-extension://"+installedID+"/settings.html"
        let deadline=ContinuousClock.now.advanced(by:.seconds(20));var captured=false,clicked=false
        while ContinuousClock.now<deadline {
            let windows=attribute(AXUIElementCreateApplication(app.processIdentifier),kAXWindowsAttribute) as? [AXUIElement] ?? []
            var candidates:[(AXUIElement,AXUIElement)]=[]
            for window in windows {
                let tree=try windowTree(app,window)
                let areas=tree.filter{text($0,kAXRoleAttribute)=="AXWebArea" && referenceOriginalDashboardURL(urlText($0),installedID:installedID)}
                if areas.count==1 { candidates.append((window,areas[0])) }
            }
            if candidates.count==1 {
                let (window,dashboard)=candidates[0]
                if !focusMatches(app,window) { try await raiseOwnedWindow(app,window:window,url:url,hash:hash) }
                let currentURL=urlText(dashboard)
                if try visibleArea(app,window:window,area:dashboard,expected:currentURL,url:url,hash:hash) {
                    let tree=try windowTree(app,dashboard),areas=tree.filter{text($0,kAXRoleAttribute)=="AXWebArea" && urlText($0)==expected}
                    let controls=tree.filter{text($0,kAXRoleAttribute)==kAXButtonRole && labels($0).contains("My filters")}
                    if !captured,controls.count==1 {
                        try snapshot(app,captureName);try await capture(app,captureName,target:window,extensionImage:true);captured=true
                    }
                    if captured,areas.count==1,editorField(app,window:window,iframe:areas[0],url:url,hash:hash) != nil {
                        actions.append(["name":"Original editor returned through Options","url":expected,"pid":app.processIdentifier,"capture":captureName])
                        return (window,areas[0])
                    }
                    let settingsAreas=tree.filter{text($0,kAXRoleAttribute)=="AXWebArea" && urlText($0)==settingsURL}
                    if captured,!clicked,settingsAreas.count==1,controls.count==1,let frame=rect(controls[0]) {
                        func button() throws -> AXUIElement? {
                            guard ownerReady(app,window:window,url:url,hash:hash),referenceOriginalDashboardURL(urlText(dashboard),installedID:installedID) else { return nil }
                            let part=try windowTree(app,dashboard)
                            guard part.contains(where:{text($0,kAXRoleAttribute)=="AXWebArea" && urlText($0)==settingsURL}) else { return nil }
                            let matches=part.filter{text($0,kAXRoleAttribute)==kAXButtonRole && labels($0).contains("My filters")}
                            return matches.count==1 ? matches[0] : nil
                        }
                        try await clickSourceControl(app,window:window,url:url,hash:hash,name:"Return My filters page",captureName:captureName,
                                                     point:CGPoint(x:frame.midX,y:frame.midY),pageButton:true,resolve:button)
                        clicked=true
                    }
                }
            }
            await pause(150)
        }
        throw DiscoveryError.timeout("normal original editor return through Options")
    }
    @MainActor static func applyButton(_ app:NSRunningApplication,iframe:AXUIElement,enabled:Bool) throws -> AXUIElement? {
        let tree=try windowTree(app,iframe)
        let matches=tree.filter{text($0,kAXRoleAttribute)==kAXButtonRole && labels($0).contains("Apply changes")}
        guard matches.count==1 else { return nil }
        let state=enabledEvidence(matches[0])
        return state["isBoolean"] as? Bool==true && state["boolean"] as? Bool==enabled ? matches[0] : nil
    }
    @MainActor static func copiedEditor(_ app:NSRunningApplication,window:AXUIElement,iframe:AXUIElement,url:URL,hash:String) async throws -> String {
        guard let field=editorField(app,window:window,iframe:iframe,url:url,hash:hash) else { throw DiscoveryError.refused("fresh original editor before copy") }
        try keyboard(0,flags:.maskCommand,app:app,url:url,hash:hash,window:window,field:field)
        let pasteboard=NSPasteboard.general;pasteboard.clearContents();let count=pasteboard.changeCount
        guard let fresh=editorField(app,window:window,iframe:iframe,url:url,hash:hash) else { throw DiscoveryError.refused("fresh original editor selected text") }
        try keyboard(8,flags:.maskCommand,app:app,url:url,hash:hash,window:window,field:fresh)
        let deadline=ContinuousClock.now.advanced(by:.seconds(3))
        while ContinuousClock.now<deadline {
            guard editorField(app,window:window,iframe:iframe,url:url,hash:hash) != nil else { throw DiscoveryError.refused("editor copy focus changed") }
            if pasteboard.changeCount>count,let value=pasteboard.string(forType:.string) {
                if let fresh=editorField(app,window:window,iframe:iframe,url:url,hash:hash) { try keyboard(124,app:app,url:url,hash:hash,window:window,field:fresh) }
                pasteboard.clearContents();return value.replacingOccurrences(of:"\r\n",with:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
            }
            await pause(30)
        }
        throw DiscoveryError.timeout("ordinary editor clipboard copy")
    }
    @MainActor static func raiseOwnedWindow(_ app:NSRunningApplication,window:AXUIElement,url:URL,hash:String,requiredTitle:String?=nil) async throws {
        let root=AXUIElementCreateApplication(app.processIdentifier),windows=attribute(root,kAXWindowsAttribute) as? [AXUIElement] ?? []
        var pid:pid_t=0
        guard app.isActive,NSWorkspace.shared.frontmostApplication?.processIdentifier==app.processIdentifier,
              app.bundleURL?.standardizedFileURL==url.standardizedFileURL,let executable=app.executableURL,(try self.hash(executable))==hash,
              AXUIElementGetPid(window,&pid) == .success,pid==app.processIdentifier,windows.contains(where:{CFEqual($0,window)}),
              text(window,kAXRoleAttribute)==kAXWindowRole,requiredTitle.map({text(window,kAXTitleAttribute)==$0}) ?? true,
              (actionEvidence(window)["names"] as? [String] ?? []).contains(kAXRaiseAction) else { throw DiscoveryError.refused("owned window raise") }
        let result=AXUIElementPerformAction(window,kAXRaiseAction as CFString)
        actions.append(["name":"Raise owned reference window","result":result.rawValue,"pid":pid])
        guard result == .success else { throw DiscoveryError.action(result.rawValue) }
        let deadline=ContinuousClock.now.advanced(by:.seconds(3))
        while ContinuousClock.now<deadline { if ownerReady(app,window:window,url:url,hash:hash) { return };await pause(50) }
        throw DiscoveryError.timeout("focused owned window")
    }
    @MainActor static func originalHeaderToggle(_ app:NSRunningApplication,window:AXUIElement,installedID:String,value:Int) throws -> AXUIElement? {
        guard [0,1].contains(value),let wf=rect(window) else { return nil }
        let tree=try windowTree(app,window)
        func markers(_ wanted:String) -> [AXUIElement] {
            tree.filter{[kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute)) && text($0,kAXValueAttribute)==wanted}
        }
        let titles=markers("uBlock Origin"),versions=markers("Version 1.77.4 · Unpacked"),ids=markers("ID "+installedID)
        guard titles.count==1,versions.count==1,ids.count==1,let title=rect(titles[0]),let version=rect(versions[0]) else { return nil }
        let candidates=tree.filter{text($0,kAXRoleAttribute)==kAXCheckBoxRole}
        var matches:[AXUIElement]=[],diagnostics:[[String:Any]]=[]
        for toggle in candidates {
            var raw:CFTypeRef?
            let status=AXUIElementCopyAttributeValue(toggle,kAXValueAttribute as CFString,&raw)
            var checked:Int?,typed=false
            if status == .success,let raw,[CFNumberGetTypeID(),CFBooleanGetTypeID()].contains(CFGetTypeID(raw)),let number=raw as? NSNumber,
               number.doubleValue==0 || number.doubleValue==1 { checked=number.intValue;typed=true }
            let state=enabledEvidence(toggle),frame=rect(toggle)
            let point=frame.flatMap{referenceOriginalHeaderPoint(title:title,version:version,toggle:$0,window:wf)}
            if diagnostics.count<8 {
                diagnostics.append(["frame":frameEvidence(toggle),"checkedStatus":status.rawValue,"checkedTypeValid":typed,
                                    "checked":checked as Any? ?? NSNull(),"headerGeometryMatched":point != nil,"enabled":state])
            }
            if point != nil,typed,checked==value,state["isBoolean"] as? Bool==true,state["boolean"] as? Bool==true { matches.append(toggle) }
        }
        actions.append(["name":"Original header toggle match","installedID":installedID,"expectedValue":value,"matches":matches.count,
                        "titleFrame":frameEvidence(titles[0]),"versionFrame":frameEvidence(versions[0]),"candidates":diagnostics])
        return matches.count==1 ? matches[0] : nil
    }
    @MainActor static func setOriginalEnabled(_ enabled:Bool,app:NSRunningApplication,settings:AXUIElement,installedID:String,url:URL,hash:String) async throws {
        try await raiseOwnedWindow(app,window:settings,url:url,hash:hash,requiredTitle:"Settings")
        let before=enabled ? 0 : 1,word=enabled ? "enable" : "disable",name="original-before-"+word
        guard let toggle=try originalHeaderToggle(app,window:settings,installedID:installedID,value:before),let frame=rect(toggle) else { throw DiscoveryError.refused("actual original enabled header toggle") }
        try snapshot(app,name);try await capture(app,name,target:settings,extensionImage:true)
        try await clickSourceControl(app,window:settings,url:url,hash:hash,name:"Original "+word,captureName:name,
                                     point:CGPoint(x:frame.midX,y:frame.midY),nativeToggle:true) {
            try originalHeaderToggle(app,window:settings,installedID:installedID,value:before)
        }
        let deadline=ContinuousClock.now.advanced(by:.seconds(10))
        while ContinuousClock.now<deadline {
            if try originalHeaderToggle(app,window:settings,installedID:installedID,value:enabled ? 1 : 0) != nil {
                let after="original-"+(enabled ? "enabled" : "disabled")
                try snapshot(app,after);try await capture(app,after,target:settings,extensionImage:true)
                try extensionCheck(true,after);return
            }
            await pause(100)
        }
        throw DiscoveryError.timeout("original "+word+" confirmed")
    }
    @MainActor private static func causalFiltering(_ app:NSRunningApplication,settings:AXUIElement,installedID:String,url:URL,hash:String) async throws {
        let fixture=try controlledFixture(),canonicalRules=fixture.rules.trimmingCharacters(in:.whitespacesAndNewlines)
        try await observeFixture("baseline",fixture:fixture,app:app,url:url,hash:hash,installedID:installedID)
        let (editorWindow,iframe)=try await openControlledEditor(fixture,app:app,settings:settings,captureName:"original-editor-before-rules",url:url,hash:hash,installedID:installedID)
        guard try applyButton(app,iframe:iframe,enabled:false) != nil,let field=editorField(app,window:editorWindow,iframe:iframe,url:url,hash:hash) else { throw DiscoveryError.refused("unchanged actual filter editor") }
        let pasteboard=NSPasteboard.general;pasteboard.clearContents()
        guard pasteboard.setString(fixture.rules,forType:.string) else { throw DiscoveryError.refused("owned fixture rule clipboard") }
        try keyboard(0,flags:.maskCommand,app:app,url:url,hash:hash,window:editorWindow,field:field)
        guard let focused=editorField(app,window:editorWindow,iframe:iframe,url:url,hash:hash) else { throw DiscoveryError.refused("focused editor before paste") }
        try keyboard(9,flags:.maskCommand,app:app,url:url,hash:hash,window:editorWindow,field:focused)
        let changedDeadline=ContinuousClock.now.advanced(by:.seconds(5));var changed=false
        while ContinuousClock.now<changedDeadline { if try applyButton(app,iframe:iframe,enabled:true) != nil { changed=true;break };await pause(80) }
        guard changed,try await copiedEditor(app,window:editorWindow,iframe:iframe,url:url,hash:hash)==canonicalRules else { throw DiscoveryError.refused("actual editor rule copy readback") }
        extensionIdentity["controlledRulesSHA256"]=SHA256.hash(data:Data(canonicalRules.utf8)).map{String(format:"%02x",$0)}.joined()
        try snapshot(app,"original-rules-entered");try await capture(app,"original-rules-entered",target:editorWindow,extensionImage:true)
        try extensionCheck(true,"original-rules-entered")
        guard let apply=try applyButton(app,iframe:iframe,enabled:true),let frame=rect(apply) else { throw DiscoveryError.refused("actual enabled Apply changes") }
        try await clickSourceControl(app,window:editorWindow,url:url,hash:hash,name:"Apply original controlled filters",captureName:"original-rules-entered",
                                     point:CGPoint(x:frame.midX,y:frame.midY),pageButton:true) { try applyButton(app,iframe:iframe,enabled:true) }
        let appliedDeadline=ContinuousClock.now.advanced(by:.seconds(8));var applied=false
        while ContinuousClock.now<appliedDeadline { if try applyButton(app,iframe:iframe,enabled:false) != nil { applied=true;break };await pause(100) }
        guard applied else { throw DiscoveryError.timeout("normal original filters applied") }
        try snapshot(app,"original-rules-applied");try await capture(app,"original-rules-applied",target:editorWindow,extensionImage:true)
        try extensionCheck(true,"original-rules-applied");await pause(1000)
        try await observeFixture("filtered",fixture:fixture,app:app,url:url,hash:hash,installedID:installedID)
        try await setOriginalEnabled(false,app:app,settings:settings,installedID:installedID,url:url,hash:hash)
        try await observeFixture("disabled",fixture:fixture,app:app,url:url,hash:hash,installedID:installedID)
        try await setOriginalEnabled(true,app:app,settings:settings,installedID:installedID,url:url,hash:hash)
        let (restoredWindow,restoredFrame)=try await openControlledEditor(fixture,app:app,settings:settings,captureName:"original-editor-after-enable",url:url,hash:hash,installedID:installedID)
        guard try applyButton(app,iframe:restoredFrame,enabled:false) != nil,
              try await copiedEditor(app,window:restoredWindow,iframe:restoredFrame,url:url,hash:hash)==canonicalRules else { throw DiscoveryError.refused("stored original rules after reenable") }
        try snapshot(app,"original-rules-restored");try await capture(app,"original-rules-restored",target:restoredWindow,extensionImage:true)
        try extensionCheck(true,"original-rules-restored")
        try await observeFixture("reenabled",fixture:fixture,app:app,url:url,hash:hash,installedID:installedID)
    }
    @MainActor static func originalFilterControls(_ app:NSRunningApplication,window:AXUIElement,dashboard:AXUIElement,installedID:String,url:URL,hash:String,coldRestart:Bool=false) async throws {
        let prefix=coldRestart ? "original-cold" : "original"
        func button() throws -> AXUIElement? {
            guard ownerReady(app,window:window,url:url,hash:hash),referenceOriginalDashboardURL(urlText(dashboard),installedID:installedID),
                  (try windowTree(app,window)).contains(where:{CFEqual($0,dashboard)}) else { return nil }
            let tree=try windowTree(app,dashboard)
            let matches=tree.filter{text($0,kAXRoleAttribute)==kAXButtonRole && labels($0).contains("My filters")}
            return matches.count==1 ? matches[0] : nil
        }
        let expected="chrome-extension://"+installedID+"/1p-filters.html"
        var needsClick=true
        if coldRestart {
            let paneDeadline=ContinuousClock.now.advanced(by:.seconds(15));var ready=false
            let settingsURL="chrome-extension://"+installedID+"/settings.html"
            while ContinuousClock.now<paneDeadline {
                guard ownerReady(app,window:window,url:url,hash:hash),referenceOriginalDashboardURL(urlText(dashboard),installedID:installedID) else { throw DiscoveryError.refused("fresh cold dashboard before pane selection") }
                let tree=try windowTree(app,dashboard)
                let filters=tree.filter{text($0,kAXRoleAttribute)=="AXWebArea" && urlText($0)==expected}
                if filters.count==1 {
                    // The original dashboard restores its last pane. Clicking an already
                    // selected navigation button does not reload or focus CodeMirror.
                    if editorField(app,window:window,iframe:filters[0],url:url,hash:hash) != nil { needsClick=false;ready=true;break }
                } else if filters.isEmpty,tree.filter({text($0,kAXRoleAttribute)=="AXWebArea" && urlText($0)==settingsURL}).count==1 {
                    ready=true;break
                }
                await pause(100)
            }
            guard ready else { throw DiscoveryError.timeout("cold original dashboard pane and editor focus") }
            actions.append(["name":"Cold My filters pane selection","clicked":needsClick,"pid":app.processIdentifier,"readOnly":!needsClick])
        }
        if needsClick {
            guard let target=try button(),let bf=rect(target) else { throw DiscoveryError.refused("actual original My filters button") }
            try await clickSourceControl(app,window:window,url:url,hash:hash,name:"Open original My filters",captureName:prefix+"-options",
                                         point:CGPoint(x:bf.midX,y:bf.midY),pageButton:true,resolve:button)
        }
        let deadline=ContinuousClock.now.advanced(by:.seconds(15));var filterArea:AXUIElement?
        while ContinuousClock.now<deadline {
            guard ownerReady(app,window:window,url:url,hash:hash) else { throw DiscoveryError.refused("fresh My filters owner") }
            let tree=try windowTree(app,dashboard)
            let areas=tree.filter{text($0,kAXRoleAttribute)=="AXWebArea" && urlText($0)==expected}
            if areas.count==1,let wf=rect(window),let frame=rect(areas[0]),wf.contains(frame),frame.width>=300,frame.height>=200 {
                let contents=try windowTree(app,areas[0])
                let applies=contents.filter{text($0,kAXRoleAttribute)==kAXButtonRole && labels($0).contains("Apply changes")}
                if applies.count==1 { filterArea=areas[0];break }
            }
            await pause(150)
        }
        guard let filterArea else { throw DiscoveryError.timeout("actual original My filters iframe") }
        extensionIdentity["myFiltersURL"]=urlText(filterArea)
        try extensionCheck(true,prefix+"-my-filters-open")
        try snapshot(app,prefix+"-my-filters");try await capture(app,prefix+"-my-filters",target:window,extensionImage:true)
        let ax=AXUIElementCreateApplication(app.processIdentifier)
        guard let raw=attribute(ax,kAXFocusedUIElementAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { throw DiscoveryError.refused("focused original filter editor") }
        let field=unsafeBitCast(raw,to:AXUIElement.self)
        var current=field,seen:[AXUIElement]=[],roles:[String]=[],reachesFrame=false
        for _ in 0..<32 {
            var pid:pid_t=0
            guard !seen.contains(where:{CFEqual($0,current)}),AXUIElementGetPid(current,&pid) == .success,pid==app.processIdentifier else { break }
            seen.append(current);roles.append(text(current,kAXRoleAttribute))
            if CFEqual(current,filterArea) { reachesFrame=true;break }
            guard let raw=attribute(current,kAXParentAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { break }
            current=unsafeBitCast(raw,to:AXUIElement.self)
        }
        var settable=DarwinBoolean(false)
        let settableStatus=AXUIElementIsAttributeSettable(field,kAXValueAttribute as CFString,&settable)
        let role=text(field,kAXRoleAttribute),enabled=enabledEvidence(field)
        let focused=attribute(field,kAXFocusedAttribute) as? Bool == true
        actions.append(["name":"Original filter editor focus probe","role":role,"lineageRoles":roles,"reachesMyFiltersFrame":reachesFrame,
                        "frame":frameEvidence(field),"enabled":enabled,"focused":focused,"DOMIdentifier":text(field,"AXDOMIdentifier"),
                        "valueSettableStatus":settableStatus.rawValue,"valueSettable":settable.boolValue,
                        "valueCharacters":text(field,kAXValueAttribute).count,"readOnly":true])
        guard ownerReady(app,window:window,url:url,hash:hash),urlText(filterArea)==expected,reachesFrame,focused,
              [kAXTextAreaRole,kAXTextFieldRole].contains(role),enabled["isBoolean"] as? Bool == true,enabled["boolean"] as? Bool == true else {
            throw DiscoveryError.refused("original My filters focused editable control")
        }
        extensionIdentity["filterEditorFocused"]=true;extensionIdentity["filterEditorRole"]=role
        try extensionCheck(true,prefix+"-filter-editor-focused")
    }
    @MainActor static func originalOptions(_ app:NSRunningApplication,window:AXUIElement,url:URL,hash:String,coldRestart:Bool=false) async throws {
        let prefix=coldRestart ? "original-cold" : "original",restoredCapture=coldRestart ? "original-cold-restored" : "original-restored"
        let scroll=try await reveal(app,window:window,url:url,hash:hash,name:"original installed row") { try originalRow(app,window:window)?.root }
        guard let row=try originalRow(app,window:window),let rf=rect(row.root),let lf=rect(row.label),let tf=rect(row.toggle),
              let vf=rect(scroll),let wf=rect(window),let point=referenceOriginalRowPoint(row:rf,label:lf,toggle:tf,viewport:vf,window:wf) else {
            throw DiscoveryError.refused("visible exact original row away from toggle")
        }
        try extensionCheck(true,coldRestart ? "cold-restored-original-row-visible" : "restored-original-row-visible")
        try snapshot(app,restoredCapture);try await capture(app,restoredCapture,target:window,extensionImage:coldRestart)
        if !coldRestart { try check(true,"original-install-restored") }
        try await clickSourceControl(app,window:window,url:url,hash:hash,name:"Open original extension details",captureName:restoredCapture,point:point) {
            guard let fresh=try originalRow(app,window:window),CFEqual(fresh.label,row.label),CFEqual(fresh.toggle,row.toggle),
                  let r=rect(fresh.root),let l=rect(fresh.label),let t=rect(fresh.toggle),let v=rect(scroll),let w=rect(window),
                  referenceOriginalRowPoint(row:r,label:l,toggle:t,viewport:v,window:w)==point else { return nil }
            return fresh.root
        }
        func detailsID() throws -> String? {
            let tree=try windowTree(app,window)
            let values=tree.filter{[kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute))}.map{text($0,kAXValueAttribute)}
            guard values.contains("uBlock Origin"),values.contains("Version 1.77.4 · Unpacked"),values.contains("Extension options") else { return nil }
            let ids=values.filter{$0.range(of:"^ID [a-p]{32}$",options:.regularExpression) != nil}.map{String($0.dropFirst(3))}
            return ids.count == 1 ? ids[0] : nil
        }
        let deadline=ContinuousClock.now.advanced(by:.seconds(15));var installedID:String?
        while ContinuousClock.now<deadline { installedID=try detailsID();if installedID != nil { break };await pause() }
        guard let installedID else { throw DiscoveryError.timeout("actual original details and installed ID") }
        if coldRestart {
            guard extensionIdentity["installedID"] as? String==installedID,extensionIdentity["version"] as? String=="1.77.4" else { throw DiscoveryError.refused("same original identity after cold restart") }
        } else { extensionIdentity=["installedID":installedID,"version":"1.77.4","package":"Unpacked","detailsSource":"normal native extension detail view"] }
        try extensionCheck(true,prefix+"-details-open")
        func optionButton() throws -> AXUIElement? {
            guard try detailsID()==installedID else { return nil }
            let tree=try windowTree(app,window)
            let labels=tree.filter{[kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute)) && text($0,kAXValueAttribute)=="Extension options"}
            guard labels.count==1 else { return nil }
            var current=labels[0]
            for _ in 0..<7 {
                let part=nodes(app,roots:[current]);guard lastTraversalComplete else { return nil }
                if part.count>60 || CFEqual(current,window) { return nil }
                let buttons=part.filter{text($0,kAXRoleAttribute)==kAXButtonRole && self.labels($0).contains("Open")}
                if buttons.count==1,let bf=rect(buttons[0]),let lf=rect(labels[0]),abs(bf.midY-lf.midY)<24 { return buttons[0] }
                guard let raw=attribute(current,kAXParentAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { return nil }
                current=unsafeBitCast(raw,to:AXUIElement.self)
            }
            return nil
        }
        let optionsViewport=try await reveal(app,window:window,url:url,hash:hash,name:"original Extension options",resolve:optionButton)
        guard let button=try optionButton(),let bf=rect(button),let viewport=rect(optionsViewport),viewport.insetBy(dx:1,dy:1).contains(bf) else {
            throw DiscoveryError.refused("visible original options button")
        }
        try snapshot(app,prefix+"-details");try await capture(app,prefix+"-details",target:window,extensionImage:true)
        try extensionCheck(true,prefix+"-options-control-visible")
        try await clickSourceControl(app,window:window,url:url,hash:hash,name:"Open original extension options",captureName:prefix+"-details",
                                     point:CGPoint(x:bf.midX,y:bf.midY),resolve:optionButton)
        if !coldRestart { try await completeReferenceWelcome(app,url:url,hash:hash) }
        let applicationAX=AXUIElementCreateApplication(app.processIdentifier)
        let roleOwnerDeadline=ContinuousClock.now.advanced(by:.seconds(5))
        var applicationPID:pid_t=0,roleOwnerReady=false,roleOwnerAttempts=0
        var focusedStatus:AXError = .failure,pidStatus:AXError = .failure
        while ContinuousClock.now<roleOwnerDeadline {
            roleOwnerAttempts+=1
            var focusedRaw:CFTypeRef?
            focusedStatus=AXUIElementCopyAttributeValue(applicationAX,kAXFocusedWindowAttribute as CFString,&focusedRaw)
            if focusedStatus == .success,let focusedRaw,CFGetTypeID(focusedRaw)==AXUIElementGetTypeID() {
                let focusedWindow=unsafeBitCast(focusedRaw,to:AXUIElement.self)
                pidStatus=AXUIElementGetPid(applicationAX,&applicationPID)
                if ownerReady(app,window:focusedWindow,url:url,hash:hash),pidStatus == .success,applicationPID==app.processIdentifier {
                    roleOwnerReady=true;break
                }
            }
            await pause(50)
        }
        actions.append(["name":"Normal application role owner readiness","coldRestart":coldRestart,"attempts":roleOwnerAttempts,
                        "ready":roleOwnerReady,"focusedStatus":focusedStatus.rawValue,"pidStatus":pidStatus.rawValue,
                        "pid":app.processIdentifier,"frontmostPID":NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1,
                        "active":app.isActive,"readOnly":true])
        guard roleOwnerReady else { throw DiscoveryError.timeout("fresh matching application role owner") }
        var applicationRole:CFTypeRef?
        let roleStatus=AXUIElementCopyAttributeValue(applicationAX,kAXRoleAttribute as CFString,&applicationRole)
        let roleValue=applicationRole as? String ?? ""
        actions.append(["name":coldRestart ? "Cold application accessibility role query" : "Normal application accessibility role query","method":"AXUIElementCopyAttributeValue",
                        "attribute":kAXRoleAttribute,"status":roleStatus.rawValue,"value":roleValue,"pid":applicationPID,
                        "readOnly":true,"permissionRequested":false])
        try extensionCheck(roleStatus == .success && roleValue==kAXApplicationRole,coldRestart ? "normal-cold-application-role-query" : "normal-application-role-query")
        let optionsDeadline=ContinuousClock.now.advanced(by:.seconds(20));var optionsWindow:AXUIElement?,webArea:AXUIElement?
        let wanted=["Filter lists","My filters","Trusted sites"]
        func dashboardVisible(_ area:AXUIElement,window:AXUIElement,windowID:CGWindowID? = nil) throws -> Bool {
            guard ownerReady(app,window:window,url:url,hash:hash),referenceOriginalDashboardURL(urlText(area),installedID:installedID),
                  let wf=rect(window),let frame=rect(area),frame.size.width>=300,frame.size.height>=200,wf.contains(frame) else { return false }
            let dashboard=try windowTree(app,area)
            let navigation=dashboard.filter{text($0,kAXRoleAttribute)==kAXButtonRole}.flatMap(labels)
            guard wanted.allSatisfy({navigation.contains($0)}) else { return false }
            let point=CGPoint(x:frame.midX,y:frame.midY)
            let infos=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
            let candidates=infos.compactMap { info -> ReferenceWindowCandidate? in
                guard let bounds=info[kCGWindowBounds as String] as? NSDictionary,let bounds=CGRect(dictionaryRepresentation:bounds),
                      let pid=info[kCGWindowOwnerPID as String] as? NSNumber,let identifier=info[kCGWindowNumber as String] as? NSNumber,
                      let layer=info[kCGWindowLayer as String] as? NSNumber,let alpha=info[kCGWindowAlpha as String] as? NSNumber else { return nil }
                return ReferenceWindowCandidate(layer:layer.intValue,pid:pid.int32Value,windowID:identifier.uint32Value,frame:bounds,alpha:alpha.doubleValue)
            }
            guard let top=referenceNormalWindowAtPoint(candidates,point:point),top.pid==app.processIdentifier,
                  windowID.map({$0==top.windowID}) ?? (abs(top.frame.minX-wf.minX)<=1 && abs(top.frame.minY-wf.minY)<=1 && abs(top.frame.width-wf.width)<=1 && abs(top.frame.height-wf.height)<=1) else { return false }
            var hit:AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,var current=hit else { return false }
            var seen:[AXUIElement]=[]
            for _ in 0..<32 {
                var pid:pid_t=0
                guard !seen.contains(where:{CFEqual($0,current)}),AXUIElementGetPid(current,&pid) == .success,pid==app.processIdentifier else { break }
                seen.append(current)
                if CFEqual(current,area) { return true }
                guard let raw=attribute(current,kAXParentAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { break }
                current=unsafeBitCast(raw,to:AXUIElement.self)
            }
            return false
        }
        while ContinuousClock.now<optionsDeadline {
            let appAX=AXUIElementCreateApplication(app.processIdentifier)
            if let raw=attribute(appAX,kAXFocusedWindowAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() {
                let focused=unsafeBitCast(raw,to:AXUIElement.self)
                if ownerReady(app,window:focused,url:url,hash:hash) {
                    let tree=try windowTree(app,focused)
                    let areas=tree.filter{ text($0,kAXRoleAttribute)=="AXWebArea" && referenceOriginalDashboardURL(urlText($0),installedID:installedID) }
                    if areas.count==1,!tree.flatMap(labels).contains("Where are you coming from?"),
                       try dashboardVisible(areas[0],window:focused) {
                        optionsWindow=focused;webArea=areas[0];break
                    }
                }
            }
            await pause(200)
        }
        guard let optionsWindow,let webArea else { throw DiscoveryError.timeout("focused visible original dashboard WebArea") }
        try snapshot(app,prefix+"-options");try await capture(app,prefix+"-options",target:optionsWindow,extensionImage:true)
        guard let optionsCapture=extensionImages.last,let windowID=optionsCapture["ownedWindowID"] as? CGWindowID,
              try dashboardVisible(webArea,window:optionsWindow,windowID:windowID) else { throw DiscoveryError.refused("original dashboard changed during capture") }
        if coldRestart { extensionIdentity["coldOptionsOwnedWindowID"]=windowID;extensionIdentity["coldOptionsURL"]=urlText(webArea) }
        else {
            extensionIdentity["optionsURL"]=urlText(webArea);extensionIdentity["webAreaFrame"]=frameEvidence(webArea)
            extensionIdentity["dashboardControls"]=wanted;extensionIdentity["webAreaHitMatched"]=true
            extensionIdentity["optionsOwnedWindowID"]=windowID
        }
        try extensionCheck(true,prefix+"-options-open")
        try await originalFilterControls(app,window:optionsWindow,dashboard:webArea,installedID:installedID,url:url,hash:hash,coldRestart:coldRestart)
        if coldRestart {
            let fixture=try controlledFixture(),expected="chrome-extension://"+installedID+"/1p-filters.html"
            let areas=try windowTree(app,webArea).filter{text($0,kAXRoleAttribute)=="AXWebArea" && urlText($0)==expected}
            guard areas.count==1,try applyButton(app,iframe:areas[0],enabled:false) != nil,
                  try await copiedEditor(app,window:optionsWindow,iframe:areas[0],url:url,hash:hash)==fixture.rules.trimmingCharacters(in:.whitespacesAndNewlines) else {
                throw DiscoveryError.refused("saved original rules after full normal restart")
            }
            extensionIdentity["coldRulesSHA256"]=extensionIdentity["controlledRulesSHA256"]
            try snapshot(app,"original-cold-rules-restored");try await capture(app,"original-cold-rules-restored",target:optionsWindow,extensionImage:true)
            try extensionCheck(true,"original-cold-rules-restored")
            try await observeFixture("restarted",fixture:fixture,app:app,url:url,hash:hash,installedID:installedID)
        } else { try await causalFiltering(app,settings:window,installedID:installedID,url:url,hash:hash) }
    }
    @MainActor static func installUIAbsent(_ app:NSRunningApplication,window:AXUIElement) throws -> Bool {
        let tree = try windowTree(app,window)
        return !tree.contains { element in
            labels(element).contains { $0 == "Add “uBlock Origin”?" || $0 == "Couldn't add the extension" } ||
                text(element,kAXRoleAttribute) == kAXButtonRole && labels(element).contains { ["Add Extension","Adding…"].contains($0) }
        }
    }
    @MainActor static func originalInstall(_ app: NSRunningApplication, url: URL, hash: String) async throws {
        let window = try await manager(app, url: url, hash: hash)
        try check(actions.suffix(2).count == 2, "extensions-menu-actionable")
        try snapshot(app,"extensions-before"); try await capture(app,"extensions-before",target:window)
        try check(true,"extension-manager-open")
        let before = try windowTree(app,window)
        try check(!before.flatMap(labels).contains(where: { $0.contains("1.77.4") }),"original-package-not-already-present")
        let headings = before.filter { [kAXTextAreaRole,kAXStaticTextRole].contains(text($0,kAXRoleAttribute)) && labels($0).contains("Extensions") }
        guard headings.count == 1 else { throw DiscoveryError.refused("unique Extensions heading") }
        let headingFrame = frameEvidence(headings[0])
        let center = (headingFrame["y"] as? Double ?? -.infinity) + (headingFrame["height"] as? Double ?? 0)/2
        let more = before.filter { element in
            guard text(element,kAXRoleAttribute) == kAXButtonRole && labels(element).contains("More") else { return false }
            let frame = frameEvidence(element)
            let y = (frame["y"] as? Double ?? .infinity) + (frame["height"] as? Double ?? 0)/2
            return abs(y-center) <= 12 && (frame["x"] as? Double ?? -.infinity) > (headingFrame["x"] as? Double ?? .infinity)
        }
        guard more.count == 1, focusMatches(app,window) else { throw DiscoveryError.refused("unique live Extensions More") }
        func rect(_ values:[String:Any]) -> CGRect? {
            guard let x=values["x"] as? Double,let y=values["y"] as? Double,
                  let width=values["width"] as? Double,let height=values["height"] as? Double else { return nil }
            return CGRect(x:x,y:y,width:width,height:height)
        }
        guard let buttonFrame=rect(frameEvidence(more[0])),let windowFrame=rect(frameEvidence(window)),
              let morePoint=referenceOwnedButtonCenter(button:buttonFrame,window:windowFrame) else { throw DiscoveryError.refused("owned More popup point") }
        guard popupMenu(app,at:morePoint) == nil else { throw DiscoveryError.refused("preexisting popup") }
        try await clickExtensionsMore(app,window:window,url:url,hash:hash)
        observePopupFocus(app,window:window,more:more[0],url:url,hash:hash)
        await pause(150); try snapshot(app,"unpacked-menu")
        let popupDeadline = ContinuousClock.now.advanced(by:.seconds(3))
        var popup:AXUIElement?
        while ContinuousClock.now < popupDeadline { popup = popupMenu(app,at:morePoint);if popup != nil { break };await pause() }
        guard let popup else { throw DiscoveryError.refused("new visible More popup menu") }
        let menuItems=nodes(app,roots:[popup]).filter { text($0,kAXRoleAttribute) == kAXMenuItemRole }
        let items=menuItems.filter { text($0,kAXTitleAttribute) == "Load Unpacked Extension…" }
        guard lastTraversalComplete,menuItems.count == 2,
              Set(menuItems.map { text($0,kAXTitleAttribute) }) == Set(["Add from a Link…","Load Unpacked Extension…"]),
              items.count == 1 else { throw DiscoveryError.refused("unique Load Unpacked within source-backed More popup") }
        try press(items[0],app:app,name:"Load Unpacked Extension…",expectedURL:url,expectedHash:hash)
        try check(true,"load-unpacked-menu")
        let deadline = ContinuousClock.now.advanced(by:.seconds(15))
        var panel: AXUIElement?
        while ContinuousClock.now < deadline { panel = picker(app); if panel != nil { break }; await pause() }
        try snapshot(app,"ordinary-picker")
        guard let panel, focusMatches(app,panel) else { throw DiscoveryError.refused("owned ordinary folder picker") }
        try await capture(app,"ordinary-picker",target:panel);try check(true,"ordinary-folder-picker")
        try keyboard(5,flags:[.maskCommand,.maskShift],app:app,url:url,hash:hash,window:panel)
        let goDeadline = ContinuousClock.now.advanced(by:.seconds(5))
        var goInput:FolderInput?,lastReadinessError:String?
        while ContinuousClock.now < goDeadline {
            do { goInput=try goToFolderInput(app,panel:panel) } catch { lastReadinessError=String(describing:error) }
            if goInput != nil { break };await pause()
        }
        if goInput == nil {
            actions.append(["name":"GoToFolder last readiness rejection","error":lastReadinessError as Any? ?? NSNull()])
            observePickerFocus(app,panel:panel,url:url,hash:hash)
            await captureDisposableDisplay("GoToFolder-readiness-failure")
            try snapshot(app,"GoToFolder-readiness-failure")
        }
        guard let input=goInput else { throw DiscoveryError.refused("ordinary GoToFolder readiness") }
        let field=input.field
        let focusWindow=try validateFolderInput(app,panel:panel,input:input)
        var fieldPID:pid_t = 0;var settable = DarwinBoolean(false)
        guard app.bundleURL?.standardizedFileURL == url.standardizedFileURL,let executable = app.executableURL,(try self.hash(executable)) == hash,
              AXUIElementGetPid(field,&fieldPID) == .success,fieldPID == app.processIdentifier,focusMatches(app,focusWindow),
              AXUIElementIsAttributeSettable(field,kAXValueAttribute as CFString,&settable) == .success,settable.boolValue else { throw DiscoveryError.refused("owned GoToFolder path input") }
        let immediateWindow=try validateFolderInput(app,panel:panel,input:input)
        guard focusMatches(app,immediateWindow),AXUIElementSetAttributeValue(field,kAXValueAttribute as CFString,originalFolder.path as CFString) == .success,
              text(field,kAXValueAttribute) == originalFolder.path else { throw DiscoveryError.refused("GoToFolder path write") }
        actions.append(["name":"set-owned-GoToFolder-path","pid":fieldPID,"path":originalFolder.path])
        try snapshot(app,"original-folder-input")
        let returnWindow=try validateFolderInput(app,panel:panel,input:input)
        guard text(field,kAXValueAttribute) == originalFolder.path else { throw DiscoveryError.refused("GoToFolder path before Return") }
        try keyboard(36,app:app,url:url,hash:hash,window:returnWindow,field:field)
        await pause(500)
        guard let freshPanel = picker(app),focusMatches(app,freshPanel) else { throw DiscoveryError.refused("fresh ordinary picker") }
        let selects = try windowTree(app,freshPanel).filter { text($0,kAXRoleAttribute) == kAXButtonRole && labels($0).contains("Select") }
        guard selects.count == 1 else { throw DiscoveryError.refused("unique native Select") }
        try press(selects[0],app:app,name:"Select original folder",expectedURL:url,expectedHash:hash,contextWindow:freshPanel)
        let promptDeadline = ContinuousClock.now.advanced(by:.seconds(20))
        var prompt:OriginalPrompt?
        while ContinuousClock.now < promptDeadline { prompt = try originalPrompt(app,window:window);if prompt != nil { break };await pause() }
        try snapshot(app,"original-permissions")
        actions.append(["name":"Original prompt final match observation","evidence":lastPromptMatch])
        try await capture(app,"original-permissions",target:window)
        try check(prompt != nil,"unchanged-original-folder-selected")
        try check(!permissionTexts.isEmpty,"original-permission-prompt")
        guard let freshPrompt=try originalPrompt(app,window:window),focusMatches(app,window) else { throw DiscoveryError.refused("fresh original named permission dialog") }
        try await clickOriginalAdd(app,window:window,expected:freshPrompt,url:url,hash:hash)
        let installDeadline = ContinuousClock.now.advanced(by:.seconds(30))
        var installed = false
        while ContinuousClock.now < installDeadline {
            installed = try originalInstalled(app,window:window)
            if installed { if try installUIAbsent(app,window:window) { break } }
            installed = false;await pause()
        }
        try snapshot(app,"original-installed");try await capture(app,"original-installed",target:window)
        try check(installed,"original-install-completed")
    }
    @MainActor static func shutdown(_ app: NSRunningApplication) async -> Bool {
        if app.isTerminated { return false }
        let accepted = app.terminate()
        for _ in 0..<100 { if app.isTerminated { return accepted }; await pause() }
        _ = app.forceTerminate()
        for _ in 0..<30 { if app.isTerminated { break }; await pause() }
        return false
    }
    @MainActor static func run(_ url: URL, expectedHash: String) async throws {
        try check(AXIsProcessTrusted() && CGPreflightScreenCaptureAccess(), "preexisting-access")
        try check(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "normal-motion")
        try check(NSRunningApplication.runningApplications(withBundleIdentifier: "com.ardia.browser").isEmpty,
                  "fresh-process-context")
        let beforeAX = AXIsProcessTrusted(), beforeScreen = CGPreflightScreenCaptureAccess()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true; configuration.promptsUserIfNeeded = false
        configuration.environment = ["DO_NOT_TRACK": "1", "ARDIA_TELEMETRY": "0"]
        var app: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                if let app { continuation.resume(returning: app) }
                else { continuation.resume(throwing: error ?? DiscoveryError.refused("launch failed")) }
            }
        }
        guard let executable = app.executableURL else { throw DiscoveryError.refused("missing executable") }
        try check(app.bundleURL?.standardizedFileURL == url.standardizedFileURL &&
                  app.bundleIdentifier == "com.ardia.browser" && (try hash(executable)) == expectedHash, "matching-app")
        application = app
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        var setupWindow: AXUIElement?
        while ContinuousClock.now < deadline && !app.isTerminated {
            let matching = nodes(app).filter { text($0, kAXRoleAttribute) == kAXWindowRole }.filter { window in
                nodes(app, roots: [window]).contains { text($0, kAXRoleAttribute) == kAXTextAreaRole && labels($0).contains("Where are you coming from?") }
            }
            if matching.count == 1 { setupWindow = matching[0]; break }
            await pause()
        }
        try snapshot(app, "source-setup")
        try check(setupWindow != nil && app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
                  "first-run-source-screen")
        try await capture(app, "source-setup", target: setupWindow)
        let parents = nodes(app).filter {
            text($0, kAXRoleAttribute) == kAXMenuBarItemRole && labels($0).contains("Ardia")
        }
        guard parents.count == 1 else { throw DiscoveryError.refused("unique native Ardia menu") }
        try press(parents[0], app: app, name: "open-native-app-menu", expectedURL: url, expectedHash: expectedHash)
        await pause(150)
        try snapshot(app, "native-app-menu")
        let freshParents = nodes(app).filter { text($0, kAXRoleAttribute) == kAXMenuBarItemRole && labels($0).contains("Ardia") }
        guard freshParents.count == 1 else { throw DiscoveryError.refused("fresh unique native Ardia menu") }
        let items = nodes(app, roots: freshParents).filter {
            text($0, kAXRoleAttribute) == kAXMenuItemRole && ["Settings…", "Settings..."].contains(text($0, kAXTitleAttribute))
        }
        guard items.count == 1 else { throw DiscoveryError.refused("unique native Settings menu item") }
        // Re-resolved live menu item; never translate absent AXEnabled into true.
        try press(items[0], app: app, name: "open-normal-settings", expectedURL: url, expectedHash: expectedHash)
        try check(actions.count == 2, "settings-menu-actionable")
        let settingsDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        var settingsWindow: AXUIElement?
        while ContinuousClock.now < settingsDeadline && !app.isTerminated {
            let tree = nodes(app)
            let windows = tree.filter { text($0, kAXRoleAttribute) == kAXWindowRole && text($0, kAXTitleAttribute) == "Settings" }.filter { window in
                nodes(app, roots: [window]).contains { element in
                    [kAXTextAreaRole, kAXStaticTextRole, kAXButtonRole].contains(text(element, kAXRoleAttribute)) && labels(element).contains("General") ||
                    text(element, kAXSubroleAttribute) == kAXSearchFieldSubrole
                }
            }
            if windows.count == 1 { settingsWindow = windows[0]; break }
            await pause()
        }
        try snapshot(app, "normal-settings")
        try check(settingsWindow != nil, "normal-settings-open")
        try await capture(app, "normal-settings", target: settingsWindow)
        try check(images.count == 2, "settings-capture")
        try await originalInstall(app,url:url,hash:expectedHash)
        try check(await shutdown(app) && app.isTerminated,"normal-first-shutdown")
        app = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at:url,configuration:configuration) { app,error in
                if let app { continuation.resume(returning:app) }
                else { continuation.resume(throwing:error ?? DiscoveryError.refused("normal relaunch")) }
            }
        }
        guard let relaunchedExecutable = app.executableURL else { throw DiscoveryError.refused("relaunch executable") }
        try check(app.bundleURL?.standardizedFileURL == url.standardizedFileURL && app.bundleIdentifier == "com.ardia.browser" &&
                  (try hash(relaunchedExecutable)) == expectedHash,"matching-relaunch")
        application = app
        let restored = try await manager(app,url:url,hash:expectedHash)
        let restoreDeadline = ContinuousClock.now.advanced(by:.seconds(20))
        var restoredOriginal = false
        while ContinuousClock.now < restoreDeadline {
            restoredOriginal = try originalInstalled(app,window:restored)
            if restoredOriginal { break };await pause()
        }
        guard restoredOriginal else { throw DiscoveryError.timeout("original restored model") }
        try await originalOptions(app,window:restored,url:url,hash:expectedHash)
        let rulesPID=app.processIdentifier
        try extensionCheck(await shutdown(app) && app.isTerminated,"original-rules-normal-quit")
        guard NSRunningApplication.runningApplications(withBundleIdentifier:"com.ardia.browser").isEmpty else { throw DiscoveryError.refused("previous original-rules process remains") }
        app = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at:url,configuration:configuration) { running,error in
                if let running { continuation.resume(returning:running) }
                else { continuation.resume(throwing:error ?? DiscoveryError.refused("original rules cold relaunch")) }
            }
        }
        application=app
        guard let coldExecutable=app.executableURL else { throw DiscoveryError.refused("cold relaunch executable") }
        try extensionCheck(app.processIdentifier>0 && app.processIdentifier != rulesPID &&
            app.bundleURL?.standardizedFileURL==url.standardizedFileURL && app.bundleIdentifier=="com.ardia.browser" &&
            (try hash(coldExecutable))==expectedHash,"original-rules-normal-relaunch")
        extensionIdentity["rulesProcessID"]=rulesPID;extensionIdentity["coldProcessID"]=app.processIdentifier
        actions.append(["name":"Normal original rules cold relaunch","oldPID":rulesPID,"newPID":app.processIdentifier,"oldTerminated":true,
                        "method":"NSWorkspace.openApplication","launchArguments":[],"executableSHA256":expectedHash])
        let coldSettings=try await manager(app,url:url,hash:expectedHash)
        let coldRestoreDeadline=ContinuousClock.now.advanced(by:.seconds(20));var coldOriginal=false
        while ContinuousClock.now<coldRestoreDeadline {
            coldOriginal=try originalInstalled(app,window:coldSettings)
            if coldOriginal { break };await pause()
        }
        guard coldOriginal else { throw DiscoveryError.timeout("cold original restored model") }
        try await originalOptions(app,window:coldSettings,url:url,hash:expectedHash,coldRestart:true)
        try check(AXIsProcessTrusted() == beforeAX && CGPreflightScreenCaptureAccess() == beforeScreen, "permission-unchanged")
        let normal = await shutdown(app)
        try check(normal && app.isTerminated, "normal-shutdown")
    }
    @MainActor static func main() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GITHUB_ACTIONS"] == "true", environment["RUNNER_OS"] == "macOS", environment["RUNNER_ENVIRONMENT"] == "github-hosted",
              let path = environment["ALCOVE_REFERENCE_APP"], let output = environment["ALCOVE_REFERENCE_OUTPUT"],
              let expectedHash = environment["ALCOVE_REFERENCE_EXEC_SHA256"], let folder = environment["ALCOVE_REFERENCE_ORIGINAL_FOLDER"],
              let fixturePath=environment["ALCOVE_REFERENCE_FIXTURE_STATE"] else { exit(64) }
        let appURL = URL(fileURLWithPath: path).standardizedFileURL
        evidence = URL(fileURLWithPath: output, isDirectory: true).standardizedFileURL
        originalFolder = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        fixtureState=URL(fileURLWithPath:fixturePath).standardizedFileURL
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        Task { @MainActor in
            var errorText: String?
            if CommandLine.arguments.dropFirst().elementsEqual(["--cleanup"]) {
                var results: [[String: Any]] = []
                for app in NSWorkspace.shared.runningApplications where app.bundleURL?.standardizedFileURL == appURL {
                    if let executable = app.executableURL, (try? hash(executable)) == expectedHash {
                        let normal = await shutdown(app)
                        results.append(["pid": app.processIdentifier, "normal": normal, "terminated": app.isTerminated])
                    }
                }
                let remaining = results.filter { ($0["terminated"] as? Bool) != true }.count
                do { try JSONSerialization.data(withJSONObject: ["matchedBefore": results.count, "remaining": remaining, "results": results], options: [.prettyPrinted, .sortedKeys])
                        .write(to: evidence.appendingPathComponent("cleanup.json"), options: .atomic) }
                catch { print("FAIL: cleanup evidence write", error); exit(2) }
                exit(remaining == 0 ? 0 : 1)
            }
            do { try await run(appURL, expectedHash: expectedHash) }
            catch {
                errorText = String(describing: error); print("FAIL:", error)
                if let app = application, !app.isTerminated {
                    try? snapshot(app,"failure")
                    let ax=AXUIElementCreateApplication(app.processIdentifier)
                    if let raw=attribute(ax,kAXFocusedWindowAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() {
                        let focused=unsafeBitCast(raw,to:AXUIElement.self)
                        try? await capture(app,"failure",target:focused,extensionImage:true)
                    }
                }
            }
            var cleanupTerminated = true
            if let app = application, !app.isTerminated { _ = await shutdown(app); cleanupTerminated = app.isTerminated }
            let result: [String: Any] = ["checks": checks, "error": errorText as Any? ?? NSNull(), "images": images,
                "snapshots": snapshots, "actions": actions, "diagnosticImages": diagnosticImages,
                "extensionChecks":extensionChecks,"extensionImages":extensionImages,"extensionIdentity":extensionIdentity, "permissionTexts": permissionTexts, "introFlowQualified": false, "originalUBOQualified": false, "ownedPID": application?.processIdentifier ?? -1,
                "cleanupTerminated": cleanupTerminated, "success": errorText == nil && cleanupTerminated,
                "scope": "Normally signed upstream reference ordinary original-uBlock installation, causal filtering and saved-rule cold restart; no general marketplace, private, update delivery or Alcove host qualification"]
            do { try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                    .write(to: evidence.appendingPathComponent("discovery.json"), options: .atomic) }
            catch { print("FAIL: evidence write", error); exit(2) }
            exit(errorText == nil && cleanupTerminated ? 0 : 1)
        }
        NSApplication.shared.run()
    }
}
