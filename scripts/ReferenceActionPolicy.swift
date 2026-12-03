import Foundation
import CoreGraphics
func referenceCustomButtonMayPress(enabledStatus: Int32, enabledValue: Bool?, supportedPress: Bool, enabledValueAbsent: Bool) -> Bool {
    guard supportedPress else { return false }
    if enabledStatus == 0 { return !enabledValueAbsent && enabledValue == true }
    return [-25200, -25205].contains(enabledStatus) && enabledValueAbsent && enabledValue == nil
}

func referenceOriginalRowMatches(textValues: [String], toggleValues: [Int]) -> Bool {
    let values = Set(textValues.map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") })
    return toggleValues == [1] && (values.contains("uBlock Origin 1.77.4 · Developer") ||
        values.contains("uBlock Origin") && values.contains("1.77.4 · Developer"))
}

func referenceOwnedButtonCenter(button: CGRect, window: CGRect) -> CGPoint? {
    let values = [button.origin.x,button.origin.y,button.size.width,button.size.height,window.origin.x,window.origin.y,window.size.width,window.size.height]
    guard values.allSatisfy({$0.isFinite}),window.size.width>=400,window.size.height>=300,
          button.size.width>=12,button.size.width<=48,button.size.height>=12,button.size.height<=48,
          window.insetBy(dx:2,dy:2).contains(button) else { return nil }
    return CGPoint(x:button.midX,y:button.midY)
}

struct ReferenceWindowCandidate {
    let layer: Int
    let pid: Int32
    let windowID: UInt32
    let frame: CGRect
    let alpha: Double
}
func referenceNormalWindowAtPoint(_ windows: [ReferenceWindowCandidate], point: CGPoint) -> ReferenceWindowCandidate? {
    for window in windows where window.layer == 0 && window.alpha > 0 && window.frame.size.width > 0 && window.frame.size.height > 0 && window.frame.contains(point) {
        return window
    }
    return nil
}

func referenceSingleClickEvent(type: CGEventType, point: CGPoint) -> CGEvent? {
    guard let event=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.left) else { return nil }
    event.setIntegerValueField(.mouseEventClickState,value:1)
    return event
}

struct ReferencePopupAncestor {
    let role:String
    let pid:Int32
    let frame:CGRect
}
func referenceOwnedPopupMenuIndex(_ chain:[ReferencePopupAncestor],expectedPID:Int32,point:CGPoint) -> Int? {
    guard expectedPID>0,point.x.isFinite,point.y.isFinite,!chain.isEmpty,chain.count<=8,
          chain.allSatisfy({$0.pid == expectedPID}),chain.last?.role == "AXApplication",
          !chain.contains(where:{["AXMenuBar","AXMenuBarItem"].contains($0.role)}) else { return nil }
    let menus=chain.indices.filter { chain[$0].role == "AXMenu" }
    guard menus.count == 1,let index=menus.first,index+1 == chain.count-1,
          chain[..<index].allSatisfy({["AXMenuItem","AXStaticText","AXImage"].contains($0.role)}) else { return nil }
    for node in chain[...index] {
        let frame=node.frame
        guard [frame.origin.x,frame.origin.y,frame.size.width,frame.size.height].allSatisfy({$0.isFinite}),
              frame.size.width>0,frame.size.height>0,frame.size.width<=4096,frame.size.height<=4096,
              frame.contains(point) else { return nil }
    }
    return index
}

enum ReferenceFolderFocusedWindow { case panel, sheet, other }
func referenceOwnedFolderFocus(expectedPID:Int32,panelPID:Int32,sheetPID:Int32,sheetRole:String,
                               parentIsPanel:Bool,windowIsPanel:Bool,focused:ReferenceFolderFocusedWindow) -> Bool {
    guard expectedPID>0,panelPID == expectedPID,sheetPID == expectedPID,sheetRole == "AXSheet",
          parentIsPanel,windowIsPanel else { return false }
    return focused == .panel || focused == .sheet
}

func referenceOriginalPromptAncestor(role:String,pid:Int32,expectedPID:Int32,isExpectedWindow:Bool,descendants:Int,complete:Bool) -> Bool {
    guard expectedPID>0,pid == expectedPID,complete,descendants>0,descendants<=250,
          ["AXUnknown","AXGroup","AXScrollArea","AXSheet","AXWindow"].contains(role) else { return false }
    return role != "AXWindow" || isExpectedWindow
}
func referenceOriginalAddPoint(button:CGRect,window:CGRect) -> CGPoint? {
    guard [button.origin.x,button.origin.y,button.size.width,button.size.height,window.origin.x,window.origin.y,window.size.width,window.size.height].allSatisfy({$0.isFinite}),
          window.size.width>=400,window.size.height>=300,button.size.width>=44,button.size.width<=320,
          button.size.height>=20,button.size.height<=64,window.insetBy(dx:2,dy:2).contains(button) else { return nil }
    return CGPoint(x:button.midX,y:button.midY)
}

