import SwiftUI

/// Search owns the draft even when its controls move between the page and window toolbars.
@MainActor @Observable final class SearchFilterPopoverState {
    var category: SearchFilterCategory?
    var draft = SearchQuery()
    var ratingsEnabled = false

    func dismiss(_ filter: SearchFilterCategory, applyingTo query: Binding<SearchQuery>) {
        guard category == filter else { return }
        MimmichUITrace.action(.searchPicker, "dismiss")
        if draft.validDates { query.wrappedValue = draft }
        category = nil
    }
}

struct SearchFilterControls: View {
    @Environment(LibrarySession.self) private var session
    @Binding var query: SearchQuery
    @Bindable var popover: SearchFilterPopoverState
    var canPresentPopover = true
    var showsContent = true

    var body: some View {
        HStack(spacing: 8) {
            ForEach(SearchFilterCategory.allCases) { filter in
                if filter != .people || session.features.facialRecognition { filterButton(filter) }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func filterButton(_ filter: SearchFilterCategory) -> some View {
        let button = Button {
            MimmichUITrace.action(.searchFilter, "togglePicker")
            let active = popover.category
            if let active { popover.dismiss(active, applyingTo: $query) }
            if active != filter {
                popover.draft = query
                popover.category = filter
            }
        } label: {
            Image(systemName: filter.symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 32, height: 32)
                .background {
                    if filter.isActive(query) { Circle().fill(.primary.opacity(0.14)) }
                }
                .opacity(showsContent ? 1 : 0)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        return Group {
            if showsContent { button.adaptiveGlass(in: Circle(), interactive: true) }
            else { button }
        }
        .accessibilityLabel(Text(filter.title))
        .traceMimmichElement(.searchFilter)
        .accessibilityAddTraits(filter.isActive(query) ? .isSelected : [])
        .help(Text(filter.title))
        .popover(isPresented: Binding(get: { canPresentPopover && popover.category == filter }, set: { showing in
            if canPresentPopover && !showing { popover.dismiss(filter, applyingTo: $query) }
        }), arrowEdge: .top) {
            SearchFiltersView(query: $popover.draft, ratingsEnabled: popover.ratingsEnabled, category: filter) {
                popover.dismiss(filter, applyingTo: $query)
            }
        }
    }
}
