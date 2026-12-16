import SwiftUI
import BrowserCore

/// Keep the user's chosen card separate from a pasted link. A stale card must
/// not authorize a different search, hidden category or the original uBlock ZIP.
enum ExtensionDiscoverySelection: Equatable {
    case pasted(ExtensionStoreLocation)
    case suggestion(ExtensionStoreLocation)

    var listing: ExtensionStoreLocation {
        switch self {
        case .pasted(let value), .suggestion(let value): value
        }
    }

    func isVisible(in input: String, category: EngineExtensionSuggestion.Category?) -> Bool {
        let direct = EngineExtensionSuggestion.directListing(input)
        switch self {
        case .pasted(let listing): return direct == listing
        case .suggestion(let listing):
            return direct == nil && EngineExtensionSuggestion.matching(input, category: category)
                .contains { $0.listing == listing }
        }
    }
}

/// Both engines filter local metadata. Only an explicit action opens a store page.
struct ExtensionDiscoveryControls: View {
    @Binding var storeInput: String
    @Binding var category: EngineExtensionSuggestion.Category?
    let busy: Bool
    let browse: (String) -> Void
    var originalListing = false
    @FocusState private var editing: Bool

    var body: some View {
        let showingListing = originalListing || EngineExtensionSuggestion.directListing(storeInput) != nil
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
            if !showingListing {
                Button(storeInput.isEmpty ? "Browse Store" : "Search Store", systemImage: "storefront") {
                    browse(storeInput)
                }
            }
        }.disabled(busy)
        if !showingListing {
            Picker("Suggestions", selection: $category) {
                Text("All").tag(nil as EngineExtensionSuggestion.Category?)
                ForEach(EngineExtensionSuggestion.Category.allCases, id: \.self) { value in
                    Text(value.rawValue).tag(Optional(value))
                }
            }.labelsHidden().pickerStyle(.segmented).disabled(busy)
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
    let review: (() -> Void)?
    let open: () -> Void

    var body: some View {
        let tint: Color = switch item.category {
        case .privacy: .teal
        case .reading: .indigo
        case .productivity: .orange
        }
        return VStack(alignment: .leading, spacing: 7) {
            Button(action: open) {
                ExtensionCardHeading(name: item.name, symbol: item.symbol, tint: tint, summary: item.summary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("AlcoveExtensionSuggestion-" + item.id)
            .help(installed ? "Show this extension in Installed" : "Open this listing in the Chrome Web Store")
            HStack(spacing: 6) {
                if installed || review == nil {
                    Text(installed ? "Installed" : item.category.rawValue).foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                }
                Button(action: open) {
                    Label(installed ? "Manage" : "View Listing", systemImage: installed ? "slider.horizontal.3" : "arrow.up.right")
                        .foregroundStyle(.tint).fontWeight(.medium)
                }
                .buttonStyle(.plain).accessibilityLabel((installed ? "Manage " : "View listing for ") + item.name)
                if let review, !installed {
                    Spacer(minLength: 2)
                    Button("Add to Alcove…", action: review)
                        .buttonStyle(.borderedProminent).controlSize(.small).fixedSize()
                        .accessibilityLabel("Add \(item.name) to Alcove")
                        .accessibilityIdentifier("AlcoveAddSuggestion-" + item.id)
                        .help("Download \(item.name) and review its permissions before installing")
                }
            }.font(.caption).frame(minHeight: 20)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        .disabled(busy)
    }
}

private struct ExtensionCardHeading: View {
    let name: String
    let symbol: String
    let tint: Color
    let summary: String
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 24, height: 24)
                    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                Text(name).font(.headline)
            }
            Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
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
            ExtensionCardHeading(name: name, symbol: symbol, tint: tint, summary: summary)
            HStack {
                Text(detail).foregroundStyle(.secondary)
                Spacer()
                Label(action, systemImage: icon).foregroundStyle(.tint).fontWeight(.medium)
            }.font(.caption).frame(minHeight: 20)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
