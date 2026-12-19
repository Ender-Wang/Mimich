import SwiftUI

/// The page's saved grid options, shown directly inside the timeline popover.
struct GridViewOptions: View {
    let page: GridPage
    let dateAddedAvailable: Bool
    @AppStorage private var show: GridShow
    @AppStorage private var mediaType: GridMediaType
    @AppStorage private var sortBy: GridSortBy
    @AppStorage private var order: GridOrder
    @AppStorage private var location: GridLocation

    init(page: GridPage, dateAddedAvailable: Bool) {
        self.page = page
        self.dateAddedAvailable = dateAddedAvailable
        _show = AppStorage(wrappedValue: .all, page.key("show"))
        _mediaType = AppStorage(wrappedValue: .all, page.key("mediaType"))
        _sortBy = AppStorage(wrappedValue: .dateTaken, page.key("sortBy"))
        _order = AppStorage(wrappedValue: .newestFirst, page.key("order"))
        _location = AppStorage(wrappedValue: page.defaultLocation, page.key("location"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if page.offersLocationFilter {
                optionGroup("Location", symbol: MimmichSymbol.location) {
                    Picker("Location", selection: $location) {
                        ForEach(GridLocation.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
            if page.offersFavoritesFilter, page != .library {
                Toggle(isOn: Binding(get: { show == .favorites }, set: { show = $0 ? .favorites : .all })) {
                    Label("Favorites Only", systemImage: "heart").labelStyle(MimmichIconLabelStyle())
                }
            }
            if page.offersMediaTypeFilter {
                VStack(alignment: .leading, spacing: 5) {
                    optionHeading("Media Type", symbol: MimmichSymbol.mediaType)
                    Picker("Media Type", selection: $mediaType) {
                        ForEach(GridMediaType.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                }
            }
            if page.offersSortBy {
                // Photos or videos only come from search, which can't order by upload date.
                let dateAdded = dateAddedAvailable && mediaType == .all
                optionGroup("Sort By", symbol: "calendar") {
                    Picker("Sort By", selection: Binding(get: { dateAdded ? sortBy : .dateTaken }, set: { sortBy = $0 })) {
                        ForEach(GridSortBy.allCases) { option in
                            Text(option.title).tag(option).disabled(option == .dateAdded && !dateAdded)
                        }
                    }
                    .help(dateAdded ? "Sort By" : "Date Added needs Immich v3 or later and Photos and Videos enabled.")
                }
            }
            if page.offersOrder {
                optionGroup("Order", symbol: "arrow.up.arrow.down") {
                    Picker("Order", selection: $order) {
                        ForEach(GridOrder.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
        }
    }

    private func optionHeading(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .labelStyle(MimmichIconLabelStyle())
            .font(.callout.weight(.medium))
    }

    private func optionGroup<Options: View>(_ label: LocalizedStringKey, symbol: String,
                                            @ViewBuilder options: () -> Options) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            optionHeading(label, symbol: symbol)
            options().pickerStyle(.segmented).labelsHidden()
        }
    }
}

/// Reloads a grid when its page's view options change, in this window or another.
struct GridViewOptionsReloader: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LibrarySession.self) private var session
    let page: GridPage
    let model: AssetGridModel
    @Binding var contentOpacity: Double
    @AppStorage private var show: GridShow
    @AppStorage private var mediaType: GridMediaType
    @AppStorage private var sortBy: GridSortBy
    @AppStorage private var order: GridOrder
    @AppStorage private var location: GridLocation
    @AppStorage(GridPage.libraryCameraFilterKey) private var cameraMetadataOnly = false

    private struct Request: Equatable {
        let options: GridArrangement
        let libraryRevision: Int
    }

    init(page: GridPage, model: AssetGridModel, contentOpacity: Binding<Double>) {
        self.page = page
        self.model = model
        _contentOpacity = contentOpacity
        _show = AppStorage(wrappedValue: .all, page.key("show"))
        _mediaType = AppStorage(wrappedValue: .all, page.key("mediaType"))
        _sortBy = AppStorage(wrappedValue: .dateTaken, page.key("sortBy"))
        _order = AppStorage(wrappedValue: .newestFirst, page.key("order"))
        _location = AppStorage(wrappedValue: page.defaultLocation, page.key("location"))
    }

    private var request: Request {
        let options = GridArrangement(show: page.offersFavoritesFilter ? show : .all,
                                      mediaType: page.offersMediaTypeFilter ? mediaType : .all,
                                      sortBy: page.offersSortBy ? sortBy : .dateTaken,
                                      order: page.offersOrder ? order : .newestFirst,
                                      location: page.offersLocationFilter ? location : .all,
                                      cameraMetadataOnly: page == .library && cameraMetadataOnly)
        return Request(options: options, libraryRevision: session.macGridRevision)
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
                      GridArrangement(page: page) == request.options else { return }
                guard let candidate else {
                    guard model.arrangement != request.options else { return }
                    show = applied.show
                    mediaType = applied.mediaType
                    sortBy = applied.sortBy
                    order = applied.order
                    location = applied.location
                    if page == .library { cameraMetadataOnly = applied.cameraMetadataOnly }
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
        if enabled, let page = model.source.gridPage {
            modifier(GridViewOptionsReloader(page: page, model: model, contentOpacity: contentOpacity))
        } else {
            self
        }
    }
}

extension GridPage {
    /// Back to all items, from an empty filtered page.
    func showAllItems(defaults: UserDefaults = .standard) {
        defaults.set(GridShow.all.rawValue, forKey: key("show"))
        defaults.set(GridMediaType.all.rawValue, forKey: key("mediaType"))
        defaults.set(GridLocation.all.rawValue, forKey: key("location"))
        if self == .library { defaults.set(false, forKey: Self.libraryCameraFilterKey) }
    }
}
