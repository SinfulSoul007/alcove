import AppKit
import BrowserCore

@MainActor struct BrowserPermissionPrompt {
    typealias Target = EnginePermissionTarget<NSWindow>
    var present: (EnginePermissionRequest,Target,@escaping @MainActor (EnginePermissionChoice) -> Void) -> (@MainActor () -> Void)?
    static func makeAlert(_ request:EnginePermissionRequest,isPrivate:Bool) -> NSAlert {
        let alert = NSAlert(); alert.messageText = "Website Access"
        let restoringFiles = request.id.hasPrefix("r") && request.permissions == [.fileSystem]
        let savedChoice = !isPrivate && !restoringFiles
        alert.informativeText = restoringFiles ? "Allow this site to reopen files and folders you previously chose. Access is granted for this request." :
            (isPrivate ? "Changes apply only to this private browsing session." : "Allow and Block are saved for this site. You can change site permissions later.")
        alert.addButton(withTitle:"Not Now").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle:savedChoice ? "Allow for This Site" : "Allow").keyEquivalent = ""
        alert.addButton(withTitle:savedChoice ? "Block for This Site" : "Block").keyEquivalent = ""
        let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:440,height:170))
        scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        let text = NSTextView(frame:scroll.bounds)
        text.isEditable = false; text.isSelectable = true; text.isRichText = false
        text.font = .systemFont(ofSize:13); text.textContainerInset = NSSize(width:10,height:10)
        text.isHorizontallyResizable = false; text.isVerticallyResizable = true
        text.autoresizingMask = [.width]; text.textContainer?.widthTracksTextView = true
        text.string = request.origin + "\n\n" + request.permissions.map { "• " + description($0) }.joined(separator:"\n")
        text.setAccessibilityLabel("Requesting site and website access")
        scroll.documentView = text; alert.accessoryView = scroll
        return alert
    }
    static var live: Self {
        Self(present:{ request,target,answer in
            guard !EngineNativeEvents.isDelivering, target.isCurrent(), target.surface.isVisible,
                  !target.surface.isMiniaturized, target.surface.attachedSheet == nil, target.isCurrent() else { return nil }
            let alert = makeAlert(request,isPrivate:target.isPrivate), window = target.surface
            alert.beginSheetModal(for:window) { result in
                switch result {
                case .alertSecondButtonReturn: answer(.allow)
                case .alertThirdButtonReturn: answer(.block)
                default: answer(.dismiss)
                }
            }
            return { [weak window] in
                let sheet = alert.window
                guard let window,sheet.sheetParent === window else { return }
                window.endSheet(sheet,returnCode:.cancel)
            }
        })
    }
    private static func description(_ kind:EnginePermissionKind) -> String {
        switch kind {
        case .camera: return "Use your camera"
        case .microphone: return "Use your microphone"
        case .cameraPanTiltZoom: return "Move and zoom your camera"
        case .location: return "See your location"
        case .notifications: return "Send notifications"
        case .clipboard: return "Read your clipboard"
        case .midi: return "Access MIDI devices, including system-exclusive messages"
        case .multipleDownloads: return "Download multiple files"
        case .localFonts: return "Read installed fonts"
        case .idleDetection: return "Know when you are away from your device"
        case .storageAccess: return "Use cross-site cookies and storage"
        case .windowManagement: return "See and manage your screens and windows"
        case .fileSystem: return "Access files and folders you choose"
        case .keyboardLock: return "Capture keyboard shortcuts"
        case .pointerLock: return "Lock the pointer to this page"
        case .protocolHandler: return "Open links using this site's app handler"
        case .sensors: return "Read device sensors"
        case .localNetwork: return "Connect to devices on your local network"
        case .vr: return "Use virtual reality devices"
        case .ar: return "Use augmented reality devices"
        case .handTracking: return "Track your hand movements"
        case .identityProvider: return "Use this identity provider to sign you in"
        case .webAppInstallation: return "Install this website as an app"
        case .capturedSurfaceControl: return "Control the tab or window you share"
        case .diskQuota: return "Store more website data on your device"
        }
    }
}
