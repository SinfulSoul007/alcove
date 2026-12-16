import AppKit
import SwiftUI
import BrowserCore

/// A newly created ExtensionViewHost resource, never a stored website page.
@MainActor final class BrowserNativeExtensionSidePanelResource {
    let view:NSView
    private let retireNative:@MainActor()->Void
    private var retired=false
    init(view:NSView,retire:@escaping @MainActor()->Void){self.view=view;retireNative=retire}
    func retire(){guard !retired else{return};retired=true;retireNative()}
}

/// Owned by one physical Chromium window root, independent of page metadata.
@MainActor final class BrowserNativeExtensionSidePanelModel:ObservableObject {
    @Published private(set) var resource:BrowserNativeExtensionSidePanelResource?
    @Published private(set) var title="Extension"
    @Published private(set) var preferredWidth:Double=360
    private var closeAction:(@MainActor()->Void)?
    @discardableResult func present(_ resource:BrowserNativeExtensionSidePanelResource,title:String,close:@escaping @MainActor()->Void)->Bool {
        guard self.resource==nil,resource.view.superview==nil else{return false}
        self.title=title;closeAction=close;self.resource=resource;return true
    }
    func remove(_ resource:BrowserNativeExtensionSidePanelResource){guard self.resource === resource else{return};self.resource=nil;closeAction=nil}
    func close(){let close=closeAction;closeAction=nil;close?()}
    func setWidth(_ value:Double){preferredWidth=value.isFinite ? min(600,max(240,value)):360}
}

/// This host only mounts the extension's newly owned view. NativePageHost and
/// the original website mount remain unchanged in the left sibling.
@MainActor final class BrowserNativeExtensionSidePanelContentHost:NSView {
    private var resource:BrowserNativeExtensionSidePanelResource?
    private var close:(@MainActor()->Void)?
    func bind(_ resource:BrowserNativeExtensionSidePanelResource,close:@escaping @MainActor()->Void){
        guard self.resource !== resource else{self.close=close;return}
        clear()
        guard resource.view.superview==nil else{close();return}
        self.resource=resource;self.close=close
        let content=resource.view;content.frame=bounds;content.autoresizingMask=[.width,.height];addSubview(content)
    }
    func clear(){if let view=resource?.view,view.superview === self{view.removeFromSuperview()};resource=nil;close=nil}
    override func layout(){super.layout();if let view=resource?.view,view.superview === self,view.frame != bounds{view.frame=bounds}}
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        guard event.type == .keyDown,event.keyCode==53,event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
              event.window === window,let focus=window?.firstResponder as? NSView,
              focus === self || focus.isDescendant(of:self) else{return super.performKeyEquivalent(with:event)}
        close?();return true
    }
    override func cancelOperation(_ sender:Any?){close?()}
}
private struct NativeExtensionSidePanelContent:NSViewRepresentable {
    let resource:BrowserNativeExtensionSidePanelResource,close:@MainActor()->Void
    func makeNSView(context:Context)->BrowserNativeExtensionSidePanelContentHost{let view=BrowserNativeExtensionSidePanelContentHost();view.bind(resource,close:close);return view}
    func updateNSView(_ view:BrowserNativeExtensionSidePanelContentHost,context:Context){view.bind(resource,close:close)}
    static func dismantleNSView(_ view:BrowserNativeExtensionSidePanelContentHost,coordinator:()){view.clear()}
}

@MainActor final class BrowserNativeExtensionSidePanelResizeView:NSView {
    var width:Double=360,setWidth:(@MainActor(Double)->Void)?
    private var drag:(x:Double,width:Double)?
    override init(frame:NSRect){super.init(frame:frame);setAccessibilityElement(true);setAccessibilityRole(.splitter);setAccessibilityLabel("Extension side panel width")}
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    override func resetCursorRects(){addCursorRect(bounds,cursor:.resizeLeftRight)}
    override func mouseDown(with event:NSEvent){drag=(Double(event.locationInWindow.x),width)}
    override func mouseDragged(with event:NSEvent){guard let drag else{return};setWidth?(drag.width-(Double(event.locationInWindow.x)-drag.x))}
    override func mouseUp(with event:NSEvent){drag=nil}
    override func accessibilityValue()->Any?{Int(width)}
    override func accessibilityPerformIncrement()->Bool{guard let setWidth else{return false};setWidth(width+24);return true}
    override func accessibilityPerformDecrement()->Bool{guard let setWidth else{return false};setWidth(width-24);return true}
}
private struct NativeExtensionSidePanelDivider:NSViewRepresentable {
    let width:Double,setWidth:@MainActor(Double)->Void
    func makeNSView(context:Context)->BrowserNativeExtensionSidePanelResizeView{BrowserNativeExtensionSidePanelResizeView()}
    func updateNSView(_ view:BrowserNativeExtensionSidePanelResizeView,context:Context){view.width=width;view.setWidth=setWidth}
}

struct BrowserNativeExtensionSidePanelLayout<Content:View>:View {
    @ObservedObject var model:BrowserNativeExtensionSidePanelModel
    @ViewBuilder let content:()->Content
    var body:some View {
        GeometryReader{geometry in
            let width=EngineExtensionSidePanelSizing.width(preferred:model.preferredWidth,available:geometry.size.width-6)
            HStack(spacing:0){
                content().frame(maxWidth:.infinity,maxHeight:.infinity)
                if let resource=model.resource,width>0 {
                    NativeExtensionSidePanelDivider(width:width,setWidth:model.setWidth).frame(width:6).background(.quaternary)
                    VStack(spacing:0){
                        HStack{
                            Text(model.title).font(.headline).lineLimit(1)
                            Spacer(minLength:8)
                            Button(action:model.close){Image(systemName:"xmark")}.buttonStyle(.plain)
                                .accessibilityLabel("Close extension side panel").help("Close extension side panel (Escape while focused)")
                        }.padding(12)
                        Divider()
                        NativeExtensionSidePanelContent(resource:resource,close:model.close).frame(maxWidth:.infinity,maxHeight:.infinity)
                    }.frame(width:width).background(.background)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
}
