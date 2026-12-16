import AppKit
import BrowserCore

/// Native controls keep selection, keyboard navigation and accessibility on the
/// same action path. No option is selected when the sheet opens or updates.
@MainActor final class BrowserDeviceChooserPrompt: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let table = NSTableView(), okButton = NSButton(), cancelButton = NSButton()
    let refreshButton = NSButton(), settingsButton = NSButton()
    private let titleLabel = NSTextField(wrappingLabelWithString: ""), statusLabel = NSTextField(wrappingLabelWithString: "")
    private var state: EngineDeviceChooserSnapshot, revision: UInt64
    private var finished = false
    private let action: @MainActor (EngineDeviceChooserAction, UInt64) -> Void
    init(state: EngineDeviceChooserSnapshot, revision: UInt64, isPrivate: Bool, action: @escaping @MainActor (EngineDeviceChooserAction, UInt64) -> Void) {
        self.state = state; self.revision = revision; self.action = action
        super.init()
        panel.title = "Choose a Device"; panel.isReleasedWhenClosed = false; panel.delegate = self
        panel.setAccessibilityIdentifier("device-chooser-sheet")
        titleLabel.font = .boldSystemFont(ofSize: 15); titleLabel.isSelectable = true
        titleLabel.setAccessibilityIdentifier("device-chooser-request")
        let privacy = NSTextField(labelWithString: isPrivate ? "Private browsing" : "")
        privacy.textColor = .secondaryLabelColor
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("device"))
        column.width = 472; column.resizingMask = .autoresizingMask; table.addTableColumn(column)
        table.frame = NSRect(x: 0, y: 0, width: 472, height: 180)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil; table.rowHeight = 44; table.allowsMultipleSelection = false; table.allowsEmptySelection = true
        table.dataSource = self; table.delegate = self
        table.setAccessibilityLabel("Available devices"); table.setAccessibilityIdentifier("device-chooser-options")
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 180).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 472).isActive = true
        configure(cancelButton, title: state.cancelLabel, selector: #selector(cancel), identifier: "device-chooser-cancel")
        configure(okButton, title: state.okLabel, selector: #selector(confirm), identifier: "device-chooser-confirm")
        configure(refreshButton, title: "Scan Again", selector: #selector(refresh), identifier: "device-chooser-refresh")
        configure(settingsButton, title: "Open System Settings…", selector: #selector(settings), identifier: "device-chooser-settings")
        cancelButton.keyEquivalent = "\u{1b}"; okButton.keyEquivalent = "\r"
        statusLabel.setAccessibilityIdentifier("device-chooser-status")
        let actions = NSStackView(views: [refreshButton, settingsButton, NSView(), cancelButton, okButton])
        actions.orientation = .horizontal; actions.spacing = 8
        let content = NSStackView(views: [titleLabel, privacy, scroll, statusLabel, actions])
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let root = panel.contentView else { return }
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            titleLabel.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            actions.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
        update(state, revision: revision)
        panel.setContentSize(NSSize(width: 520, height: max(400, content.fittingSize.height + 40)))
    }
    private func configure(_ button: NSButton, title: String, selector: Selector, identifier: String) {
        button.title = title; button.setButtonType(.momentaryPushIn); button.bezelStyle = .rounded
        button.target = self; button.action = selector
        button.setAccessibilityRole(.button)
        button.setAccessibilityIdentifier(identifier)
    }
    func update(_ state: EngineDeviceChooserSnapshot, revision: UInt64) {
        guard !finished else { return }
        self.state = state; self.revision = revision
        // Snapshot rows have no stable IDs. Even an identical callback invalidates
        // every old selection; names and indices must never be treated as identity.
        table.deselectAll(nil); table.reloadData()
        titleLabel.stringValue = state.title
        okButton.title = state.okLabel; cancelButton.title = state.cancelLabel
        refreshButton.isHidden = !state.canRefresh; refreshButton.isEnabled = state.permits(.refresh)
        settingsButton.isHidden = !state.unauthorized; settingsButton.isEnabled = state.permits(.settings)
        if state.unauthorized { statusLabel.stringValue = "Device access needs permission in System Settings." }
        else if state.adapterOff { statusLabel.stringValue = "Turn on your device adapter to find devices." }
        else if state.refreshing { statusLabel.stringValue = state.scanningText }
        else if state.options.isEmpty { statusLabel.stringValue = state.noOptionsText }
        else { statusLabel.stringValue = "Select a device, then confirm to continue." }
        updateConfirmation()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { state.options.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard state.options.indices.contains(row) else { return nil }
        let option = state.options[row]
        var details: [String] = []
        if option.connected { details.append("Connected") }
        if option.paired { details.append("Paired") }
        if state.showSignal && option.signal >= 0 { details.append("Signal level \(option.signal)") }
        let label = NSTextField(wrappingLabelWithString: option.name + (details.isEmpty ? "" : " — " + details.joined(separator: ", ")))
        label.font = .systemFont(ofSize: 13); label.setAccessibilityLabel(label.stringValue)
        return label
    }
    func tableViewSelectionDidChange(_ notification: Notification) { updateConfirmation() }
    private func updateConfirmation() { okButton.isEnabled = !finished && state.permits(.select(Int32(table.selectedRow))) }
    private func send(_ value: EngineDeviceChooserAction) {
        guard !finished, state.permits(value) else { return }
        action(value, revision)
    }
    @objc private func confirm() { send(.select(Int32(table.selectedRow))) }
    @objc private func cancel() { send(.cancel) }
    @objc private func refresh() { send(.refresh) }
    @objc private func settings() { send(.settings) }
    func windowShouldClose(_ sender: NSWindow) -> Bool { send(.cancel); return false }
    func windowWillClose(_ notification: Notification) { send(.cancel) }
    func dismiss() {
        guard !finished else { return }; finished = true
        if let parent = panel.sheetParent { parent.endSheet(panel, returnCode: .cancel) }
        panel.orderOut(nil)
    }
    static func present(_ state: EngineDeviceChooserSnapshot, revision: UInt64, target: EnginePermissionTarget<NSWindow>,
                        action: @escaping @MainActor (EngineDeviceChooserAction, UInt64) -> Void) -> EngineDeviceChooserPresentation? {
        guard !EngineNativeEvents.isDelivering, target.isCurrent(), target.surface.isVisible,
              !target.surface.isMiniaturized, target.surface.attachedSheet == nil, target.isCurrent() else { return nil }
        let controller = BrowserDeviceChooserPrompt(state: state, revision: revision, isPrivate: target.isPrivate, action: action)
        target.surface.beginSheet(controller.panel) { [weak controller] _ in controller?.send(.cancel) }
        controller.panel.makeFirstResponder(controller.table)
        return EngineDeviceChooserPresentation(update: { state, revision in controller.update(state, revision: revision) }, dismiss: { controller.dismiss() })
    }
}
