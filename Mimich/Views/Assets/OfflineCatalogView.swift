import SwiftUI

/// The two trailing buttons occupy the same slots throughout verification and reconnect.
struct CatalogToolbarActions: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(GridMetrics.thumbnailSizeKey) private var size = GridMetrics.defaultSize
    let launch: AppModel.CatalogLaunch
    let width: CGFloat
    @Binding var savedOnly: Bool
    @State private var showingIndex = false
    @State private var showingAccount = false

    private var connecting: Bool {
        if case .launching = app.phase { return true }
        return false
    }

    var body: some View {
        let page = launch.browser.page
        let height = MimichChromeMetrics.primaryPillHeight
        let account = app.entries.first { $0.id == app.currentAccountID }
        HStack(spacing: MimichChromeMetrics.pillClusterInset) {
            if !savedOnly, page != .library, page != .map {
                ViewOptionsButton(scope: scope(page.optionsSource)) {
                    if page.isTimeline {
                        TimelineDisplayOptions(columnZoom: .init(viewportWidth: width), browsing: launch.browser.options,
                                               source: page.optionsSource, supportsDateAdded: true)
                    } else {
                        TimelineThumbnailSizeControl(thumbnailSize: $size,
                                                     columnZoom: .init(viewportWidth: width, spacing: MimichCoverGrid.spacing),
                                                     naturalAspect: false)
                    }
                }
                .id(page)
                .frame(width: height, height: height)
                .mimichPageToolGlass(interactive: true)
            }
            Button { showingIndex.toggle() } label: {
                Group {
                    if connecting { ProgressView().controlSize(.small) }
                    else { Image(systemName: "wifi.slash").mimichIcon(.toolbar) }
                }
                .transition(.opacity)
                .frame(width: height, height: height)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: connecting)
                .contentShape(Circle())
            }
            .buttonStyle(MimichControlStyle(selected: showingIndex))
            .adaptiveGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Library Index")
            .accessibilityValue(connecting ? Text("Connecting…") : Text("Offline"))
            .help("Library Index")
            .popover(isPresented: $showingIndex) {
                ViewOptionsPanel(title: "Library Index") {
                    if connecting { Text("Connecting…") }
                    else { Label("Offline", systemImage: "wifi.slash") }
                    LibraryIndexCoverageRows(saved: launch.coverage)
                    if let synced = launch.coverage.lastSync {
                        Text("Synced \(synced, format: .dateTime.month().day().hour().minute())")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            Button { showingAccount.toggle() } label: {
                UserInitials(name: account?.name ?? "", email: account?.email ?? "", avatarColor: nil,
                             size: MimichChromeMetrics.primaryControlHeight)
                    .frame(width: height, height: height)
                    .contentShape(Circle())
            }
            .buttonStyle(MimichControlStyle(selected: showingAccount))
            .adaptiveGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Account")
            .help("Account")
            .popover(isPresented: $showingAccount) {
                ViewOptionsPanel(title: "Account") {
                    if let account {
                        Text(account.name)
                        Text(account.email).foregroundStyle(.secondary)
                    }
                    if app.offlineLaunch != nil {
                        Toggle("Saved Media", isOn: $savedOnly)
                            .onChange(of: savedOnly) { showingAccount = false }
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : MimichChromeMetrics.backAnimation, value: page)
        .animation(reduceMotion ? nil : MimichChromeMetrics.backAnimation, value: savedOnly)
    }

    private func scope(_ source: GridSource?) -> ViewOptionsScope {
        guard let source else { return ViewOptionsScope() }
        let options = launch.browser.options
        return ViewOptionsScope(filters: options[source].filterTitles) { options[source].showAllItems() }
    }
}

/// A verified account replaces this surface. Every read here is local and bound to the launch lease.
struct OfflineCatalogView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.mimichNavigationScroll) private var navigationScroll
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let launch: AppModel.CatalogLaunch
    let controlsTop: CGFloat
    let width: CGFloat
    let tab: MimichTab
    @Bindable var search: SearchFieldModel
    @Binding var savedOnly: Bool
    @State private var selection: IndexedAsset?
    @State private var mapCamera = CatalogMap.Camera()
    @State private var lastResultsQuery = ""
    @State private var reconnectWidth: CGFloat = 0
    @State private var files: [String: OfflinePhoto] = [:]

    private var browser: CatalogBrowser { launch.browser }
    private var contentTop: CGFloat { controlsTop + MimichChromeMetrics.secondaryRowHeight }

    /// Snapshot the destination so a departing page and a cancelled swipe keep their own content.
    private struct Route: Hashable {
        let tab: MimichTab
        let page: CatalogBrowser.Page
        let depth: Int
        let results: Bool

        func precedes(_ other: Route) -> Bool {
            if tab != other.tab { return tab.order < other.tab.order }
            if depth != other.depth { return depth < other.depth }
            return !results && other.results
        }
    }

    private var query: String { search.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func route(_ tab: MimichTab, depth: Int? = nil, landing: Bool = false) -> Route {
        let path = browser.path(for: tab.localRoot)
        let stack = path.prefix(depth ?? path.count)
        let page = stack.last ?? tab.localRoot
        return Route(tab: tab, page: page, depth: stack.count, results: page == .search && !landing && !query.isEmpty)
    }

    private func previewRoute(_ preview: PageSwipePreview) -> Route? {
        switch preview.target {
        case .tab(let target, _): route(target)
        case .back(.path(_, let depth)): route(tab, depth: depth - 1)
        case .back(.search): route(.search, landing: true)
        default: nil
        }
    }

    private var reconnect: some View {
        let offline = if case .signedOut = app.phase { true } else { false }
        return ZStack {
            if offline {
                Button { Task { await app.retryOfflineValidation() } } label: {
                    Text("Reconnect").font(.callout)
                        .padding(.horizontal, MimichChromeMetrics.pillLabelInset)
                        .frame(height: MimichChromeMetrics.compactControlHeight)
                        .contentShape(Capsule())
                }
                .buttonStyle(MimichControlStyle())
                .mimichTabCapsule(height: MimichChromeMetrics.compactPillHeight)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { reconnectWidth = $0 }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: offline)
    }

    var body: some View {
        let page = browser.page
        Group {
            if savedOnly, let saved = app.offlineLaunch {
                OfflinePhotosView(launch: saved)
                    .padding(.top, controlsTop)
            } else {
                MimichPagePush(destination: route(tab), isBackward: { $1.precedes($0) },
                               width: width, reduceMotion: reduceMotion, previewRoute: previewRoute) { route in
                    pageLayer(route)
                        .environment(\.mimichBackdropRoute, route.tab.destination)
                        .onAppear { browser.traceTab(route.page) }
                }
                .clipShape(MimichPageSlideClip())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .transition(reduceMotion ? .identity : .opacity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: savedOnly)
        .onChange(of: query, initial: true) {
            // Clearing the editor starts a push. Keep the departing results until it settles.
            if !query.isEmpty { lastResultsQuery = query }
        }
        .onChange(of: query.isEmpty) { navigationScroll?.reveal() }
        .onChange(of: selection?.id) { if selection != nil { navigationScroll?.reveal() } }
        .modifier(MimichNavigationInset(overlayTop: controlsTop, fadesControls: false) {
            if !savedOnly {
                if let source = page.optionsSource, source.supportsDateGrouping {
                    MimichTimelineGrouping(current: browser.options.timelineModes[source] ?? .days, usesPageCapsule: true) {
                        browser.options.timelineModes[source] = $0
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .trailing) { reconnect }
                    .padding(.horizontal, GridMetrics.tileInset)
                    .frame(height: MimichChromeMetrics.secondaryRowHeight)
                } else if page == .search || page == .library {
                    reconnect
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, GridMetrics.tileInset)
                        .frame(height: MimichChromeMetrics.secondaryRowHeight)
                } else {
                    HStack(spacing: 12) {
                        if page.isTimeline, page.album == nil {
                            TimelineDatePill(title: page.title, isCurrent: true)
                        } else if !page.isTimeline {
                            Text(page.title).font(.headline).lineLimit(1).truncationMode(.middle)
                        }
                        if page == .map {
                            Text("\(launch.coverage.locations) assets").foregroundStyle(.secondary)
                        }
                        Spacer()
                        reconnect
                    }
                    .padding(.horizontal, GridMetrics.tileInset)
                    .frame(height: MimichChromeMetrics.secondaryRowHeight)
                }
            }
        })
        .sheet(item: $selection) { row in
            VStack {
                CatalogArtwork(launch: launch, row: row, saved: file(row.id, preview: true), preview: true)
                if row.video { Text("Video poster only").foregroundStyle(.secondary) }
                Button("Done") { selection = nil }.keyboardShortcut(.cancelAction)
            }
            .padding().frame(width: 720, height: 500)
        }
        .task(id: app.offlineLaunch?.snapshot.directory) {
            guard let saved = app.offlineLaunch else { files = [:]; return }
            var all = saved.initialPage
            while all.count < saved.snapshot.count, launch.lease.valid, !Task.isCancelled {
                guard let next = try? await saved.store.page(saved.snapshot, from: all.count), !next.isEmpty else { break }
                all += next
            }
            guard launch.lease.valid, !Task.isCancelled else { return }
            files = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private func file(_ id: String, preview: Bool = false) -> URL? {
        guard let file = files[id], let saved = app.offlineLaunch else { return nil }
        return saved.snapshot.file(preview ? file.previewName ?? file.imageName : file.imageName ?? file.previewName)
    }

    /// Keep the library shortcuts on the sliding page and fade the search filters in place,
    /// just as the signed-in Library and Search pages do. Reconnect stays with the window.
    @ViewBuilder private func pageLayer(_ route: Route) -> some View {
        let layer = content(route)
            .padding(.top, route.page.isTimeline ? 0 : contentTop)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        switch route.page {
        case .library:
            layer
                .modifier(MimichNavigationInset(overlayTop: controlsTop, fadesControls: false) {
                    CatalogLibraryUtilities(launch: launch)
                        .padding(.horizontal, reconnectWidth + GridMetrics.tileInset)
                })
                .environment(\.mimichNativePrimaryToolbar, true)
                .mimichSlidingPageContent()
        case .search:
            // SearchLandingView already moves its scroll content.
            layer
                .mimichSlidingPageContent(route.results || browser.searchShortcuts.isEmpty)
                .modifier(MimichNavigationInset(overlayTop: controlsTop) {
                    searchControls
                })
                .environment(\.mimichNativePrimaryToolbar, true)
        default:
            layer.mimichSlidingPageContent()
        }
    }

    private var searchControls: some View {
        let canDock = !search.expanded && selection == nil
        let docked = canDock && navigationScroll?.docked(for: .search) == true
        return SearchFilterControls(query: $search.query, popover: search.filterPopover, canPresentPopover: !docked)
            .alignMimichSecondaryBar()
            .dockMimichSecondaryBar(canDock)
            .traceMimichFrame("searchFilters", duringPush: true)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                if width > 690 {
                    Text("Search saved collections").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, GridMetrics.tileInset)
            .frame(height: MimichChromeMetrics.secondaryRowHeight)
    }

    @ViewBuilder private func content(_ route: Route) -> some View {
        let page = route.page
        switch page {
        case .map:
            VStack(spacing: 8) {
                CatalogMap(browser: browser, camera: mapCamera, maps: launch.maps)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if browser.categories.contains(.places) {
                    CatalogLibraryRow(launch: launch, card: .places, saved: { file($0) }, selection: $selection)
                }
            }
        case .library:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(browser.shortcuts, id: \.self) { card in
                        CatalogLibraryRow(launch: launch, card: card, saved: { file($0) }, selection: $selection)
                            .browseSection(card.rawValue, in: browser.options.library)
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, GridMetrics.tileInset)
            }
            .rememberPosition(browser.options.library, ids: browser.shortcuts.map(\.rawValue))
        case .search:
            if route.results {
                CatalogDirectory(launch: launch, categories: browser.categories,
                                 search: query.isEmpty ? lastResultsQuery : query, saved: { file($0) })
            } else if browser.searchShortcuts.isEmpty {
                ContentUnavailableView("Search saved collections", systemImage: "magnifyingglass")
                    .onAppear { browser.traceTab(.search, ready: true) }
            } else {
                searchLanding
                    .onAppear { browser.traceTab(.search, ready: true) }
            }
        case .card(let card) where card.selection(GridArrangement()) == nil:
            CatalogDirectory(launch: launch, categories: [card], search: "", saved: { file($0) })
        default:
            CatalogTimeline(launch: launch, page: page, contentTop: contentTop, saved: { file($0) }, selection: $selection)
                .id(page.optionsSource.map { browser.options[$0] })
        }
    }

    private var searchLanding: some View {
        let cards = browser.searchShortcuts
        let recent = cards.filter { $0 == .recentlyTaken || $0 == .recentlyAdded }
        func row(_ card: LibraryCard) -> AnyView {
            AnyView(CatalogLibraryRow(launch: launch, card: card, saved: { file($0) }, selection: $selection))
        }
        return SearchLandingView(memory: browser.options.search, query: search.query, recent: [], places: [],
                                 select: search.restore, clearHistory: {},
                                 peopleRow: cards.contains(.people) ? row(.people) : nil,
                                 recentAssets: recent.isEmpty ? nil : AnyView(VStack(alignment: .leading, spacing: 18) {
                                     ForEach(recent, id: \.self) { card in row(card) }
                                 }),
                                 openPlaces: { browser.select(.map) },
                                 canDockControls: !search.expanded && selection == nil,
                                 localPlacesRow: cards.contains(.places) ? row(.places) : nil)
    }
}

private struct CatalogLibraryUtilities: View {
    let launch: AppModel.CatalogLaunch
    @State private var unavailable: LocalizedStringResource?

    var body: some View {
        let browser = launch.browser
        MimichLibraryUtilities(showsTags: browser.categories.contains(.tags),
                               showsFolders: browser.categories.contains(.folders),
                               showsWorkflows: true, showsLockedFolder: launch.supportsLockedFolder) { item, title in
            switch item {
            case .explore(.tags): browser.open(.card(.tags))
            case .explore(.folders): browser.open(.card(.folders))
            default: unavailable = title
            }
        }
        .popover(isPresented: Binding(get: { unavailable != nil }, set: { if !$0 { unavailable = nil } })) {
            if let unavailable {
                VStack(alignment: .leading, spacing: 8) {
                    Text(unavailable).font(.headline)
                    Label("Unavailable Offline", systemImage: "icloud.slash")
                }
                .padding()
            }
        }
    }
}

private extension CatalogBrowser.Page {
    var album: Album? {
        if case .detail(let entry) = self { return entry.album }
        return nil
    }

    var isTimeline: Bool {
        switch self {
        case .library, .search, .map: false
        case .card(let card): card.selection(GridArrangement()) != nil
        default: true
        }
    }

    var title: String {
        switch self {
        case .photos: String(localized: "Photos")
        case .videos: String(localized: "Videos")
        case .map: String(localized: "Map")
        case .mapSelection: String(localized: "Photos in This Area")
        case .library: String(localized: "Library")
        case .search: String(localized: "Search")
        case .card(let card): String(localized: card.title)
        case .detail(let entry): entry.title
        }
    }
}

private extension LibraryCard {
    var symbol: String {
        switch self {
        case .favorites: "heart"
        case .recentlyTaken: MimichSymbol.recentlyTaken
        case .recentlyAdded: MimichSymbol.recentlyAdded
        case .people: "person.2"
        case .folders: "folder"
        case .places: "mappin.and.ellipse"
        case .memories: "memories"
        case .tags: "tag"
        default: "rectangle.stack"
        }
    }
}

private struct CatalogLibraryRow: View {
    let launch: AppModel.CatalogLaunch
    let card: LibraryCard
    let saved: (String) -> URL?
    @Binding var selection: IndexedAsset?
    @State private var previews: [IndexedAsset] = []

    var body: some View {
        let entries = (launch.browser.directories[card] ?? []).prefix(12)
        MimichBrowseRow(title: card.title, symbol: card.symbol, open: { launch.browser.open(.card(card)) }) {
            ForEach(previews) { row in
                CatalogPreview(launch: launch, row: row, saved: saved(row.id)) { selection = row }
            }
            ForEach(entries) { entry in
                CatalogEntryCard(launch: launch, entry: entry, saved: entry.cover.flatMap(saved))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task {
            let browser = launch.browser
            if browser.categories.contains(card) {
                await browser.load(card)
            } else if let sections = try? await browser.sections(for: .card(card)) {
                var rows: [IndexedAsset] = []
                for section in sections where rows.count < 12 {
                    guard let batch = try? await browser.rows(section, offset: 0, limit: 12 - rows.count) else { break }
                    rows += batch
                }
                guard !Task.isCancelled, launch.lease.valid else { return }
                previews = rows
            }
            browser.traceTab(.library, ready: true)
        }
    }
}

private struct CatalogPreview: View {
    @Environment(\.mimichBrowseCardWidth) private var width
    let launch: AppModel.CatalogLaunch
    let row: IndexedAsset
    let saved: URL?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            CatalogArtwork(launch: launch, row: row, saved: saved, preview: false)
                .frame(width: width ?? 144, height: (width ?? 144) * 0.75)
                .mimichHoverCover(in: .rect(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mimichMediaTarget()
        .accessibilityLabel(row.video ? "Open video poster" : "Open cached photo")
    }
}

private struct CatalogEntryCard: View {
    @Environment(\.mimichBrowseCardWidth) private var width
    let launch: AppModel.CatalogLaunch
    let entry: CatalogBrowser.Entry
    let saved: URL?

    var body: some View {
        Button { launch.browser.open(.detail(entry)) } label: {
            VStack(spacing: 6) {
                CatalogCover(launch: launch, entry: entry, saved: saved)
                if let album = entry.album {
                    AlbumCellLabels(album: album, sortBy: launch.browser.options.albumSort)
                        .padding(.horizontal, 4)
                } else if let count = entry.count {
                    Text("\(count) items").font(.caption).foregroundStyle(.secondary)
                }
                if entry.album == nil {
                    Text(entry.title).font(.callout.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
                }
            }
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mimichMediaTarget()
    }
}

private struct CatalogDirectory: View {
    @AppStorage(GridMetrics.thumbnailSizeKey) private var size = GridMetrics.defaultSize
    let launch: AppModel.CatalogLaunch
    let categories: [LibraryCard]
    let search: String
    let saved: (String) -> URL?
    @State private var finished = false

    var body: some View {
        let groups = categories.map { card in
            (card: card, entries: search.isEmpty ? launch.browser.directories[card] ?? [] : launch.browser.matches(search, in: card))
        }.filter { !$0.entries.isEmpty }
        Group {
            if !groups.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(groups, id: \.card) { group in
                            if !search.isEmpty { Text(group.card.title).font(.headline) }
                            LazyVGrid(columns: MimichCoverGrid.columns(at: size), spacing: MimichCoverGrid.rowSpacing) {
                                ForEach(group.entries) { entry in
                                    CatalogEntryCard(launch: launch, entry: entry, saved: entry.cover.flatMap(saved))
                                }
                            }
                        }
                    }.padding(GridMetrics.tileInset)
                }
            } else if !finished {
                MimichCoverGrid.Loading(people: categories == [.people])
            } else if !search.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                ContentUnavailableView("No Saved Collections", systemImage: "internaldrive")
            }
        }
        .task(id: categories) {
            for card in categories {
                guard !Task.isCancelled else { return }
                await launch.browser.load(card)
            }
            if !Task.isCancelled {
                finished = true
                if search.isEmpty, let card = categories.first {
                    launch.browser.traceTab(.card(card), ready: true)
                } else {
                    launch.browser.traceTab(.search, ready: true)
                }
            }
        }
    }
}

private struct CatalogCover: View {
    let launch: AppModel.CatalogLaunch
    let entry: CatalogBrowser.Entry
    let saved: URL?
    @State private var image: CGImage?
    @State private var ready = false
    @State private var placeholder: CGImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let person = entry.card == .people
        Color.clear.aspectRatio(person ? 1 : 4.0 / 3, contentMode: .fit)
            .overlay {
                TimelineTilePlaceholder()
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if ready {
                    if let placeholder {
                        Image(decorative: placeholder, scale: 1).resizable().scaledToFill()
                    }
                    Image(systemName: entry.card.symbol).font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .mimichHoverCover(in: .rect(cornerRadius: person ? 1000 : 10))
            .task(id: saved) {
                var result: CGImage?
                if case .person(let id) = entry.source {
                    result = await launch.artwork(id, preview: false, person: true)
                } else if let id = entry.cover {
                    result = await launch.artwork(id, preview: false, saved: saved)
                }
                guard launch.lease.valid, !Task.isCancelled else { return }
                var fallback: CGImage?
                if result == nil, let hash = entry.coverHash {
                    fallback = await ThumbHash.placeholder(base64: hash)
                }
                guard launch.lease.valid, !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    image = result
                    placeholder = fallback
                    ready = true
                }
            }
    }
}

private struct CatalogTimeline: View {
    let launch: AppModel.CatalogLaunch
    let page: CatalogBrowser.Page
    let contentTop: CGFloat
    let saved: (String) -> URL?
    @Binding var selection: IndexedAsset?
    @State private var sections: [CatalogBrowser.Section]?
    @State private var unavailable = false
    @State private var rail = MimichTimelineRailLayout()
    @State private var currentMonth: String?
    @AppStorage(GridMetrics.thumbnailSizeKey) private var size = GridMetrics.defaultSize
    @AppStorage(GridMetrics.aspectRatioKey) private var natural = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var mode: LibraryMode? {
        guard let source = page.optionsSource, source.supportsDateGrouping else { return nil }
        return launch.browser.options.timelineModes[source] ?? .days
    }

    @ViewBuilder private var albumHeading: some View {
        if let album = page.album {
            AlbumHeading(count: album.assetCount, start: album.startDate, end: album.endDate) {
                Text(album.albumName).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            } details: {
                EmptyView()
            }
        }
    }

    var body: some View {
        Group {
            if let sections, !sections.isEmpty {
                GeometryReader { geometry in
                    let hasRail = sections.count > 1
                    let columns = GridMetrics.ColumnZoom(viewportWidth: geometry.size.width).layout(at: size, withRail: hasRail)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: columns.spacing) {
                                if page.album != nil { albumHeading.padding(.horizontal, -GridMetrics.tileInset) }
                                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                                    CatalogMonth(launch: launch, page: page, section: section, columns: columns, natural: natural,
                                                 mode: mode, previousMonth: index > 0 ? sections[index - 1].id : nil,
                                                 saved: saved, selection: $selection)
                                }
                            }
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: mode)
                            .scrollTargetLayout()
                            .padding(.horizontal, GridMetrics.tileInset)
                            .padding(.bottom, 20)
                            .readTimelineScroller(hasRail ? rail : nil)
                        }
                        .timelineScrollMargins(top: contentTop, rail: hasRail ? rail : nil)
                        .scrollPosition(id: $currentMonth, anchor: .top)
                        .padding(.trailing, columns.reservedWidth)
                        .overlay(alignment: .trailing) {
                            if hasRail {
                                MimichDateRail(sections: sections.map { (id: $0.id, count: $0.count) },
                                               current: currentMonth, layout: rail, dateControlMargin: contentTop) { stop in
                                    proxy.scrollTo(stop.section, anchor: .top)
                                }
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    albumHeading
                    if unavailable {
                        ContentUnavailableView("Unavailable Offline", systemImage: "icloud.slash",
                                               description: Text("Reconnect to finish indexing this collection."))
                    } else if sections != nil {
                        ContentUnavailableView("No Items", systemImage: "photo")
                    } else {
                        TimelineLoadingView(withRail: page == .photos || page == .videos)
                    }
                }
                .padding(.top, contentTop)
            }
        }
        .task {
            let result = try? await launch.browser.sections(for: page)
            guard launch.lease.valid, !Task.isCancelled else { return }
            sections = result
            unavailable = result == nil
            if result?.isEmpty != false { launch.browser.traceTab(page, ready: true) }
            if page == .photos, result?.isEmpty != false { await launch.browser.preload() }
        }
    }
}

/// Measure each new placeholder before fetching. The previous page can push it offscreen.
private struct CatalogPageLoader: ViewModifier {
    let load: @MainActor () async -> Void
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            .task(id: visible) {
                if visible { await load() }
            }
    }
}

private struct CatalogMonth: View {
    let launch: AppModel.CatalogLaunch
    let page: CatalogBrowser.Page
    let section: CatalogBrowser.Section
    let columns: GridColumns
    let natural: Bool
    let mode: LibraryMode?
    let previousMonth: String?
    let saved: (String) -> URL?
    @Binding var selection: IndexedAsset?
    @State private var rows: [IndexedAsset] = []
    @State private var offset = 0
    @State private var failed = false

    var body: some View {
        let available = section.selection == nil ? section.members.count : section.count
        VStack(alignment: .leading, spacing: columns.spacing) {
            if !rows.isEmpty {
                loadedRows
            } else if !section.id.isEmpty {
                TimelineDateChip(title: ImmichDate.monthTitle(section.id))
            }
            if !failed, offset < available {
                let start = offset
                HStack(spacing: columns.spacing) {
                    ForEach(0..<min(columns.count, available - start), id: \.self) { _ in
                        TimelineTilePlaceholder().frame(width: columns.tileSide, height: columns.tileSide)
                            .clipShape(.rect(cornerRadius: natural ? 6 : 0))
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .modifier(CatalogPageLoader {
                    let count = min(120, available - start)
                    let batch = try? await launch.browser.rows(section, offset: start, limit: count)
                    guard !Task.isCancelled, launch.lease.valid, offset == start else { return }
                    guard let batch else { failed = true; return }
                    rows += batch
                    offset += count
                })
                .id(start)
            } else if failed || rows.count < section.count {
                Label("Some items are unavailable offline", systemImage: "icloud.slash").foregroundStyle(.secondary)
            }
        }
        .task(id: rows.isEmpty) {
            if !rows.isEmpty { launch.browser.traceTab(page, ready: true) }
            guard !rows.isEmpty, launch.browser.page == .photos,
                  section.id == launch.browser.opening.first?.id else { return }
            await launch.browser.preload()
        }
    }

    private var loadedRows: some View {
        let gallery = natural && columns.tileSide > 0
            ? JustifiedGallery(width: columns.width, target: columns.tileSide, spacing: columns.spacing) : nil
        let ratios: (Int, Int) -> Double? = { _, i in AssetItem(indexed: rows[i]).gridRatio }
        var grouping = TimelineGrouping(mode: mode ?? .months)
        if mode != nil {
            let byUpload = section.selection?.feed.byUpload == true
            let runs = grouping.runs(count: rows.count) { byUpload ? rows[$0].added : rows[$0].taken }
            grouping.append(section: 0, id: section.id, runs: runs)
        } else {
            let title = section.id.isEmpty ? nil : ImmichDate.monthTitle(section.id)
            grouping.appendBucket(section: 0, id: section.id, title: title, count: rows.count)
        }
        let groups = grouping.layout(columns: columns.count, gallery: gallery, ratio: ratios)
        return LazyVStack(alignment: .leading, spacing: columns.spacing) {
            ForEach(groups) { group in
                let day = TimelineDayRow(days: group.days)
                if day.isShared {
                    let tiles = group.rows.first.flatMap { gallery?.tiles(in: $0, days: group.days, ratio: ratios) }
                    day.header(columns: columns, tiles: tiles)
                } else if let title = group.title, mode != .years || previousMonth?.prefix(4) != section.id.prefix(4) {
                    TimelineDateChip(title: title, day: mode == .days ? group.date : nil)
                }
                if let gallery {
                    ForEach(group.rows) { line in
                        HStack(spacing: columns.spacing) {
                            ForEach(gallery.tiles(in: line, days: group.days, ratio: ratios)) { tile in
                                cell(rows[tile.index]).frame(width: tile.frame.width, height: line.height)
                                    .padding(.leading, tile.leading)
                            }
                        }
                    }
                } else if let slice = group.slices.first {
                    LazyVGrid(columns: columns.items, spacing: columns.spacing) {
                        ForEach(slice.indices, id: \.self) { index in
                            cell(rows[index]).aspectRatio(1, contentMode: .fit)
                                .padding(.horizontal, day.inset)
                                .offset(x: day.offset(column: index - slice.indices.lowerBound))
                        }
                    }
                }
            }
        }
    }

    private func cell(_ row: IndexedAsset) -> some View {
        Button { selection = row } label: {
            CatalogArtwork(launch: launch, row: row, saved: saved(row.id), preview: false)
                .id(row.id)
                .mimichHoverCover(in: .rect(cornerRadius: natural ? 6 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mimichMediaTarget()
        .accessibilityLabel(row.video ? "Open video poster" : "Open cached photo")
    }
}

private struct CatalogArtwork: View {
    let launch: AppModel.CatalogLaunch
    let row: IndexedAsset
    let saved: URL?
    let preview: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: CGImage?
    @State private var unavailable = false

    var body: some View {
        let globe = !preview && AssetItem(indexed: row).showsGlobe
        Color.clear
            .overlay {
                if !globe { TimelineTilePlaceholder() }
                if let image {
                    Image(decorative: image, scale: 1).resizable()
                        .aspectRatio(contentMode: preview || globe ? .fit : .fill)
                }
                if unavailable {
                    Label("Unavailable offline", systemImage: "icloud.slash")
                        .labelStyle(.iconOnly).padding(6).background(.regularMaterial, in: Circle())
                }
            }
            .clipped()
            .task(id: saved) {
                let result = await launch.artwork(row.id, preview: preview, globe: globe, saved: saved)
                guard !Task.isCancelled, launch.lease.valid else { return }
                var placeholder: CGImage?
                if result == nil, !preview, !globe, let hash = row.thumbhash {
                    placeholder = await ThumbHash.placeholder(base64: hash)
                }
                guard !Task.isCancelled, launch.lease.valid else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    image = result ?? placeholder
                    unavailable = result == nil
                }
            }
    }
}
