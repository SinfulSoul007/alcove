import AppKit
import BrowserCore

@MainActor struct BrowserExtensionConsentPrompt {
    typealias Target = EnginePermissionTarget<NSWindow>
    var present:(EngineExtensionConsentRequest,Target,@escaping @MainActor (EngineExtensionConsentChoice) -> Void) -> (@MainActor () -> Void)?
    static func makeAlert(_ request:EngineExtensionConsentRequest,profileName:String) -> NSAlert {
        let alert=NSAlert()
        let action:String
        switch request.kind {
        case .install,.remote:
            alert.messageText="Add Extension?";action="Add Extension"
            alert.informativeText="Review this extension's identity and permission warnings before adding it to this profile."
        case .reEnable:
            alert.messageText="Enable Extension?";action="Enable Extension"
            alert.informativeText="Review the access before enabling this extension again."
        case .permissions:
            alert.messageText="Allow Additional Access?";action="Allow Access"
            alert.informativeText="Review the additional access requested by this extension."
        case .repair:
            alert.messageText="Repair Extension?";action="Repair Extension"
            alert.informativeText="Review the extension and its access before repairing it."
        }
        alert.icon=NSImage(systemSymbolName:"puzzlepiece.extension",accessibilityDescription:"Extension")
        alert.addButton(withTitle:"Cancel").keyEquivalent="\u{1b}"
        alert.addButton(withTitle:action).keyEquivalent=""
        // Isolate the untrusted name from fixed identity labels. Warning text
        // remains exact, including localized formatting, line breaks and repeats.
        let warnings=request.warnings.isEmpty ? "No permission warnings for this request." : request.warnings.map{"• "+$0}.joined(separator:"\n\n")
        alert.accessoryView = details("Profile: \u{2068}"+profileName+"\u{2069}\n\nName: \u{2068}"+request.name+"\u{2069}\nVersion: "+request.version+"\nExtension ID: "+request.extensionID+"\n\nPermission warnings\n\n"+warnings)
        return alert
    }
    static func storeReview(_ package: ExtensionPackage.NativeStoreCRX, profileName: String) -> NSAlert {
        let alert = NSAlert(), manifest = package.manifest
        alert.icon = NSImage(systemSymbolName: "storefront", accessibilityDescription: "Chrome Web Store")
        alert.messageText = "Review Chrome Web Store extension"
        alert.informativeText = "Alcove verified the store signature and listing ID. Chromium will check this package and may ask you to confirm permissions."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Continue Installation").keyEquivalent = ""
        var summary = "Profile: \u{2068}\(profileName)\u{2069}\n\nName: \u{2068}\(manifest.name)\u{2069}\nVersion: \(manifest.version)\nExtension ID: \(package.listing.id)"
        for (title, values) in [("Required permissions", manifest.requestedPermissions),
                                ("Website access", manifest.hostPermissions),
                                ("Optional permissions", manifest.optionalPermissions + manifest.optionalHostPermissions)] {
            let items = values.map { "• \u{2068}\($0)\u{2069}" }.joined(separator: "\n")
            summary += "\n\n" + title + "\n" + (items.isEmpty ? "None declared" : items)
        }
        alert.accessoryView = details(summary)
        return alert
    }
    private static func details(_ summary: String) -> NSScrollView {
        let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:460,height:230))
        scroll.hasVerticalScroller=true;scroll.borderType = .bezelBorder
        let text=NSTextView(frame:scroll.bounds)
        text.isEditable=false;text.isSelectable=true;text.isRichText=false
        text.font = .systemFont(ofSize:13);text.textContainerInset=NSSize(width:10,height:10)
        text.isHorizontallyResizable=false;text.isVerticallyResizable=true
        text.autoresizingMask = [.width];text.textContainer?.widthTracksTextView=true
        text.string=summary
        text.setAccessibilityLabel("Extension identity and permission warnings")
        scroll.documentView=text
        return scroll
    }
    static var live:Self {
        Self(present:{request,target,answer in
            guard !EngineNativeEvents.isDelivering,!target.isPrivate,
                  let profileName=target.profileName,!profileName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  target.isCurrent(),target.surface.isVisible,
                  !target.surface.isMiniaturized,target.surface.attachedSheet == nil else{return nil}
            let alert=makeAlert(request,profileName:profileName),window=target.surface
            guard target.isCurrent(),window.isVisible,!window.isMiniaturized,window.attachedSheet == nil else{return nil}
            alert.beginSheetModal(for:window){result in answer(result == .alertSecondButtonReturn ? .install:.cancel)}
            return { [weak window] in
                let sheet=alert.window
                guard let window,sheet.sheetParent === window else{return}
                window.endSheet(sheet,returnCode:.cancel)
            }
        })
    }
}
