import AppKit
import SwiftUI
import BrowserCore

/// One app-wide transaction, shared by Settings and every welcome surface.
/// NSWorkspace supplies its own asynchronous system consent when required.
@MainActor final class DefaultBrowserController:ObservableObject {
    struct State {
        var canRequest=false,busy=false,isDefault=false
        var failure:String?
    }
    static let shared=DefaultBrowserController()
    @Published private(set) var state=State()
    let applicationName:String
    private var request:DefaultBrowserRequest!
    private init(bundle:Bundle = .main,workspace:NSWorkspace = .shared){
        applicationName=bundle.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String ?? "Alcove"
        let app=Self.eligibleApplication(in:bundle)
        request=DefaultBrowserRequest(applicationURL:app,readSchemes:{
            guard let app else{return []}
            let expected=app.standardizedFileURL.resolvingSymlinksInPath()
            return Set(["http","https"].filter{scheme in
                guard let sample=URL(string:scheme+"://example.invalid/"),let current=workspace.urlForApplication(toOpen:sample) else{return false}
                return current.standardizedFileURL.resolvingSymlinksInPath()==expected
            })
        },request:{app,scheme in
            try await workspace.setDefaultApplication(at:app,toOpenURLsWithScheme:scheme)
        },changed:{[weak self] in self?.synchronize()})
        state.canRequest=app != nil
        request.refresh()
    }
    private static func eligibleApplication(in bundle:Bundle)->URL? {
        guard let id=bundle.bundleIdentifier,["dev.openbrowser.mac","dev.openbrowser.chromium-preview"].contains(id),
              bundle.bundleURL.isFileURL,bundle.bundleURL.pathExtension.lowercased()=="app",
              bundle.object(forInfoDictionaryKey:"CFBundlePackageType") as? String == "APPL",
              let types=bundle.object(forInfoDictionaryKey:"CFBundleURLTypes") as? [[String:Any]] else{return nil}
        let schemes=Set(types.flatMap{($0["CFBundleURLSchemes"] as? [String] ?? []).map{$0.lowercased()}})
        guard schemes.isSuperset(of:["http","https"]) else{return nil}
        return bundle.bundleURL
    }
    private func synchronize(){
        state.busy=request.busy;state.isDefault=request.isDefault
        switch request.failure {
        case .none:state.failure=nil
        case .unavailable:state.failure="Open the installed Alcove app to choose it as your default browser."
        case .notConfirmed:state.failure="macOS hasn’t confirmed this choice for all web links. Try again."
        case .requestFailed(let detail):state.failure="The default browser wasn’t changed for all web links. "+detail
        }
    }
    func refresh(){request.refresh()}
    func makeDefault(){guard state.canRequest,!state.busy,!state.isDefault else{return};Task{@MainActor [self] in await request.makeDefault()}}
    var message:String {
        if let failure=state.failure{return failure}
        if !state.canRequest{return "Open the installed Alcove app to choose it as your default browser."}
        if state.busy{return "Confirm your choice when macOS asks."}
        if state.isDefault{return applicationName+" is your default browser."}
        return "Open links from other apps in "+applicationName+"."
    }
}

@MainActor struct DefaultBrowserControl:View {
    @ObservedObject private var controller=DefaultBrowserController.shared
    var body:some View {
        VStack(alignment:.leading,spacing:8){
            HStack(spacing:10){
                Button(controller.state.isDefault ? "Default Browser":"Make Default Browser"){controller.makeDefault()}
                    .disabled(!controller.state.canRequest || controller.state.busy || controller.state.isDefault)
                    .accessibilityIdentifier("make-default-browser")
                if controller.state.busy{ProgressView().controlSize(.small).accessibilityLabel("Waiting for macOS")}
                Spacer(minLength:0)
            }
            Text(controller.message).font(.caption)
                .foregroundStyle(controller.state.failure==nil ? Color.secondary:Color.red)
                .accessibilityIdentifier("default-browser-status")
        }.frame(maxWidth:.infinity,alignment:.leading)
            .onAppear{controller.refresh()}
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in controller.refresh()}
    }
}
