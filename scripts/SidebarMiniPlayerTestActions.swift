// Test fixtures may act on the current session. Production UI always captures
// the opaque rendered target and cannot silently retarget a retained action.
@MainActor extension SidebarMiniPlayerController {
    func toggle() { if let target { toggle(target) } }
    func show() { if let target { show(target) } }
    func close() { if let target { close(target) } }
}
