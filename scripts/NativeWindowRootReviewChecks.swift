import AppKit
import SwiftUI
import WebKit
import CryptoKit
import BrowserCore

@MainActor private final class RootServiceSpy: BrowserExtensionHosting {
    var shutdowns = 0
    func configure(_ configuration:WKWebViewConfiguration,profileID:UUID) {}
    func prepare(profileID:UUID) async throws {}
    func requiresPreparation(profileID:UUID) -> Bool { false }
    func matches(_ configuration:WKWebViewConfiguration,profileID:UUID) -> Bool { false }
    func continueWithout(profileID:UUID) throws {}
    func invalidate(profileID:UUID) {}
    func refresh() {}
    func shutdown() { shutdowns += 1 }
}
@MainActor private func settleNativeRoot(_ window:NSWindow) async throws {
    for _ in 0..<12 {
        window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        try await Task.sleep(for:.milliseconds(20))
    }
}
@MainActor func runNativeWindowRootReviewChecks(root:URL,key:SymmetricKey,check:(Bool,String) -> Void) async throws {
    let native = BrowserStore(pageEngine:.chromium,dataRoot:root.appendingPathComponent("native"),keyProvider:{_ in key})
    let wk = BrowserStore(dataRoot:root.appendingPathComponent("webkit"),keyProvider:{_ in key})
    defer { native.shutdown(); wk.shutdown() }
    let spy = RootServiceSpy(); wk.extensionHosting = spy; native.extensionHosting = spy
    check(spy.shutdowns == 0 && wk.extensionHosting === spy && native.extensionHosting == nil,
          "A rejected cross-engine assignment cannot shut down another writer's extension host")
    let package = try ExtensionPackage.prepareGeneratedResources(["manifest.json":Data(#"{"manifest_version":3,"name":"Root boundary fixture","version":"1.0"}"#.utf8)],stagingRoot:root.appendingPathComponent("stage"))
    let approval = try wk.extensionInstallApproval(for:package,profileID:BrowserProfile.defaultID)
    do { _ = try await native.installExtension(package,approval:approval) } catch {}
    check(!approval.consumed,"A wrong-engine install cannot consume the owning writer's live approval")
    let updates = UpdateController(installedTag:"v0.0.0-preview.1",trustedSigningKey:nil,transport:{_ in throw CancellationError()})
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    window.isReleasedWhenClosed = false
    let content = NSView(frame:NSRect(x:0,y:0,width:1000,height:720)), container = NSView(frame:NSRect(x:0,y:0,width:1000,height:720)), sibling = NSView()
    window.contentView = content; content.addSubview(container); container.addSubview(sibling)
    defer { window.contentView = nil; window.close() }
    let racing = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("racing"),keyProvider:{_ in key})
    defer { racing.shutdown() }
    let a = SourceFixture(tabID:racing.selectedID!,profileID:BrowserProfile.defaultID,isPrivate:true)
    let b = SourceFixture(tabID:racing.selectedID!,profileID:BrowserProfile.defaultID,isPrivate:true)
    var activeRoot: BrowserNativeWindowHost? = try BrowserNativeWindowHost(window:window,container:container,ownerID:a.ownerID,store:racing,updates:updates)
    a.onHasOwner = {
        activeRoot?.unmount()
        activeRoot = try! BrowserNativeWindowHost(window:window,container:container,ownerID:b.ownerID,store:racing,updates:updates)
    }
    var refused = false
    do { try racing.attachPageSource(a,ownerID:a.ownerID) } catch { refused = true }
    check(refused && racing.pageSource == nil && a.callbacks.isEmpty,
          "A root owner changed inside source validation prevents attachment before registration")
    racing.detachPageSource(); activeRoot?.unmount(); activeRoot = nil
    let closing = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("closing"),keyProvider:{_ in key})
    let closingSource = SourceFixture(tabID:closing.selectedID!,profileID:BrowserProfile.defaultID,isPrivate:true)
    try closing.attachPageSource(closingSource,ownerID:closingSource.ownerID)
    closingSource.onRemoveObserver = { try? closing.attachPageSource(closingSource,ownerID:closingSource.ownerID) }
    closing.shutdown()
    check(closing.pageSource == nil && closingSource.callbacks.isEmpty,"Shutdown cannot accept a replacement source from observer cleanup")
    closing.detachPageSource()
    let uiStore = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("ui"),keyProvider:{_ in key})
    defer { uiStore.shutdown() }
    let owner = UUID(), mounted = try BrowserNativeWindowHost(window:window,container:container,ownerID:owner,store:uiStore,updates:updates)
    let owned = mounted.hostingView!.superview!, foreign = NSView(frame:container.frame)
    content.addSubview(foreign); foreign.addSubview(owned)
    mounted.unmount()
    check(owned.superview == nil && sibling.superview === container,"A reparented owned root is removed without touching foreign siblings")
    owned.removeFromSuperview()
    let visible = try BrowserNativeWindowHost(window:window,container:container,ownerID:owner,store:uiStore,updates:updates)
    window.orderFront(nil); try await settleNativeRoot(window)
    let toolbar = window.toolbar
    check(toolbar != nil,"The full browser root creates its normal-window native chrome")
    visible.unmount()
    check(window.toolbar == nil,"Unmount releases chrome installed only by that browser root")
    let fresh = try BrowserNativeWindowHost(window:window,container:container,ownerID:owner,store:uiStore,updates:updates)
    try await settleNativeRoot(window)
    window.toolbar?.isVisible = false
    try await settleNativeRoot(window)
    check(window.toolbar?.isVisible == true,"A remounted root still manages the visibility of its owned toolbar")
    fresh.unmount()
    window.toolbar = nil
    var dying: BrowserNativeWindowHost? = try BrowserNativeWindowHost(window:window,container:container,ownerID:owner,store:uiStore,updates:updates)
    weak var released: BrowserNativeWindowHost?
    released = dying
    let retiringView = dying!.hostingView!.superview!
    dying = nil
    let successor = try BrowserNativeWindowHost(window:window,container:container,ownerID:owner,store:uiStore,updates:updates)
    try await settleNativeRoot(window)
    check(released == nil && retiringView.superview == nil && successor.isMounted && sibling.superview === container,
          "Delayed deinit cleanup removes only the retiring root and preserves its successor")
    successor.unmount()
    let externalToolbar = NSToolbar(identifier:"NativeRootExternalFixture"); externalToolbar.isVisible = false; window.toolbar = externalToolbar
    let borrowed = try BrowserNativeWindowHost(window:window,container:container,ownerID:owner,store:uiStore,updates:updates)
    try await settleNativeRoot(window); borrowed.unmount()
    check(window.toolbar === externalToolbar && !externalToolbar.isVisible,"Native root chrome leaves an externally owned toolbar intact")
    window.toolbar = nil
    let finishing = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("finishing"),keyProvider:{_ in key})
    let finalRoot = try BrowserNativeWindowHost(window:window,container:container,ownerID:UUID(),store:finishing,updates:updates)
    let finalView = finalRoot.hostingView!.superview!
    container.setFrameSize(NSSize(width:890,height:630)); try await settleNativeRoot(window)
    check(finalView.frame == container.bounds,"Normal AppKit resize delivery fits the native root without an explicit host layout call")
    finishing.shutdown(); try await settleNativeRoot(window)
    check(finalView.superview == nil,"Store shutdown automatically removes the physical root subtree")
}
