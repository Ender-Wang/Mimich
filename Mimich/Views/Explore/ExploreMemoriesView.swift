import SwiftUI

struct ExploreMemoriesView: View {
    private enum LoadState { case loading, disabled, loaded, failed(String) }

    @Environment(LibrarySession.self) private var session
    @Environment(\.mimichNativePrimaryToolbar) private var nativeToolbar
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @State private var memories: [ExploreMemory] = []
    @State private var preview: MimichBrowsePreview?
    // A saved cover can appear in both grids until the crossfade finishes.
    @State private var allAnchors = MimichBrowseAnchors()
    @State private var savedAnchors = MimichBrowseAnchors()
    private var anchors: MimichBrowseAnchors { loadedSavedOnly ? savedAnchors : allAnchors }
    @FocusState private var focusedID: String?
    @State private var error: String?
    @State private var duration: Int?
    @State private var page = 1
    @State private var hasMore = false
    @State private var busy = false
    @State private var deleting: ExploreMemory?
    @WindowValue(\.savedMemories) private var savedOnly
    @State private var loadedSavedOnly = false
    @State private var showsSaved = false
    @State private var loadState = LoadState.loading
    @State private var retry = 0
    @State private var token = UUID()

    var body: some View {
        ScrollViewReader { proxy in
            grid(anchors: anchors)
                .onChange(of: anchors.target) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: anchors.focusID) { _, id in if let id { focusedID = id } }
        }
        .modifier(MimichBrowsePresentation(preview: $preview))
        // Wait for the grid's account preference check before following an incoming widget link.
        .task(id: duration == nil ? nil : session.widgetMemoryID) {
            guard let duration, let id = session.widgetMemoryID else { return }
            defer { if session.widgetMemoryID == id { session.widgetMemoryID = nil } }
            do {
                let memory: ExploreMemory = try await session.client.get("memories/\(id)")
                guard !Task.isCancelled, session.widgetMemoryID == id else { return }
                show(memory, duration: duration)
            } catch {
                if !Task.isCancelled { session.handle(error); self.error = error.localizedDescription }
            }
        }
        .onDisappear { session.widgetMemoryID = nil }
    }

    private func show(_ memory: ExploreMemory, duration: Int) {
        guard let next = MimichBrowsePreview.memory(memory, duration: duration, session: session, anchors: anchors,
                                                    cards: $memories, savedOnly: loadedSavedOnly) else {
            error = String(localized: "Memory Unavailable")
            return
        }
        preview = next
    }

    private func grid(anchors: MimichBrowseAnchors) -> some View {
        ScrollView {
            LazyVGrid(columns: MimichCoverGrid.columns(at: thumbnailSize), spacing: MimichCoverGrid.rowSpacing) {
                ForEach(memories) { memory in
                    Button {
                        session.widgetMemoryID = nil
                        if let duration { show(memory, duration: duration) }
                    } label: {
                        MimichMemoryCard(memory: memory, anchors: anchors)
                    }.buttonStyle(.plain)
                    .browseItem(memory.id)
                    .focused($focusedID, equals: memory.id)
                    .contextMenu {
                        if session.services.catalog == nil {
                            Button("Delete Memory…", role: .destructive) { deleting = memory }
                        }
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, MimichChromeMetrics.catalogSideInset)
            .padding(.top, MimichChromeMetrics.catalogTopInset)
            .padding(.bottom)
            if hasMore { Button("Load More") { Task { await load() } }.disabled(busy || loadedSavedOnly != savedOnly) }
        }
        .rememberPosition(session.browsing.memories, ids: memories.map(\.id),
                          scope: BrowseScope(filter: loadedSavedOnly ? "saved" : ""), thumbnailSize: thumbnailSize)
        .suppressHoverWhileScrolling()
        .overlay { if memories.isEmpty && !hasMore { emptyState } }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { anchors.viewport = $0 }
        .mimichCollectionCrossfade(loadedSavedOnly)
        .catalogPageTitle(String(localized: ExplorePage.memories.title))
        .mimichSlidingPageContent()
        .mimichPageToolbar(enabled: showsSaved) {
            MimichToolbarButtonGroup { viewOptions }
        }
        .toolbar {
            if !nativeToolbar && showsSaved {
                ToolbarItem(placement: .primaryAction) { viewOptions }
            }
        }
        .task(id: "\(savedOnly)-\(retry)") {
            loadState = .loading
            if let browser = session.services.catalog?.launch.browser {
                let cards = await browser.memoryPreviews(saved: savedOnly, hidden: [])
                guard browser.lease.valid, !Task.isCancelled else { return }
                duration = 5
                memories = cards
                loadedSavedOnly = savedOnly
                showsSaved = savedOnly || cards.contains { $0.isSaved != nil }
                hasMore = false
                loadState = .loaded
                return
            }
            do {
                let preferences = try await session.client.explorePreferences()
                try Task.checkCancellation()
                guard preferences.memories?.enabled == true else {
                    session.widgetMemoryID = nil
                    duration = nil
                    memories = []
                    hasMore = false
                    showsSaved = false
                    loadState = .disabled
                    return
                }
                duration = preferences.memories?.duration ?? 5
                await load(replace: true)
            } catch {
                if !Task.isCancelled { session.widgetMemoryID = nil; loadFailed(error) }
            }
        }
        .confirmationDialog("Delete Memory?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete Memory", role: .destructive) {
                guard let memory = deleting else { return }
                Task {
                    do { try await session.client.exploreDeleteMemory(memory.id); withAnimation(.smooth(duration: 0.35)) { memories.removeAll { $0.id == memory.id } } }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { Text("The photos in this memory are kept.") }
        .alert("Memories", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} } message: { Text(error ?? "") }
    }

    @ViewBuilder private var emptyState: some View {
        switch loadState {
        case .loading:
            MimichCoverGrid.Loading()
        case .disabled:
            ContentUnavailableView("Memories are disabled in Immich Account Settings.", systemImage: "sparkles.rectangle.stack")
        case .failed(let message):
            CatalogLoadFailure(title: "Couldn’t Load Memories", message: message) { retry += 1 }
        case .loaded where loadedSavedOnly:
            ContentUnavailableView {
                Label("No Saved Memories", systemImage: "bookmark")
            } actions: {
                Button("Show All Memories") { savedOnly = false }
            }
        case .loaded:
            ContentUnavailableView("No Memories", systemImage: "sparkles.rectangle.stack")
        }
    }

    private func loadFailed(_ error: Error) {
        memories = []
        hasMore = false
        loadState = .failed(error.localizedDescription)
    }

    private var viewOptions: some View {
        let scope = ViewOptionsScope(filters: [savedOnly ? "Saved Memories" : nil], fallback: "All Memories") { savedOnly = false }
        return ViewOptionsButton(scope: scope) {
            ViewOptionsGroup("Memories", symbol: "sparkles.rectangle.stack") {
                Picker("Memories", selection: $savedOnly) {
                    Text("All").tag(false)
                    Text("Saved").tag(true)
                }
            }
        }
    }

    private func load(replace: Bool = false) async {
        guard replace || !busy else { return }
        let request = UUID()
        let saved = savedOnly
        token = request
        busy = true
        defer { if token == request { busy = false } }
        do {
            let scope = BrowseScope(filter: saved ? "saved" : "")
            let through = session.browsing.memories.mark(for: scope).page
            let library = session.services.libraryIndex
            let ticket = library?.lease
            if replace, let library {
                let cached = await library.memoryPreviews(saved: saved, hidden: session.services.hiddenAssetIDs,
                                                          limit: max(1, through) * MemoryScope.pageSize)
                guard !Task.isCancelled, token == request, saved == savedOnly else { return }
                if !cached.isEmpty {
                    loadedSavedOnly = saved
                    memories = cached.compactMap { $0.visible(excluding: session.services.hiddenAssetIDs) }
                    loadState = .loaded
                }
            }
            var current = replace ? 1 : page
            var visible: [ExploreMemory] = []
            var more = false
            repeat {
                let batch = try await session.client.exploreMemories(page: current, scope: saved ? .saved : .all)
                guard !Task.isCancelled, token == request, saved == savedOnly else { return }
                if current == 1, let ticket, let owner = session.user?.id {
                    let cards = batch.compactMap { IndexedMemory($0, owner: owner, hidden: session.services.hiddenAssetIDs) }
                    await library?.write(cards, .memories, key: saved ? "saved" : "all", lease: ticket)
                    guard !Task.isCancelled, token == request, saved == savedOnly else { return }
                }
                if saved || batch.contains(where: { $0.isSaved != nil }) { showsSaved = true }
                visible += batch.compactMap { $0.visible(excluding: session.services.hiddenAssetIDs) }
                more = batch.count == MemoryScope.pageSize
                current += 1
            } while more && current <= through
            if replace {
                loadedSavedOnly = saved
                memories = visible
                loadState = .loaded
            } else { memories += visible }
            page = current
            hasMore = more
            session.browsing.memories.update(scope) { $0.page = current - 1 }
        } catch {
            guard !Task.isCancelled, token == request, saved == savedOnly else { return }
            if replace, memories.isEmpty || saved != loadedSavedOnly { loadFailed(error) }
            else { self.error = error.localizedDescription }
        }
    }
}
