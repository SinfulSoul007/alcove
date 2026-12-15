import AppKit
import BrowserCore

@MainActor private final class SidebarFolderPrompt: NSObject, NSTextFieldDelegate {
    private let alert = NSAlert()
    private let field = NSTextField()
    private let hint = NSTextField(labelWithString: "")
    private let validate: (String) throws -> String

    init(title: String, value: String, action: String, validate: @escaping (String) throws -> String) {
        self.validate = validate
        super.init()
        alert.messageText = title
        alert.informativeText = "Folders organize the pinned tabs in this Space."
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 290, height: 47))
        field.frame = NSRect(x: 0, y: 23, width: 290, height: 24)
        field.placeholderString = "Folder name"
        field.setAccessibilityLabel("Folder name")
        field.setAccessibilityIdentifier("sidebar-folder-name")
        field.stringValue = value
        field.delegate = self
        hint.frame = NSRect(x: 0, y: 0, width: 290, height: 18)
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        accessory.addSubview(field)
        accessory.addSubview(hint)
        alert.accessoryView = accessory
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        refresh()
    }

    func controlTextDidChange(_ notification: Notification) { refresh() }

    @discardableResult private func refresh() -> String? {
        let name: String?
        do {
            name = try validate(field.stringValue)
            hint.stringValue = ""
        } catch SidebarFolderError.duplicate {
            name = nil
            hint.stringValue = "This Space already has a folder with that name."
        } catch {
            name = nil
            hint.stringValue = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Enter a folder name." : "Use 1–80 characters without control characters."
        }
        alert.buttons.first?.isEnabled = name != nil
        field.setAccessibilityHelp(name == nil ? hint.stringValue : nil)
        return name
    }

    func run() -> String? {
        while alert.runModal() == .alertFirstButtonReturn {
            // A different window can add a conflicting name while this dialog is open.
            if let name = refresh() { return name }
        }
        return nil
    }
}

extension BrowserStore {
    private func folderPrompt(title: String, in original: Space, renaming: String? = nil, action: String) -> String? {
        let prompt = SidebarFolderPrompt(title: title, value: renaming ?? "", action: action) { value in
            let current = self.session.spaces.first {
                $0.id == original.id && $0.effectiveProfileID == original.effectiveProfileID
            }
            return try self.uniqueFolderName(value, in: current ?? original, excluding: renaming)
        }
        return prompt.run()
    }

    private func clearFolderNameWarning() {
        if message == SidebarFolderError.invalidName.localizedDescription || message == SidebarFolderError.duplicate.localizedDescription {
            message = nil
        }
    }
    func requestNewTabFolder(in target:UUID? = nil,parent:String? = nil,adding id:UUID? = nil) {
        let spaceID = target ?? space.id
        guard let index = try? requireManagedSpace(spaceID) else {return}
        let owner = session.spaces[index].effectiveProfileID
        let source = id.flatMap {tabID in session.spaces.first(where:{$0.tabs.contains(where:{$0.id == tabID})})?.id}
        guard let name = folderPrompt(title: parent == nil ? "New Folder" : "New Subfolder",
                                      in: session.spaces[index], action: "Create Folder") else { return }
        guard session.spaces.first(where:{$0.id == spaceID})?.effectiveProfileID == owner else {message = "This Space changed profiles. Try again.";return}
        if let id {
            guard profileID(for:id) == owner,session.spaces.first(where:{$0.tabs.contains(where:{$0.id == id})})?.id == source else {message = "The source tab changed. Try again.";return}
        }
        do {
            try createTabFolder(name: name, in: spaceID, parent: parent, adding: id)
            clearFolderNameWarning()
        } catch { message = error.localizedDescription }
    }
    func requestRenameTabFolder(_ name:String,in spaceID:UUID) {
        guard let index = try? requireManagedSpace(spaceID) else {return}
        let owner = session.spaces[index].effectiveProfileID
        guard let value = folderPrompt(title: "Rename Folder", in: session.spaces[index], renaming: name,
                                       action: "Rename") else { return }
        guard session.spaces.first(where:{$0.id == spaceID})?.effectiveProfileID == owner else {message = "This Space changed profiles. Try again.";return}
        do {
            try renameTabFolder(name, to: value, in: spaceID)
            clearFolderNameWarning()
        } catch { message = error.localizedDescription }
    }
}
