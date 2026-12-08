import AppKit
import BrowserCore

@MainActor struct BrowserAutofillPrompt {
    typealias Target = EnginePermissionTarget<NSWindow>
    static func makeAlert(_ prompt: EngineAutofillPrompt, profileName: String?) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: prompt.accept).keyEquivalent = ""
        alert.addButton(withTitle: prompt.decline).keyEquivalent = ""
        alert.window.defaultButtonCell = nil
        var sections = ["Site: " + prompt.origin]
        if let profileName, !profileName.isEmpty { sections.append("Profile: " + profileName) }
        if !prompt.lines.isEmpty { sections.append(prompt.lines.joined(separator: "\n")) }
        if !prompt.changes.isEmpty {
            let newHeading = prompt.newLabel.isEmpty ? "New values" : prompt.newLabel
            let oldHeading = prompt.oldLabel.isEmpty ? "Previous values" : prompt.oldLabel
            sections.append(newHeading + "\n" + prompt.changes.map(\.newValue).filter { !$0.isEmpty }.joined(separator: "\n"))
            sections.append(oldHeading + "\n" + prompt.changes.map(\.oldValue).filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        if !prompt.footer.isEmpty { sections.append(prompt.footer) }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 220))
        scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false; text.isSelectable = true; text.isRichText = false
        text.font = .systemFont(ofSize: 13); text.textContainerInset = NSSize(width: 10, height: 10)
        text.isHorizontallyResizable = false; text.isVerticallyResizable = true
        text.autoresizingMask = [.width]; text.textContainer?.widthTracksTextView = true
        text.string = sections.joined(separator: "\n\n")
        text.setAccessibilityLabel("Requesting site, browser profile and autofill details")
        scroll.documentView = text; alert.accessoryView = scroll
        return alert
    }
    static func present(_ prompt: EngineAutofillPrompt, target: Target,
                        answer: @escaping @MainActor (EngineAutofillChoice) -> Void) -> (@MainActor () -> Void)? {
        guard !EngineNativeEvents.isDelivering, !target.isPrivate, target.isCurrent(), target.surface.isVisible,
              !target.surface.isMiniaturized, target.surface.attachedSheet == nil, target.isCurrent() else { return nil }
        let alert = makeAlert(prompt, profileName: target.profileName), window = target.surface
        // Constructing the alert may reenter AppKit. Preserve the same request
        // and surface through the final gate before showing its sheet.
        guard target.isCurrent(), window.attachedSheet == nil, target.isCurrent() else { return nil }
        alert.beginSheetModal(for: window) { result in
            switch result {
            case .alertSecondButtonReturn: answer(.accept)
            case .alertThirdButtonReturn: answer(.decline)
            default: answer(.dismiss)
            }
        }
        return { [weak window] in
            let sheet = alert.window
            guard let window, sheet.sheetParent === window else { return }
            window.endSheet(sheet, returnCode: .cancel)
        }
    }
}
