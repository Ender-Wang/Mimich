import SwiftUI

enum PopoverMetrics {
    static let inset: CGFloat = 14
    static let spacing: CGFloat = 12
}

/// A grouping can describe the view without being a filter. Only membership
/// changes get the filled symbol and a reset action.
struct ViewOptionsScope {
    let value: String
    let clear: (() -> Void)?

    init(_ value: LocalizedStringResource? = nil) {
        self.value = value.map { String(localized: $0) } ?? ""
        clear = nil
    }

    init(filters: [LocalizedStringResource?], fallback: LocalizedStringResource = "All Items", clear: @escaping () -> Void) {
        self.init(active: filters.compactMap { $0 }.map { String(localized: $0) }, fallback: String(localized: fallback), clear: clear)
    }

    init(active: [String], fallback: String = "", clear: @escaping () -> Void) {
        value = active.isEmpty ? fallback : active.joined(separator: " · ")
        self.clear = active.isEmpty ? nil : clear
    }

    var isFiltered: Bool { clear != nil }
    var symbol: String { isFiltered ? "line.3.horizontal.decrease.circle.fill" : MimmichSymbol.viewOptions }
}

struct ViewOptionsIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scope: ViewOptionsScope
    /// A search category or selection menu must keep its own identity.
    var fixedSymbol: String?
    var width = MimmichChromeMetrics.primaryControlHeight
    var height = MimmichChromeMetrics.primaryControlHeight

    var body: some View {
        Image(systemName: fixedSymbol ?? scope.symbol)
            .mimmichIcon(.toolbar)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .overlay(alignment: .topTrailing) {
                if fixedSymbol != nil && scope.isFiltered {
                    Circle().fill(.tint).frame(width: 6, height: 6).offset(x: 3, y: -2)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: scope.isFiltered)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
    }
}

extension View {
    func viewOptionsHelp(_ scope: ViewOptionsScope, title: LocalizedStringResource = "View Options") -> some View {
        accessibilityLabel(Text(title))
            .accessibilityValue(Text(verbatim: scope.value))
            .accessibilityActions {
                if let clear = scope.clear { Button("Clear Filters", action: clear) }
            }
            .help(scope.value.isEmpty ? Text(title) : Text("\(Text(title)) · \(scope.value)"))
    }
}

struct ViewOptionsButton<Options: View>: View {
    var scope = ViewOptionsScope()
    @ViewBuilder let options: () -> Options
    @State private var showing = false

    var body: some View {
        Button {
            MimmichLayoutLog.event("view options requested=\(!showing)")
            showing.toggle()
        } label: { ViewOptionsIcon(scope: scope) }
            .buttonStyle(MimmichControlStyle())
            .viewOptionsHelp(scope)
            .popover(isPresented: $showing, arrowEdge: .top) {
                ViewOptionsPanel(scope: scope) { options() }
            }
    }
}

struct ViewOptionsPanel<Content: View>: View {
    var title: LocalizedStringKey = "View Options"
    var minimumWidth: CGFloat? = 244
    var scope = ViewOptionsScope()
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: PopoverMetrics.spacing) {
            HStack {
                Text(title).font(.headline)
                if let clear = scope.clear {
                    Spacer(minLength: 12)
                    Button("Clear Filters", action: clear).buttonStyle(.link).font(.callout)
                        .mimmichLabelHover()
                }
            }
            content
        }
        .frame(minWidth: minimumWidth, alignment: .leading)
        .padding(PopoverMetrics.inset)
    }
}

/// A failed request should never look like a filter with no matches.
struct CatalogLoadFailure: View {
    let title: LocalizedStringKey
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("Retry", action: retry)
        }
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
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .labelStyle(MimmichIconLabelStyle())
                .font(.callout.weight(.medium))
            content.pickerStyle(.segmented).labelsHidden().mimmichPickerHover()
        }
    }
}
