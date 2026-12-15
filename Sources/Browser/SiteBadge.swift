import SwiftUI
import BrowserCore

/// A local fallback for sites with no usable icon and for tabs that haven't
/// been loaded yet. Neither the path nor the current Space changes its color.
struct SiteMonogram: Equatable {
    let letter: String
    let background: ThemeColor

    static let colors: [ThemeColor] = [
        .init(0.22, 0.32, 0.66), .init(0.39, 0.29, 0.63),
        .init(0.58, 0.23, 0.47), .init(0.67, 0.24, 0.27),
        .init(0.63, 0.32, 0.12), .init(0.22, 0.42, 0.24),
        .init(0.05, 0.42, 0.41), .init(0.14, 0.38, 0.55)
    ]

    init?(_ url: URL?) {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var host = url.host?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        guard let first = host.first, first.isLetter || first.isNumber else { return nil }
        letter = String(String(first).uppercased().prefix(1))
        // Unlike Swift's Hasher, the color stays stable across launches.
        let hash = host.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        background = Self.colors[Int(hash) % Self.colors.count]
    }
}

struct SiteBadge: View {
    let url: String
    var large = false
    var image: NSImage?

    var body: some View {
        let side: CGFloat = large ? 25 : 18
        Group {
            if EaselRoute.parse(url) != nil {
                Image(systemName: "square.stack.3d.up")
            } else if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                let address = URL(string: url)
                if let mark = SiteMonogram(address) {
                    let shape = RoundedRectangle(cornerRadius: large ? 7 : 5, style: .continuous)
                    Text(mark.letter)
                        .font(.system(size: large ? 15 : 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.75)
                        .frame(width: side, height: side)
                        .background(mark.background.color, in: shape)
                        .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                } else {
                    Image(systemName: address?.isFileURL == true ? "doc" : "globe")
                }
            }
        }
        .font(.system(size: large ? 18 : 13, weight: .medium))
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
