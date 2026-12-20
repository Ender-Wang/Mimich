import SwiftUI

enum PopoverMetrics {
    static let inset: CGFloat = 14
    static let spacing: CGFloat = 12
}

struct ViewOptionsButton<Options: View>: View {
    var filtered = false
    @ViewBuilder let options: () -> Options
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            MimmichToolbarIcon(title: "View Options", symbol: filtered
                ? "line.3.horizontal.decrease.circle.fill" : MimmichSymbol.viewOptions)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showing, arrowEdge: .top) {
            ViewOptionsPanel { options() }
        }
    }
}

struct ViewOptionsPanel<Content: View>: View {
    var title: LocalizedStringKey = "View Options"
    var minimumWidth: CGFloat? = 244
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: PopoverMetrics.spacing) {
            Text(title).font(.headline)
            content
        }
        .frame(minWidth: minimumWidth, alignment: .leading)
        .padding(PopoverMetrics.inset)
    }
}

struct ViewOptionsGroup<Content: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    let content: Content

    init(_ title: LocalizedStringKey, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol)
                .labelStyle(MimmichIconLabelStyle())
                .font(.callout.weight(.medium))
            content.pickerStyle(.segmented).labelsHidden()
        }
    }
}
