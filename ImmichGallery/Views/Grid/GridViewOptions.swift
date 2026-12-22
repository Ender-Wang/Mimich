import SwiftUI

extension ViewOptionsScope {
    @MainActor static func timeline(_ model: AssetGridModel, in session: LibrarySession) -> Self {
        if case .explore(.map) = model.source { return ExploreMapFilters.forWindow(session).scope }
        guard model.source.gridPage != nil else { return Self() }
        let arrangement = model.arrangement ?? session.browsing[model.source]
        return Self(filters: arrangement.filterTitles) { session.browsing[model.source].showAllItems() }
    }
}

/// The page's saved grid options, shown directly inside the timeline popover.
struct GridViewOptions: View {
    let page: GridPage
    let dateAddedAvailable: Bool
    @Binding var options: GridArrangement

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if page.offersLocationFilter {
                ViewOptionsGroup("Location", symbol: MimmichSymbol.location) {
                    Picker("Location", selection: $options.location) {
                        ForEach(GridLocation.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
            if page.offersFavoritesFilter, page != .library {
                Toggle(isOn: Binding(get: { options.show == .favorites }, set: { options.show = $0 ? .favorites : .all })) {
                    Label("Favorites Only", systemImage: "heart").labelStyle(MimmichIconLabelStyle())
                }
                .mimmichRowHover()
            }
            if page.offersMediaTypeFilter {
                ViewOptionsGroup("Media Type", symbol: MimmichSymbol.mediaType) {
                    Picker("Media Type", selection: $options.mediaType) {
                        ForEach(GridMediaType.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.radioGroup)
                }
            }
            if page.offersSortBy {
                // Photos or videos only come from search, which can't order by upload date.
                let dateAdded = dateAddedAvailable && options.mediaType == .all
                ViewOptionsGroup("Sort By", symbol: "calendar") {
                    Picker("Sort By", selection: Binding(get: { dateAdded ? options.sortBy : .dateTaken }, set: { options.sortBy = $0 })) {
                        ForEach(GridSortBy.allCases) { option in
                            Text(option.title).tag(option).disabled(option == .dateAdded && !dateAdded)
                        }
                    }
                    .help(dateAdded ? "Sort By" : "Date Added needs Immich v3 or later and Photos and Videos enabled.")
                }
            }
            if page.offersOrder {
                ViewOptionsGroup("Order", symbol: "arrow.up.arrow.down") {
                    Picker("Order", selection: $options.order) {
                        ForEach(GridOrder.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
        }
    }
}

/// Apply only the options requested by this window and collection.
struct GridViewOptionsReloader: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LibrarySession.self) private var session
    let model: AssetGridModel
    @Binding var contentOpacity: Double
    private struct Request: Equatable {
        let options: GridArrangement
        let libraryRevision: Int
    }

    private var request: Request {
        Request(options: session.browsing[model.source], libraryRevision: session.macGridRevision)
    }

    func body(content: Content) -> some View {
        let request = request
        content
            .onChange(of: request) { restoreOpacity() }
            .task(id: request) {
                guard model.source.supportsDateGrouping, let applied = model.arrangement, applied != request.options else {
                    await model.loadIfNeeded()
                    return
                }
                let candidate = await model.prepareViewOptions(request.options)
                guard !Task.isCancelled, session.macGridRevision == request.libraryRevision,
                      session.browsing[model.source] == request.options else { return }
                guard let candidate else {
                    guard model.arrangement != request.options else { return }
                    session.browsing[model.source] = applied
                    model.lastError = String(localized: "Couldn’t load the requested timeline. Your previous view options were restored.")
                    return
                }
                if !reduceMotion, model.viewerID == nil {
                    withAnimation(.easeOut(duration: 0.10)) { contentOpacity = 0.62 }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled else { return }
                if session.macGridRevision == request.libraryRevision { model.applyPreparedViewOptions(candidate) }
                restoreOpacity()
            }
            .onDisappear { contentOpacity = 1 }
    }

    private func restoreOpacity() {
        guard contentOpacity != 1 else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { contentOpacity = 1 }
    }
}

extension View {
    @ViewBuilder
    func gridViewOptionsReloader(_ model: AssetGridModel, contentOpacity: Binding<Double>, enabled: Bool = true) -> some View {
        if enabled, model.source.gridPage != nil {
            modifier(GridViewOptionsReloader(model: model, contentOpacity: contentOpacity))
        } else {
            self
        }
    }
}