func referenceOriginalRowPoint(row:CGRect,label:CGRect,toggle:CGRect,viewport:CGRect,window:CGRect) -> CGPoint? {
    let frames=[row,label,toggle,viewport,window]
    guard frames.allSatisfy({ frame in
        [frame.origin.x,frame.origin.y,frame.size.width,frame.size.height].allSatisfy({$0.isFinite}) && frame.size.width>0 && frame.size.height>0
    }), window.size.width>=400,window.size.height>=300,window.contains(viewport),
        viewport.insetBy(dx:1,dy:1).contains(row),row.contains(label),row.contains(toggle),
        row.size.height>=32,row.size.height<=100,label.size.width>=80,label.size.height>=12,
        toggle.size.width>=12,toggle.size.width<=64,toggle.size.height>=12,toggle.size.height<=48 else { return nil }
    let point=CGPoint(x:label.midX,y:label.midY)
    guard !toggle.insetBy(dx:-8,dy:-8).contains(point) else { return nil }
    return point
}

func referenceOriginalDashboardURL(_ value:String,installedID:String) -> Bool {
    guard installedID.range(of:"^[a-p]{32}$",options:.regularExpression) != nil,
          let url=URLComponents(string:value),url.scheme=="chrome-extension",url.host==installedID,
          url.user==nil,url.password==nil,url.port==nil,url.percentEncodedPath=="/dashboard.html",
          url.percentEncodedQuery==nil else { return false }
    return ["","settings.html","3p-filters.html","1p-filters.html","dyna-rules.html","whitelist.html","support.html","about.html","no-dashboard.html"].contains(url.percentEncodedFragment ?? "")
}

func referencePixelScrollEvent(point:CGPoint,delta:Int32) -> CGEvent? {
    guard point.x.isFinite,point.y.isFinite,delta != 0,delta>=(-500),delta<=500,
          let event=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:delta,wheel2:0,wheel3:0) else { return nil }
    event.location=point
    return event
}

func referenceWheelFallback(status:Int32,advertised:Bool) -> Bool { advertised && [-25205,-25206].contains(status) }

func referenceWelcomeControl(heading:CGRect,button:CGRect,window:CGRect) -> Bool {
    let frames=[heading,button,window]
    guard frames.allSatisfy({f in [f.origin.x,f.origin.y,f.size.width,f.size.height].allSatisfy({$0.isFinite}) && f.width>0 && f.height>0}),
          window.width>=800,window.height>=500,window.contains(heading),window.insetBy(dx:8,dy:8).contains(button),
          heading.minX>=window.minX+16,heading.maxX<=window.minX+window.width*0.48,
          heading.minY>=window.minY+60,heading.maxY<=window.minY+window.height*0.65,
          heading.width>=200,heading.height>=25,heading.height<=100,
          button.minY>=window.maxY-120,button.maxX<window.midX,button.height>=24,button.height<=60 else { return false }
    return true
}

func referenceWelcomeHeadingIndex(_ values:[(Int,CGFloat)]) -> Int? {
    guard !values.isEmpty,values.count<=24,values.allSatisfy({$0.0>=0 && $0.0<24 && $0.1.isFinite}),
          Set(values.map{$0.0}).count==values.count,
          let first=values.min(by:{$0.0<$1.0}),let topY=values.map({$0.1}).min(),
          first.1==topY,values.filter({$0.1==topY}).count==1 else { return nil }
    return first.0
}

func referencePageButtonFallback(role:String,enabledStatus:Int32,isBoolean:Bool,enabled:Bool?,actionsStatus:Int32,names:[String]) -> Bool {
    role=="AXButton" && enabledStatus==0 && isBoolean && enabled==true && actionsStatus==0 && Set(names).count==names.count && Set(names).isSubset(of:["AXShowMenu","AXScrollToVisible"])
}

func referenceOriginalHeaderPoint(title:CGRect,version:CGRect,toggle:CGRect,window:CGRect) -> CGPoint? {
    let frames=[title,version,toggle,window]
    guard frames.allSatisfy({f in [f.origin.x,f.origin.y,f.size.width,f.size.height].allSatisfy({$0.isFinite}) && f.width>0 && f.height>0}),
          window.width>=400,window.height>=300,frames.dropLast().allSatisfy({window.insetBy(dx:2,dy:2).contains($0)}),
          title.width>=100,title.height>=16,title.height<=32,version.width>=100,version.height>=12,version.height<=24,
          abs(title.minX-version.minX)<=2,version.minY>=title.maxY-1,version.minY-title.maxY<=12,
          toggle.width>=20,toggle.width<=40,toggle.height>=12,toggle.height<=24,
          toggle.minX>=max(title.maxX,version.maxX)+4,toggle.midY>=title.minY,toggle.midY<=version.maxY else { return nil }
    return CGPoint(x:toggle.midX,y:toggle.midY)
}
