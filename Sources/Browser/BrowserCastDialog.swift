import AppKit
import BrowserCore

/// A live sheet for one engine dialog. It never owns a global Cast route list.
@MainActor final class BrowserCastDialog:NSObject,NSTableViewDataSource,NSTableViewDelegate,NSWindowDelegate {
    let window:NSWindow
    let table=NSTableView(),sourcePicker=NSPopUpButton(),startButton=NSButton(),stopButton=NSButton(),doneButton=NSButton()
    let heading=NSTextField(labelWithString:"Cast"),message=NSTextField(wrappingLabelWithString:"")
    private var state:EngineCastDialogViewState
    private var selectedSinkID:String?,selectedMode:EngineCastMode?
    private let action:@MainActor(EngineCastDialogActionToken)->Void,dismiss:@MainActor()->Void
    private var ended=false,updating=false
    init(state:EngineCastDialogViewState,isPrivate:Bool,
         action:@escaping @MainActor(EngineCastDialogActionToken)->Void,dismiss:@escaping @MainActor()->Void) {
        self.state=state;self.action=action;self.dismiss=dismiss
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:600,height:410),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        super.init()
        window.title="Cast";window.isReleasedWhenClosed=false;window.delegate=self
        let root=NSView();window.contentView=root
        let content=NSStackView();content.orientation = .vertical;content.alignment = .leading;content.spacing=12
        content.translatesAutoresizingMaskIntoConstraints=false;root.addSubview(content)
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:20),
            content.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-20),content.topAnchor.constraint(equalTo:root.topAnchor,constant:20),
            content.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-20)])
        heading.font = .boldSystemFont(ofSize:17);heading.lineBreakMode = .byTruncatingTail
        heading.setAccessibilityIdentifier("alcove.cast.heading");content.addArrangedSubview(heading)
        let context=NSTextField(labelWithString:isPrivate ? "Cast from this private browsing tab." : "Cast from this tab.")
        context.textColor = .secondaryLabelColor;content.addArrangedSubview(context)
        table.addTableColumn(column("device","Device",210));table.addTableColumn(column("status","Status",335))
        table.dataSource=self;table.delegate=self;table.rowHeight=46;table.allowsMultipleSelection=false
        table.allowsEmptySelection=true;table.usesAlternatingRowBackgroundColors=true;table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("Cast devices");table.setAccessibilityIdentifier("alcove.cast.devices")
        let scroll=NSScrollView();scroll.hasVerticalScroller=true;scroll.borderType = .bezelBorder;scroll.documentView=table
        content.addArrangedSubview(scroll);scroll.widthAnchor.constraint(equalTo:content.widthAnchor).isActive=true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:170).isActive=true
        let sources=NSStackView();sources.orientation = .horizontal;sources.spacing=8
        sources.addArrangedSubview(NSTextField(labelWithString:"Source:"));sources.addArrangedSubview(sourcePicker)
        sourcePicker.target=self;sourcePicker.action=#selector(sourceChanged)
        sourcePicker.setAccessibilityRole(.popUpButton)
        sourcePicker.setAccessibilityLabel("Cast source");sourcePicker.setAccessibilityIdentifier("alcove.cast.source")
        content.addArrangedSubview(sources)
        message.font = .systemFont(ofSize:12);message.textColor = .secondaryLabelColor
        message.setAccessibilityIdentifier("alcove.cast.message");content.addArrangedSubview(message)
        message.widthAnchor.constraint(equalTo:content.widthAnchor).isActive=true
        let buttons=NSStackView();buttons.orientation = .horizontal;buttons.spacing=8
        configure(startButton,title:"Cast",identifier:"alcove.cast.start",selector:#selector(startCasting))
        configure(stopButton,title:"Stop Casting",identifier:"alcove.cast.stop",selector:#selector(stopCasting))
        configure(doneButton,title:"Done",identifier:"alcove.cast.done",selector:#selector(done));doneButton.keyEquivalent="\u{1b}"
        buttons.addArrangedSubview(startButton);buttons.addArrangedSubview(stopButton)
        let spacer=NSView();spacer.setContentHuggingPriority(.defaultLow,for:.horizontal);buttons.addArrangedSubview(spacer)
        buttons.addArrangedSubview(doneButton);content.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalTo:content.widthAnchor).isActive=true
        apply(state)
    }
    private func column(_ id:String,_ title:String,_ width:CGFloat)->NSTableColumn {
        let column=NSTableColumn(identifier:NSUserInterfaceItemIdentifier(id));column.title=title;column.width=width;return column
    }
    private func configure(_ button:NSButton,title:String,identifier:String,selector:Selector) {
        button.title=title;button.setButtonType(.momentaryPushIn);button.bezelStyle = .rounded
        button.target=self;button.action=selector;button.setAccessibilityRole(.button)
        button.setAccessibilityIdentifier(identifier);button.setAccessibilityLabel(title)
    }
    func apply(_ state:EngineCastDialogViewState) {
        guard !ended else{return};updating=true;self.state=state
        heading.stringValue=state.snapshot.header.isEmpty ? "Cast" : state.snapshot.header
        if let selectedSinkID,!state.snapshot.sinks.contains(where:{$0.id==selectedSinkID}){self.selectedSinkID=nil}
        if selectedSinkID==nil {
            selectedSinkID=(state.snapshot.sinks.first(where:{$0.state == .available || $0.state == .connected}) ?? state.snapshot.sinks.first)?.id
        }
        table.reloadData()
        if let row=state.snapshot.sinks.firstIndex(where:{$0.id==selectedSinkID}) {table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)}
        else{table.deselectAll(nil)}
        updating=false;updateActions()
    }
    private var selectedSink:EngineCastSink? {state.snapshot.sinks.first(where:{$0.id==selectedSinkID})}
    private func updateActions() {
        let sink=selectedSink,modes=sink?.supportedModes ?? []
        if let selectedMode,!modes.contains(selectedMode){self.selectedMode=nil}
        if selectedMode==nil{selectedMode=modes.first}
        sourcePicker.removeAllItems()
        for mode in modes {sourcePicker.addItem(withTitle:mode.title);sourcePicker.lastItem?.tag=Int(mode.rawValue)}
        if let selectedMode{sourcePicker.selectItem(withTag:Int(selectedMode.rawValue))}
        sourcePicker.isEnabled=sink?.state == .available && !state.snapshot.permissionRejected && !modes.isEmpty && sink.map{state.pending[$0.id]==nil} == true
        startButton.isEnabled=startAction.map{state.permits($0)} ?? false
        stopButton.isEnabled=stopAction.map{state.permits($0)} ?? false
        if state.snapshot.permissionRejected {message.stringValue="Permission to discover Cast devices was denied."}
        else if let sink,!sink.issue.isEmpty {message.stringValue=sink.issue}
        else if let sink,state.pending[sink.id] != nil {message.stringValue="Waiting for the device to respond…"}
        else if state.snapshot.sinks.isEmpty {message.stringValue="No Cast devices are currently available."}
        else if selectedMode == .desktop && sink?.state == .available {message.stringValue="Entire screen shares your desktop. macOS may ask for screen recording permission."}
        else{message.stringValue="Select a device and source. Reopen Cast to stop a connected device."}
    }
    private var startAction:EngineCastDialogAction? {
        guard let sink=selectedSink,let selectedMode else{return nil};return .start(sinkID:sink.id,mode:selectedMode)
    }
    private var stopAction:EngineCastDialogAction? {
        guard let sink=selectedSink,!sink.routeID.isEmpty else{return nil};return .stop(sinkID:sink.id,routeID:sink.routeID)
    }
    @objc private func sourceChanged(){selectedMode=EngineCastMode(rawValue:Int32(sourcePicker.selectedTag()));updateActions()}
    @objc private func startCasting(){send(startAction)}
    @objc private func stopCasting(){send(stopAction)}
    private func send(_ intent:EngineCastDialogAction?) {
        guard !ended,let intent,state.permits(intent) else{return}
        action(EngineCastDialogActionToken(revision:state.revision,action:intent))
    }
    @objc private func done(){guard !ended else{return};dismiss()}
    func windowShouldClose(_ sender:NSWindow)->Bool {done();return false}
    func numberOfRows(in tableView:NSTableView)->Int {state.snapshot.sinks.count}
    func tableViewSelectionDidChange(_ notification:Notification) {
        guard !updating else{return}
        selectedSinkID=state.snapshot.sinks.indices.contains(table.selectedRow) ? state.snapshot.sinks[table.selectedRow].id:nil
        selectedMode=nil;updateActions()
    }
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView? {
        guard state.snapshot.sinks.indices.contains(row) else{return nil}
        let sink=state.snapshot.sinks[row],field=NSTextField(wrappingLabelWithString:"")
        field.lineBreakMode = .byTruncatingTail;field.maximumNumberOfLines=2;field.font = .systemFont(ofSize:12)
        if tableColumn?.identifier.rawValue=="device" {field.stringValue=sink.name;field.setAccessibilityIdentifier("alcove.cast.device."+sink.id)}
        else {
            let status=sink.status.isEmpty ? sink.state.rawValue.capitalized : sink.status
            field.stringValue=sink.issue.isEmpty ? status : status+" — "+sink.issue
            field.setAccessibilityIdentifier("alcove.cast.status."+sink.id)
        }
        field.toolTip=field.stringValue;field.setAccessibilityLabel(field.stringValue);return field
    }
    func cancel() {
        guard !ended else{return};ended=true
        if let parent=window.sheetParent {parent.endSheet(window,returnCode:.cancel)}
        window.orderOut(nil)
    }
    static func present(_ state:EngineCastDialogViewState,target:EnginePermissionTarget<NSWindow>,
                        action:@escaping @MainActor(EngineCastDialogActionToken)->Void,
                        dismiss:@escaping @MainActor()->Void)->EngineCastDialogPresentation? {
        guard !EngineNativeEvents.isDelivering,target.isCurrent(),target.canPresent(),target.surface.isVisible,
              !target.surface.isMiniaturized,target.surface.attachedSheet==nil,target.isCurrent() else{return nil}
        let controller=BrowserCastDialog(state:state,isPrivate:target.isPrivate,action:action,dismiss:dismiss)
        guard target.isCurrent(),target.surface.attachedSheet==nil else{return nil}
        target.surface.beginSheet(controller.window){[weak controller] _ in
            guard let controller,!controller.ended else{return};controller.dismiss()
        }
        return EngineCastDialogPresentation(update:{controller.apply($0)},cancel:{controller.cancel()})
    }
}
