import AppKit
@main struct OwnedMacIconReadiness {
    @MainActor static func main() {
        setbuf(stdout,nil)
        let app=NSApplication.shared;app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"]=="true",
                  let path=ProcessInfo.processInfo.environment["ALCOVE_INSTALLED_APP"],
                  path==FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Alcove.app").path else {
                print("FAIL: Expected the owned hosted installed bundle");exit(1)
            }
            let started=Date()
            let icon=NSWorkspace.shared.icon(forFile:path)
            guard let pixels=icon.cgImage(forProposedRect:nil,context:nil,hints:nil),pixels.width>0,pixels.height>0 else {
                print("FAIL: macOS icon service did not provide its owned app icon");exit(1)
            }
            print("MACOS_ICON_SERVICE_READY",pixels.width,pixels.height,"seconds",Date().timeIntervalSince(started))
            exit(0)
        }
        app.run();exit(1)
    }
}
