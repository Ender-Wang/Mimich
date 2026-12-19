import SwiftUI

extension View {
    /// Keep the first row below the grid's custom controls.
    @ViewBuilder
    func gridHeader<Header: View>(_ header: Header, shown: Bool = true) -> some View {
        if Header.self == EmptyView.self || !shown {
            self
        } else {
            modifier(MimmichNavigationInset { header })
        }
    }
}
