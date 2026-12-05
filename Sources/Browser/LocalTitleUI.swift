import SwiftUI

struct LocalTitleRestoreAction: View {
    @ObservedObject var store: BrowserStore
    let tabID: UUID
    var body: some View { EmptyView() }
}
