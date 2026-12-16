import Foundation

enum ChromiumNativeTabOpening: String {
    case foreground = "foreground_tab"
    case background = "background_tab"

    init?(disposition: String) { self.init(rawValue: disposition) }

    func shouldSelect(activated: Bool, selectionIsCurrent: Bool) -> Bool {
        self == .foreground && activated && selectionIsCurrent
    }

    static func savedAddress(initial: Bool, entries: [[String: Any]]) -> String? {
        if initial { return "about:blank" }
        let committed = entries.filter { $0["committed"] as? Bool == true }
        guard committed.count == 1, let address = committed[0]["url"] as? String else { return nil }
        if address == "about:blank" { return address }
        guard let url = URL(string: address), BrowserNativeURLPolicy.permits(url) else { return nil }
        return address
    }
}
