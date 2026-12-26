import SwiftUI

/// Search owns the draft even when its controls move between the page and window toolbars.
@MainActor @Observable final class SearchFilterPopoverState {
    var category: SearchFilterCategory?
    var draft = SearchQuery()
    var ratingsEnabled = false

    func dismiss(_ filter: SearchFilterCategory, applyingTo query: Binding<SearchQuery>) {
        guard category == filter else { return }
        MimichUITrace.action(.searchPicker, "dismiss")
        if draft.validDates { query.wrappedValue = draft }
        category = nil
    }
}

struct SearchFilterControls: View {
    @Environment(LibrarySession.self) private var session: LibrarySession?
    @Binding var query: SearchQuery
    @Bindable var popover: SearchFilterPopoverState
    var canPresentPopover = true
    var showsContent = true

    var body: some View {
        let chips = query.filterChips
        HStack(spacing: 8) {
            ForEach(SearchFilterCategory.allCases) { filter in
                if filter != .people || session?.features.facialRecognition != false {
                    let values = chips.compactMap { filter.fields.contains($0.id) ? $0.title : nil }
                    filterButton(filter, scope: ViewOptionsScope(active: values) { filter.clear(&query) })
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func filterButton(_ filter: SearchFilterCategory, scope: ViewOptionsScope) -> some View {
        let button = Button {
            MimichUITrace.action(.searchFilter, "togglePicker")
            let active = popover.category
            if let active { popover.dismiss(active, applyingTo: $query) }
            if active != filter {
                popover.draft = query
                popover.category = filter
            }
        } label: {
            ViewOptionsIcon(scope: scope, fixedSymbol: filter.symbol, width: 32, height: 32)
                .opacity(showsContent ? 1 : 0)
                .contentShape(Circle())
        }
        .buttonStyle(MimichControlStyle())
        return Group {
            if showsContent { button.adaptiveGlass(in: Circle(), interactive: true) }
            else { button }
        }
        .viewOptionsHelp(scope, title: filter.title)
        .traceMimichElement(.searchFilter)
        .accessibilityAddTraits(scope.isFiltered ? .isSelected : [])
        .popover(isPresented: Binding(get: { canPresentPopover && popover.category == filter }, set: { showing in
            if canPresentPopover && !showing { popover.dismiss(filter, applyingTo: $query) }
        }), arrowEdge: .top) {
            if session != nil {
                SearchFiltersView(query: $popover.draft, ratingsEnabled: popover.ratingsEnabled, category: filter) {
                    popover.dismiss(filter, applyingTo: $query)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(filter.title).font(.headline)
                    Label("Unavailable Offline", systemImage: "icloud.slash")
                }
                .padding()
            }
        }
    }
}
