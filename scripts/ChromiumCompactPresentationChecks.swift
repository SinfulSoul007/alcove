import AppKit
import BrowserCore

@main struct ChromiumCompactPresentationChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native checks outside the qualified disposable runner\n",stderr); exit(78) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failures = 0, checks = 0
        func check(_ value:Bool,_ name:String) {
            checks += 1
            if !value { failures += 1 }
            print((value ? "PASS: " : "FAIL: ") + name)
        }

        let frame = NSRect(x:0,y:0,width:480,height:320)
        let window = NSWindow(contentRect:frame,styleMask:[.titled,.closable],backing:.buffered,defer:false)
        let foreignWindow = NSWindow(contentRect:frame,styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        foreignWindow.isReleasedWhenClosed = false
        let content = NSView(frame:frame)
        let host = NativePageHost(frame:frame)
        window.contentView = content
        content.addSubview(host)
        let pageID = UUID(), profileID = UUID()
        let source = SourceFixture(tabID:pageID,profileID:profileID)
        let original = source.binding
        let attachment = UUID()
        var allowed = true
        let presenter = BrowserPagePresentation(compactSource:source,attachmentID:attachment,binding:original,window:window,
                                                ownerIsCurrent:{ allowed })
        source.presentationWindow = window
        source.authorizedParent = content
        content.addSubview(source.page.view)
        defer { host.unbind(ownerID:source.ownerID); window.close(); foreignWindow.close() }

        check(host.bind(presenter,ownerID:source.ownerID) && source.page.view.superview === host &&
              source.page.view.window === window && !window.isVisible,
              "Compact resolution mounts the exact page in the owned hidden native window")
        guard let version = presenter.resolveSnapshot()?.version else { exit(1) }
        source.presentationWindow = foreignWindow
        check(presenter.resolveSnapshot() == nil && !presenter.isCurrent(version:version),
              "The previous compact ticket cannot resolve a page reported in another window")
        source.presentationWindow = window

        let wrongProfile = PageContext(ownerID:source.ownerID,profileID:UUID(),
                                       pageID:ObjectIdentifier(source.identity),isPrivate:false)
        source.replaceContext(wrongProfile)
        check(presenter.resolveSnapshot() == nil,"The old compact binding cannot authorize a different profile")
        source.replaceContext(original.context)

        source.isPrivate = true
        check(presenter.resolveSnapshot() == nil,"The compact presenter refuses a private source")
        source.isPrivate = false

        source.onPresentation = { allowed = false }
        check(presenter.resolveSnapshot() == nil,"Reentrant retirement invalidates a compact resolution before it can mount")
        allowed = true

        source.onPresentation = { source.page.view = NSView() }
        check(presenter.resolveSnapshot() == nil,"Replacing the native view during resolution invalidates the captured stamp")

        allowed = false
        host.unbind(ownerID:source.ownerID)
        check(presenter.resolveSnapshot() == nil && host.subviews.isEmpty,
              "Retiring the compact owner detaches its own content")
        print("\(checks) compact window presentation checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
