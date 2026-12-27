import SwiftUI

struct PeopleView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.mimichWindowWidth) private var windowWidth
    @Binding var search: CatalogSearch
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @State private var people: [Person] = []
    // People: the Immich web app's favorite and hidden filters, as view options.
    @WindowValue(\.peopleOptions.show) private var show
    @WindowValue(\.peopleOptions.includeHidden) private var includeHidden
    @State private var loadedScope: BrowseScope?
    @FocusState private var focusedPerson: String?
    @State private var revision = 0
    @State private var page = 1
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var requestID = UUID()
    /// A new filter's first page replaces the people shown, instead of emptying the page first.
    @State private var replacing = false
    @State private var error: String?
    @State private var editing: Person?
    @State private var merging: Person?
    @State private var mergePair: (target: Person, source: Person)?

    var body: some View {
        let displayedScope = loadedScope ?? browseScope
        Group {
            if people.isEmpty && (isLoading || (loadedScope == nil && error == nil)) {
                MimichCoverGrid.Loading(people: true)
            } else if people.isEmpty, let error {
                CatalogLoadFailure(title: "Couldn’t Load People", message: error) { revision += 1 }
            } else if people.isEmpty && (arrangement.isFiltered || !search.term.isEmpty) {
                ContentUnavailableView {
                    Label("No Matching People", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No people match the current search or filters.")
                } actions: {
                    Button("Show All People") { search = CatalogSearch(); showAllPeople() }
                }
            } else if people.isEmpty {
                ContentUnavailableView("No People", systemImage: "person.2",
                                       description: Text("People recognized by Immich appear here."))
            } else {
                ScrollView {
                    LazyVGrid(columns: MimichCoverGrid.columns(at: thumbnailSize), spacing: MimichCoverGrid.rowSpacing) {
                        ForEach(people) { person in
                            Button {
                                session.browsing.people.update(displayedScope) { $0.focus = person.id }
                                navigation.openPage(.personTimeline(person))
                            } label: {
                                // A departing grid can outlive a change to hidden-person visibility.
                                if !person.isHidden || arrangement.withHidden { PersonCell(person: person) }
                            }
                            .buttonStyle(.plain)
                            .mimichMediaTarget()
                            .focused($focusedPerson, equals: person.id)
                            .browseItem(person.id)
                            .contextMenu {
                                if session.services.catalog == nil {
                                    Button("Rename…") { editing = person }
                                    Button(person.isHidden ? "Unhide Person" : "Hide Person") {
                                        update(person, PersonEdit(isHidden: !person.isHidden))
                                    }
                                    Button("Merge…") { merging = person }
                                    Button(person.isFavorite == true ? "Unfavorite Person" : "Favorite Person") {
                                        update(person, PersonEdit(isFavorite: person.isFavorite != true))
                                    }
                                    Divider()
                                    CrosslinkMenuItems(item: .person(person.id)) // Crosslink
                                }
                            }
                            .onAppear { if person.id == people.last?.id { Task { await loadMore() } } }
                        }
                    }
                    .scrollTargetLayout()
                    .padding([.horizontal, .bottom], MimichChromeMetrics.catalogSideInset)
                    .padding(.top, MimichChromeMetrics.catalogTopInset)
                }
                .rememberPosition(session.browsing.people, ids: people.map(\.id), scope: displayedScope, thumbnailSize: thumbnailSize)
                .suppressHoverWhileScrolling()
                .fastWheelScrolling()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mimichCollectionCrossfade(displayedScope.filter)
        .catalogPageTitle(search: peopleSearch)
        .safeAreaInset(edge: .bottom) {
            if let error, !people.isEmpty {
                HStack {
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") {
                        self.error = nil; hasMore = true
                        Task { await loadMore() }
                    }
                }.padding().background(.bar)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: error)
        .sheet(item: $editing) { person in
            PersonEditSheet(person: person) { _ in session.peopleChanged() }
        }
        .sheet(item: $merging) { person in
            PeoplePicker(title: "Merge into \(person.displayName)", excludedID: person.id) {
                mergePair = (person, $0)
            }
        }
        .confirmationDialog("Merge People?", isPresented: Binding(get: { mergePair != nil }, set: { if !$0 { mergePair = nil } }), titleVisibility: .visible) {
            Button("Merge", role: .destructive) {
                guard let pair = mergePair else { return }
                mergePair = nil
                Task {
                    do {
                        try await session.client.mergePeople(into: pair.target.id, ids: [pair.source.id])
                        session.peopleChanged()
                    } catch { session.handle(error); self.error = error.localizedDescription }
                }
            }
        } message: {
            Text("All faces of \(mergePair?.source.displayName ?? "this person") will move to \(mergePair?.target.displayName ?? "the selected person"). This cannot be undone.")
        }
        .navigationTitle("People")
        .mimichSlidingPageContent()
        .mimichPageToolbar {
            MimichToolbarButtonGroup { viewOptions }
        }
        .toolbar {
            if !nativeToolbar {
                ToolbarItem(placement: .primaryAction) { viewOptions }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .peopleChanged, object: session.services)) { _ in revision += 1 }
        .task(id: "\(show.rawValue)-\(includeHidden)-\(revision)-\(search.term)") {
            requestID = UUID(); isLoading = false
            if !arrangement.withHidden { people.removeAll(where: \.isHidden) }
            replacing = !people.isEmpty; page = 1; hasMore = true; error = nil
            let scope = browseScope
            let mark = session.browsing.people.mark(for: scope)
            await loadMore(debounce: !search.term.isEmpty, through: mark.page)
            guard !Task.isCancelled, scope == browseScope else { return }
            if let id = mark.focus, people.contains(where: { $0.id == id }) {
                focusedPerson = id
                session.browsing.people.update(scope) { $0.focus = nil }
            }
        }
    }

    private var peopleSearch: CatalogSearchControl {
        CatalogSearchControl(search: $search, title: "Search People", compactTitle: "People",
                             closeTitle: "Close People Search", element: .peopleSearch, windowWidth: nativeToolbar ? windowWidth : nil)
    }

    private var arrangement: PeopleArrangement { PeopleArrangement(show: show, includeHidden: includeHidden) }

    private var browseScope: BrowseScope {
        BrowseScope(query: search.term, filter: arrangement.isFiltered ? "\(show.rawValue)-\(includeHidden)" : "")
    }

    private func showAllPeople() {
        show = .all
        includeHidden = false
    }

    private var viewOptions: some View {
        let scope = ViewOptionsScope(filters: [
            show == .all ? nil : show.title,
            includeHidden && show != .hidden ? "Include Hidden People" : nil,
        ], fallback: PeopleShow.all.title, clear: showAllPeople)
        return ViewOptionsButton(scope: scope) {
            ViewOptionsGroup("People", symbol: "person.2") {
                Picker("People", selection: $show) {
                    ForEach(PeopleShow.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            Toggle(isOn: Binding(get: { arrangement.withHidden }, set: { includeHidden = $0 })) {
                Label("Include Hidden People", systemImage: "eye.slash")
                    .labelStyle(MimichIconLabelStyle())
            }
            .mimichRowHover()
            .disabled(show == .hidden)
        }
    }

    private func update(_ person: Person, _ edit: PersonEdit) {
        Task {
            do {
                _ = try await session.client.editPerson(person.id, edit)
                session.peopleChanged(hiddenID: edit.isHidden == true ? person.id : nil)
            } catch { session.handle(error); self.error = error.localizedDescription }
        }
    }

    private func loadMore(debounce: Bool = false, through lastPage: Int = 1) async {
        guard hasMore, !isLoading else { return }
        let currentRequest = requestID
        let firstPage = page
        isLoading = true
        defer { if currentRequest == requestID { isLoading = false } }
        let arrangement = arrangement
        let name = search.term
        if let browser = session.services.catalog?.launch.browser {
            let local = await browser.people()
            guard !Task.isCancelled, currentRequest == requestID else { return }
            people = local.filter { arrangement.includes($0, matching: name) }
            loadedScope = browseScope
            replacing = false
            hasMore = false
            return
        }
        let library = session.services.libraryIndex
        let useCatalog = firstPage == 1 && name.isEmpty && !arrangement.isFiltered
        if useCatalog, people.isEmpty || loadedScope != browseScope, let local = await library?.read([Person].self, .people),
           currentRequest == requestID, !Task.isCancelled {
            people = local
            replacing = true
            loadedScope = browseScope
        }
        let canKeepDirectory = useCatalog && loadedScope == browseScope && !people.isEmpty
        if canKeepDirectory, session.services.deferringCatalogRefresh {
            LibraryIndexLog.event("refresh source=people deferred=true")
            hasMore = false
            replacing = false
            return
        }
        do {
            if debounce { try await Task.sleep(for: .milliseconds(250)) }
            // A filtered page can come back empty in the app; keep going so the next one can load.
            var batch: [Person] = []
            var known = replacing ? Set<String>() : Set(people.map(\.id))
            repeat {
                let response = try await session.client.peoplePage(page: page, withHidden: arrangement.withHidden,
                                                                   name: name.isEmpty ? nil : name,
                                                                   filters: arrangement.filters(server: session.version))
                try Task.checkCancellation()
                guard currentRequest == requestID, arrangement == self.arrangement, name == search.term else { return }
                session.services.catalogRefreshSucceeded()
                batch += response.people.filter { arrangement.includes($0, matching: name) && known.insert($0.id).inserted }
                hasMore = response.hasNextPage ?? (!response.people.isEmpty && page * 100 < response.total)
                page += 1
            } while (batch.isEmpty || page <= lastPage) && hasMore
            let scope = browseScope
            loadedScope = scope
            people = replacing ? batch : people + batch
            replacing = false
            session.browsing.people.update(scope) { $0.page = page - 1 }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, currentRequest == requestID, arrangement == self.arrangement, name == search.term else { return }
            session.handle(error)
            page = firstPage
            if session.services.catalogRefreshFailed(error), canKeepDirectory {
                hasMore = false
                replacing = false
                return
            }
            if replacing { people = [] }
            self.error = error.localizedDescription
            hasMore = false
        }
    }
}

struct PersonCell: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let person: Person
    /// Off in the person's own header, which shows the name itself.
    var showsName = true
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 8) {
            Circle()
                .fill(TimelineTilePlaceholder.tint)
                .overlay {
                    if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                    else if failed { Image(systemName: "person").font(.largeTitle).foregroundStyle(.secondary) }
                }
                .mimichHoverCover(in: Circle())
                .aspectRatio(1, contentMode: .fit)
            if showsName {
                HStack(spacing: 4) {
                    if person.isFavorite == true { Image(systemName: "heart.fill").foregroundStyle(.red) }
                    if person.isHidden { Image(systemName: "eye.slash").foregroundStyle(.secondary) }
                }.font(.caption)
                Text(person.name.isEmpty ? String(localized: "Add Name") : person.name)
                    .font(.callout)
                    .foregroundStyle(person.name.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .task(id: person.id) {
            failed = false
            let loaded = await session.pipeline.personThumbnail(person.id)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                image = loaded
                failed = loaded == nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .personThumbnailChanged, object: session.services)) { notification in
            guard notification.userInfo?["personID"] as? String == person.id else { return }
            Task { image = await session.pipeline.personThumbnail(person.id) }
        }
    }
}
