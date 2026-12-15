import SwiftUI
import BrowserCore

/// Both engines filter local metadata. Only an explicit action opens a store page.
struct ExtensionDiscoveryControls: View {
    @Binding var storeInput: String
    @Binding var category: EngineExtensionSuggestion.Category?
    let busy: Bool
    let browse: (String) -> Void

    var body: some View {
        HStack {
            TextField("Filter suggestions or paste a store link or ID", text: $storeInput)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Filter suggestions, search the Chrome Web Store or paste a listing link or extension ID")
                .onSubmit { browse(storeInput) }
            Button(storeInput.isEmpty ? "Browse Store" : "Open in Store", systemImage: "storefront") {
                browse(storeInput)
            }.disabled(busy)
        }
        Picker("Suggestions", selection: $category) {
            Text("All").tag(nil as EngineExtensionSuggestion.Category?)
            ForEach(EngineExtensionSuggestion.Category.allCases, id: \.self) { value in
                Text(value.rawValue).tag(Optional(value))
            }
        }.labelsHidden().pickerStyle(.segmented)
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
