import SwiftUI

struct ExploreMemoriesView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.mimmichNativePrimaryToolbar) private var nativeToolbar
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @State private var memories: [ExploreMemory] = []
    @State private var preview: MimmichBrowsePreview?
    @State private var anchors = MimmichBrowseAnchors()
    @FocusState private var focusedID: String?
    @State private var error: String?
    @State private var duration: Int?
    @State private var page = 1
    @State private var hasMore = false
    @State private var busy = false
    @State private var deleting: ExploreMemory?
    @State private var savedOnly = false
    @State private var loadedSavedOnly = false
    @State private var showsSaved = false
    @State private var token = UUID()

    var body: some View {
        ScrollViewReader { proxy in
            grid
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { anchors.viewport = $0 }
                .onChange(of: anchors.target) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: anchors.focusID) { _, id in if let id { focusedID = id } }
        }
        .modifier(MimmichBrowsePresentation(preview: $preview))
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
        guard let next = MimmichBrowsePreview.memory(memory, duration: duration, session: session, anchors: anchors,
                                                    cards: $memories, savedOnly: loadedSavedOnly) else {
            error = String(localized: "Memory Unavailable")
            return
        }
        preview = next
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: MimmichCoverGrid.columns(at: thumbnailSize), spacing: MimmichCoverGrid.rowSpacing) {
                ForEach(memories) { memory in
                    Button {
                        session.widgetMemoryID = nil
                        if let duration { show(memory, duration: duration) }
                    } label: {
                        VStack(alignment: .leading) {
                            RemoteThumbnail(pipeline: session.pipeline, assetID: memory.assets.first {
                                !session.services.hiddenAssetIDs.contains($0.id)
                            }?.id, size: .preview).aspectRatio(1.4, contentMode: .fit).clipShape(.rect(cornerRadius: 12))
                                .modifier(MemoryCover(id: memory.id, anchors: anchors))
                            Text(memory.title).font(.headline)
                            Text("\(memory.assets.count) photos").foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                    .id(memory.id)
                    .focused($focusedID, equals: memory.id)
                    .contextMenu {
                        Button("Delete Memory…", role: .destructive) { deleting = memory }
                    }
                }
            }
            .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)
            .padding(.top, MimmichChromeMetrics.catalogTopInset)
            .padding(.bottom)
            if hasMore { Button("Load More") { Task { await load() } }.disabled(busy || loadedSavedOnly != savedOnly) }
        }
        .mimmichSecondaryPage(index: loadedSavedOnly ? 1 : 0)
        .catalogPageTitle(String(localized: ExplorePage.memories.title))
        .mimmichSlidingPageContent()
        .mimmichPageToolbar(enabled: showsSaved) {
            MimmichToolbarButtonGroup { viewOptions }
        }
        .toolbar {
            if !nativeToolbar && showsSaved {
                ToolbarItem(placement: .primaryAction) { viewOptions }
            }
        }
        .task(id: savedOnly) {
            do {
                let preferences = try await session.client.explorePreferences()
                try Task.checkCancellation()
                guard preferences.memories?.enabled == true else {
                    session.widgetMemoryID = nil
                    duration = nil
                    memories = []
                    hasMore = false
                    error = String(localized: "Memories are disabled in Immich Account Settings.")
                    return
                }
                duration = preferences.memories?.duration ?? 5
                await load(replace: true)
            } catch {
                if !Task.isCancelled { session.widgetMemoryID = nil; self.error = error.localizedDescription }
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

    private var viewOptions: some View {
        ViewOptionsButton(filtered: savedOnly) {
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
            let current = replace ? 1 : page
            let batch = try await session.client.exploreMemories(page: current, savedOnly: saved)
            guard !Task.isCancelled, token == request, saved == savedOnly else { return }
            if batch.contains(where: { $0.isSaved != nil }) { showsSaved = true }
            let visible = batch.compactMap { $0.visible(excluding: session.services.hiddenAssetIDs) }
            if replace {
                loadedSavedOnly = saved
                memories = visible
            } else { memories += visible }
            page = current + 1; hasMore = batch.count == 100
        } catch { if !Task.isCancelled, token == request { self.error = error.localizedDescription } }
    }
}
