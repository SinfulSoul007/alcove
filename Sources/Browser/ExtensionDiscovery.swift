import SwiftUI
import BrowserCore

/// Both engines filter local metadata. Only an explicit action opens a store page.
struct ExtensionDiscoveryControls: View {
    @Binding var storeInput: String
    @Binding var category: EngineExtensionSuggestion.Category?
    let busy: Bool
    let browse: (String) -> Void
    @FocusState private var editing: Bool

    var body: some View {
        let direct = EngineExtensionSuggestion.directListing(storeInput)
        HStack {
            TextField("Search extensions or paste a store link or ID", text: $storeInput)
                .textFieldStyle(.roundedBorder)
                .focused($editing)
                .accessibilityLabel("Filter suggestions, search the Chrome Web Store or paste a listing link or extension ID")
                .onSubmit { if !busy { browse(storeInput) } }
            if !storeInput.isEmpty {
                Button {
                    storeInput = ""
                    editing = true
                } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear extension search").help("Clear search")
            }
            if direct == nil {
                Button(storeInput.isEmpty ? "Browse Store" : "Search Store", systemImage: "storefront") {
                    browse(storeInput)
                }
            }
        }.disabled(busy)
        if direct == nil {
            Picker("Suggestions", selection: $category) {
                Text("All").tag(nil as EngineExtensionSuggestion.Category?)
                ForEach(EngineExtensionSuggestion.Category.allCases, id: \.self) { value in
                    Text(value.rawValue).tag(Optional(value))
                }
            }.labelsHidden().pickerStyle(.segmented)
        }
    }
}

/// A pasted listing is just an identifier. Only local metadata can supply a name.
struct ExtensionListingCard: View {
    let listing: ExtensionStoreLocation
    let installedName: String?
    let browse: (String) -> Void
    var review: ((ExtensionStoreLocation) -> Void)?

    var body: some View {
        let installed = installedName != nil
        let suggestion = EngineExtensionSuggestion.matching(listing.id).first
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: installed ? "checkmark.circle" : (suggestion?.symbol ?? "puzzlepiece.extension"))
                    .font(.title2).foregroundStyle(.tint).frame(width: 42, height: 42)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text(installedName ?? suggestion?.name ?? "Chrome Web Store extension")
                        .font(.headline).lineLimit(2)
                    Text(installed ? "Installed in this profile" : "Chrome Web Store")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Text(listing.id).font(.system(.callout, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Extension ID " + listing.id)
            HStack {
                Button(installed ? "Manage" : "View Listing",
                       systemImage: installed ? "slider.horizontal.3" : "arrow.up.right") { browse(listing.id) }
                if !installed, let review {
                    Button("Add to Alcove…") { review(listing) }
                        .buttonStyle(.borderedProminent)
                        .help("Download the store package and review permissions before installing")
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("AlcoveDirectExtensionListing")
    }
}

struct ExtensionSuggestionCard: View {
    let item: EngineExtensionSuggestion
    let installed: Bool
    let busy: Bool
    let open: () -> Void

    var body: some View {
        let tint: Color = switch item.category {
        case .privacy: .teal
        case .reading: .indigo
        case .productivity: .orange
        }
        return Button { open() } label: {
            ExtensionDiscoveryLabel(name: item.name, symbol: item.symbol, tint: tint, summary: item.summary,
                        detail: installed ? "Installed" : item.category.rawValue,
                        action: installed ? "Manage" : "View Listing",
                        icon: installed ? "slider.horizontal.3" : "arrow.up.right")
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain).disabled(busy)
        .accessibilityIdentifier("AlcoveExtensionSuggestion-" + item.id)
        .help(installed ? "Show this extension in Installed" : "Open this listing in the Chrome Web Store")
    }
}

struct ExtensionDiscoveryLabel: View {
    let name: String
    let symbol: String
    let tint: Color
    let summary: String
    let detail: String
    let action: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 24, height: 24)
                    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                Text(name).font(.headline)
            }
            Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
            HStack {
                Text(detail).foregroundStyle(.secondary)
                Spacer()
                Label(action, systemImage: icon).foregroundStyle(.tint).fontWeight(.medium)
            }.font(.caption)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
