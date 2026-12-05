import AppKit
import BrowserCore

/// Each native menu item owns one original capability, not a global callback ID.
@MainActor private final class NativeExtensionMenuAction:NSObject {
    let enabled:Bool,isCurrent:@MainActor()->Bool,perform:@MainActor()->Void
    private var consumed=false
    init(enabled:Bool,isCurrent:@escaping @MainActor()->Bool,perform:@escaping @MainActor()->Void){
        self.enabled=enabled;self.isCurrent=isCurrent;self.perform=perform
    }
    @objc func invoke(_ sender:Any?){
        guard !consumed else{return};consumed=true
        guard enabled,isCurrent() else{return};perform()
    }
}
@MainActor enum BrowserNativeExtensionMenu {
    static func make(catalog:EngineExtensionCatalog,states:[String:EngineExtensionActionState],
                     isCurrent:@escaping @MainActor()->Bool,perform:@escaping @MainActor(String)->Void,manage:(@MainActor()->Void)?=nil)->NSMenu {
        let menu=NSMenu(title:"Extensions");menu.autoenablesItems=false
        let actions=catalog.entries.filter{$0.enabled && !$0.blockedByPolicy && states[$0.id] != nil}
        let pinned=actions.filter{$0.pinned}.sorted{($0.pinnedIndex ?? 4096)<($1.pinnedIndex ?? 4096)}
        let regular=actions.filter{!$0.pinned}
        for (index,group) in [pinned,regular].enumerated() {
            if index==1,!pinned.isEmpty,!regular.isEmpty{menu.addItem(.separator())}
            for entry in group {
                guard let state=states[entry.id],state.extensionID==entry.id else{continue}
                let badge=String(state.badgeText.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ").prefix(40))
                let title=state.menuTitle(fallback:entry.name)+(badge.isEmpty ? "" : " · "+badge)
                let action=NativeExtensionMenuAction(enabled:state.enabled,isCurrent:isCurrent,perform:{perform(entry.id)})
                let item=NSMenuItem(title:title,action:#selector(NativeExtensionMenuAction.invoke(_:)),keyEquivalent:"")
                item.isEnabled=state.enabled;item.target=action;item.representedObject=action
                menu.addItem(item)
            }
        }
        if menu.items.isEmpty {
            let item=NSMenuItem(title:catalog.entries.isEmpty ? "No extensions installed" : "No extension actions on this page",action:nil,keyEquivalent:"")
            item.isEnabled=false;menu.addItem(item)
        }
        if let manage {
            menu.addItem(.separator())
            let action=NativeExtensionMenuAction(enabled:true,isCurrent:isCurrent,perform:manage)
            let item=NSMenuItem(title:"Manage Extensions…",action:#selector(NativeExtensionMenuAction.invoke(_:)),keyEquivalent:"")
            item.target=action;item.representedObject=action;menu.addItem(item)
        }
        return menu
    }
    static func unavailable()->NSMenu {
        let menu=NSMenu(title:"Extensions");menu.autoenablesItems=false
        let item=NSMenuItem(title:"Extensions are currently unavailable",action:nil,keyEquivalent:"")
        item.isEnabled=false;menu.addItem(item);return menu
    }
}
