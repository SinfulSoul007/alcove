import SwiftUI
import WebKit
import BrowserCore

/// The address always belongs to the focused pane, including Peek. Use the
/// same actions in the pinned sidebar and in the space beside the window buttons.
struct BrowserAddressControl: View {
    @ObservedObject var store: BrowserStore
    let inTitlebar: Bool
    var compactInsets = false

    var body: some View {
        let address = store.primaryWebsiteView?.url ?? store.sidebarAddressURL
        let canCopy = address.flatMap(QuickBrowseRouting.host(for:)) != nil || address?.isFileURL == true
        let addressLabel = EaselRoute.isNative(address?.absoluteString ?? "") ? "Easel" :
            (address?.isFileURL == true ? address?.lastPathComponent : address?.host)
        let text = addressLabel ?? "Search or enter URL"
        // When Extensions shares the address row, reclaim the space around
        // the icons while preserving their full 24-point interaction areas.
        let tight = compactInsets && canCopy && store.pageEngine != .chromium
        let iconInset: CGFloat = tight ? 2 : 4
        HStack(spacing: 0) {
            if store.pageEngine != .chromium {
                ConnectionInformationControl(store: store, web: store.primaryWebsiteView).padding(.leading, iconInset)
            }
            Button { store.showCommand() } label: {
                Group {
                    if addressLabel == nil && !inTitlebar {
                        ViewThatFits(in: .horizontal) {
                            Text(text).fixedSize()
                            Text("URL or search")
                        }
                    } else {
                        Text(text).allowsTightening(true).minimumScaleFactor(0.92).truncationMode(.middle)
                    }
                }
                    .font(.system(size: 12, weight: .medium)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: inTitlebar ? .center : .leading)
                    .frame(height: inTitlebar ? 28 : 36)
                    .padding(.leading, store.pageEngine == .chromium ? 10 : (tight ? 0 : 3))
                    .padding(.trailing, tight ? 0 : 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(canCopy ? text + "\nSearch or enter URL (⌘L)" : "Search or enter URL (⌘L)")
            .accessibilityLabel("Website Address").accessibilityValue(text)
            if canCopy {
                SidebarCopyAddressButton { store.copyPrimaryAddress(to: .general) }
                    .id(address).padding(.trailing, iconInset)
            }
        }.background(store.activeTheme.tile, in: RoundedRectangle(cornerRadius: inTitlebar ? 8 : 10))
    }
}

struct BrowserNavigationBar: View {
    @ObservedObject var store: BrowserStore
    let width: CGFloat
    let leadingEdge: CGFloat
    let visible: Bool

    var body: some View {
        if visible {
            let leading = max(10, leadingEdge)
            let available = width - leading
            let navigation = store.primaryPageBackend?.navigationSnapshot?.state
            let centered = width >= 2 * (leading + 120) + 230
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    tool("sidebar.left", "Show Sidebar") { store.sidebarVisible = true }
                    if available >= 380 {
                        tool("arrow.left", "Back") { store.primaryPageBackend?.navigate(.back) }
                            .disabled(navigation?.canGoBack != true)
                        tool("arrow.right", "Forward") { store.primaryPageBackend?.navigate(.forward) }
                            .disabled(navigation?.canGoForward != true)
                    }
                    if available >= 320 {
                        let loading = navigation?.isLoading == true
                        tool(loading ? "xmark" : "arrow.clockwise", loading ? "Stop" : "Reload") {
                            store.primaryPageBackend?.navigate(.reloadOrStop)
                        }.disabled(navigation == nil)
                    }
                }
                .padding(.leading, leading)
                Spacer(minLength: 0)
                BrowserAddressControl(store: store, inTitlebar: true).frame(maxWidth: 520)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if available >= 435 {
                        ReaderControl(store: store, web: store.primaryPeekView ?? store.currentView)
                    }
                    ExtensionControls(store: store, web: store.primaryWebsiteView).frame(width: 24, height: 26)
                    if available >= 280 {
                        tool("plus", "New Tab (⌘T)") { store.showCommand(new: true) }
                    }
                }
                .padding(.trailing, 12)
                .frame(width: centered ? leading + 111 : nil, alignment: .trailing)
            }
            .frame(maxWidth: .infinity)
        } else {
            Color.clear
        }
    }

    private func tool(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

private struct SidebarCopyAddressButton: View {
    let copy: () -> Bool
    @State private var confirmation: UUID?
    @State private var hovering = false

    var body: some View {
        Button {
            confirmation = copy() ? UUID() : nil
        } label: {
            Image(systemName: confirmation == nil ? "link" : "checkmark")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 26)
                .background(.primary.opacity(hovering ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(confirmation == nil ? "Copy Current URL (⇧⌘C)" : "URL copied")
        .accessibilityLabel("Copy Current URL")
        .accessibilityValue(confirmation == nil ? "" : "Copied")
        .onHover { hovering = $0 }
        .task(id: confirmation) {
            guard confirmation != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1300)) } catch { return }
            confirmation = nil
        }
    }
}
