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
            if !savedOnly, page != .library {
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let launch: AppModel.CatalogLaunch
    let controlsTop: CGFloat
    @Binding var savedOnly: Bool
    @State private var selection: IndexedAsset?
    @State private var search = ""
    @State private var files: [String: OfflinePhoto] = [:]

    private var browser: CatalogBrowser { launch.browser }
    private var contentTop: CGFloat { controlsTop + MimichChromeMetrics.secondaryRowHeight }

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
                content(page)
                    .id(page)
                    .padding(.top, page.isTimeline ? 0 : contentTop)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .transition(reduceMotion ? .identity : .opacity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: page)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: savedOnly)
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
                } else {
                    HStack(spacing: 12) {
                        if page.isTimeline {
                            TimelineDatePill(title: page.title, isCurrent: true)
                        } else {
                            Text(page.title).font(.headline).lineLimit(1).truncationMode(.middle)
                        }
                        if page == .search {
                            TextField("Search saved collections", text: $search)
                                .textFieldStyle(.roundedBorder).frame(maxWidth: 320)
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

    @ViewBuilder private func content(_ page: CatalogBrowser.Page) -> some View {
        switch page {
        case .library:
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                    ForEach(browser.shortcuts, id: \.self) { card in
                        Button { browser.open(.card(card)) } label: {
                            Label(card.title, systemImage: card.symbol)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding().background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
                        }.buttonStyle(.plain)
                    }
                }.padding(GridMetrics.tileInset)
            }
        case .search:
            CatalogDirectory(launch: launch, categories: browser.categories, search: search, saved: { file($0) })
        case .card(let card) where card.selection(GridArrangement()) == nil:
            CatalogDirectory(launch: launch, categories: [card], search: "", saved: { file($0) })
        default:
            CatalogTimeline(launch: launch, page: page, contentTop: contentTop, saved: { file($0) }, selection: $selection)
                .id(page.optionsSource.map { browser.options[$0] })
        }
    }
}

private extension CatalogBrowser.Page {
    var isTimeline: Bool {
        switch self {
        case .library, .search: false
        case .card(let card): card.selection(GridArrangement()) != nil
        default: true
        }
    }

    var title: String {
        switch self {
        case .photos: String(localized: "Photos")
        case .videos: String(localized: "Videos")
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

private struct CatalogDirectory: View {
    @AppStorage(GridMetrics.thumbnailSizeKey) private var size = GridMetrics.defaultSize
    let launch: AppModel.CatalogLaunch
    let categories: [LibraryCard]
    let search: String
    let saved: (String) -> URL?
    @State private var finished = false

    var body: some View {
        let entries = categories.flatMap { launch.browser.directories[$0] ?? [] }
            .filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
        Group {
            if !entries.isEmpty {
                ScrollView {
                    LazyVGrid(columns: MimichCoverGrid.columns(at: size), spacing: MimichCoverGrid.rowSpacing) {
                        ForEach(entries) { entry in
                            Button { launch.browser.open(.detail(entry)) } label: {
                                VStack(spacing: 6) {
                                    CatalogCover(launch: launch, entry: entry, saved: entry.cover.flatMap(saved))
                                    Text(entry.title).lineLimit(1).truncationMode(.middle)
                                    if categories.count > 1 { Text(entry.card.title).font(.caption).foregroundStyle(.secondary) }
                                }
                            }.buttonStyle(.plain)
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
            if !Task.isCancelled { finished = true }
        }
    }
}

private struct CatalogCover: View {
    let launch: AppModel.CatalogLaunch
    let entry: CatalogBrowser.Entry
    let saved: URL?
    @State private var image: CGImage?
    @State private var ready = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let person = entry.card == .people
        Color.clear.aspectRatio(person ? 1 : 4.0 / 3, contentMode: .fit)
            .overlay {
                TimelineTilePlaceholder()
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if ready {
                    Image(systemName: entry.card.symbol).font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: person ? 1000 : 10))
            .task(id: saved) {
                var result: CGImage?
                if case .person(let id) = entry.source {
                    result = await launch.artwork(id, preview: false, person: true)
                } else if let id = entry.cover,
                          let rows = try? await launch.store.members([id], lease: launch.lease), !rows.isEmpty {
                    result = await launch.artwork(id, preview: false, saved: saved)
                }
                guard launch.lease.valid, !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { image = result; ready = true }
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

    var body: some View {
        Group {
            if let sections, !sections.isEmpty {
                GeometryReader { geometry in
                    let hasRail = sections.count > 1
                    let columns = GridMetrics.ColumnZoom(viewportWidth: geometry.size.width).layout(at: size, withRail: hasRail)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: columns.spacing) {
                                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                                    CatalogMonth(launch: launch, section: section, columns: columns, natural: natural,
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
            } else if unavailable {
                ContentUnavailableView("Unavailable Offline", systemImage: "icloud.slash",
                                       description: Text("Open this collection while connected to save its contents."))
                    .padding(.top, contentTop)
            } else if sections != nil {
                ContentUnavailableView("No Items", systemImage: "photo")
                    .padding(.top, contentTop)
            } else {
                TimelineLoadingView(withRail: page == .photos || page == .videos)
                    .padding(.top, contentTop)
            }
        }
        .task {
            let result = try? await launch.browser.sections(for: page)
            guard launch.lease.valid, !Task.isCancelled else { return }
            sections = result
            unavailable = result == nil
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
                    TimelineDateChip(title: title)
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
                .clipShape(.rect(cornerRadius: natural ? 6 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                } else if unavailable {
                    Label("Unavailable offline", systemImage: "icloud.slash")
                        .labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            .clipped()
            .task(id: saved) {
                let result = await launch.artwork(row.id, preview: preview, globe: globe, saved: saved)
                guard !Task.isCancelled, launch.lease.valid else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    image = result
                    unavailable = result == nil
                }
            }
    }
}
