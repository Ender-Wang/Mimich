import SwiftUI

struct ExploreMemoriesView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.mimmichNativePrimaryToolbar) private var nativeToolbar
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @State private var memories: [ExploreMemory] = []
    @Environment(\.openWindow) private var openWindow
    @State private var error: String?
    @State private var duration = 5
    @State private var page = 1
    @State private var hasMore = false
    @State private var busy = false
    @State private var deleting: ExploreMemory?
    @State private var savedOnly = false
    @State private var loadedSavedOnly = false
    @State private var showsSaved = false
    @State private var token = UUID()
    var body: some View {
        ScrollView {
            LazyVGrid(columns: MimmichCoverGrid.columns(at: thumbnailSize), spacing: MimmichCoverGrid.rowSpacing) {
                ForEach(memories) { memory in
                    Button { openWindow(id: "explore-memory", value: memory.id) } label: {
                        VStack(alignment: .leading) {
                            RemoteThumbnail(pipeline: session.pipeline, assetID: memory.assets.first {
                                !session.services.hiddenAssetIDs.contains($0.id)
                            }?.id, size: .preview).aspectRatio(1.4, contentMode: .fit).clipShape(.rect(cornerRadius: 12))
                            Text(memory.title).font(.headline)
                            Text("\(memory.assets.count) photos").foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                    .contextMenu {
                        Button("Delete Memory…", role: .destructive) { deleting = memory }
                    }
                }
            }
            .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)
            .padding(.bottom)
            if hasMore { Button("Load More") { Task { await load() } }.disabled(busy || loadedSavedOnly != savedOnly) }
        }
        .timelinePageTitle(String(localized: ExplorePage.memories.title))
        .mimmichSecondaryPage(index: loadedSavedOnly ? 1 : 0)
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
                guard preferences.memories?.enabled == true else { error = String(localized: "Memories are disabled in Immich Account Settings."); hasMore = false; return }
                duration = max(1, preferences.memories?.duration ?? 5)
                await load(replace: true)
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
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
            let visible = batch.map { memory in
                var visible = memory
                visible.assets.removeAll { $0.visibility == "locked" || session.services.hiddenAssetIDs.contains($0.id) }
                return visible
            }.filter { !$0.assets.isEmpty }
            if replace {
                loadedSavedOnly = saved
                memories = visible
            } else { memories += visible }
            page = current + 1; hasMore = batch.count == 100
        } catch { if !Task.isCancelled, token == request { self.error = error.localizedDescription } }
    }
}

struct ExploreMemoryPlayer: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State var memory: ExploreMemory
    let duration: Int
    @State private var index = 0
    @State private var paused = false
    @State private var image: CGImage?
    /// Which photo `image` is, so the slides cross-fade by photo.
    @State private var imageID: String?
    @State private var error: String?
    @State private var saving = false
    private var asset: AssetResponse? { memory.assets.indices.contains(index) ? memory.assets[index] : nil }
    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().padding(.bottom, 80)
                    .id(imageID)
                    .transition(.opacity)
            }
            VStack {
                HStack {
                    Text(memory.title)
                    Spacer()
                    if let saved = memory.isSaved {
                        Menu {
                            Button {
                                saving = true
                                Task {
                                    defer { saving = false }
                                    do { memory.isSaved = try await session.client.setMemorySaved(memory.id, saved: !saved).isSaved }
                                    catch { self.error = error.localizedDescription; session.handle(error) }
                                }
                            } label: { Label(saved ? "Remove from Saved" : "Save Memory", systemImage: saved ? "bookmark.slash" : "bookmark") }
                        } label: {
                            MimmichToolbarIcon(title: "Memory Actions", symbol: "ellipsis")
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .disabled(saving)
                    }
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Spacer()
                HStack {
                    Button("Previous", systemImage: "chevron.left") { step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                    Button(paused ? "Play" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") { paused.toggle() }.keyboardShortcut(.space, modifiers: [])
                    Button("Next", systemImage: "chevron.right") { step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                    Text("\(memory.assets.isEmpty ? 0 : index + 1) / \(memory.assets.count)")
                    Button("Remove from Memory") {
                        guard let asset else { return }
                        Task {
                            do {
                                try await session.client.exploreRemoveMemoryAsset(memory.id, asset: asset.id)
                                withAnimation(.smooth(duration: 0.3)) {
                                    memory.assets.removeAll { $0.id == asset.id }; index = min(index, max(0, memory.assets.count - 1))
                                }
                            } catch { self.error = error.localizedDescription }
                        }
                    }.disabled(asset == nil)
                }
            }.padding(24).foregroundStyle(.white)
        }
        .task { do { try await session.client.exploreSeenMemory(memory.id) } catch { self.error = error.localizedDescription } }
        .onChange(of: session.services.hiddenAssetIDs) {
            memory.assets.removeAll { session.services.hiddenAssetIDs.contains($0.id) }
            index = min(index, max(0, memory.assets.count - 1))
            image = nil
        }
        .task(id: "\(asset?.id ?? "")-\(session.metadata.imageRevision)") {
            // The previous photo stays until the next has loaded, then they cross-fade, without a black frame between.
            guard let asset else { image = nil; return }
            let loaded = await session.pipeline.thumbnail(asset.id, size: .preview)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.5)) { image = loaded; imageID = asset.id }
        }
        .task(id: "\(paused)-\(index)") {
            guard !paused else { return }
            do { try await Task.sleep(for: .seconds(duration)); if index + 1 < memory.assets.count { step(1) } else { paused = true } } catch {}
        }
        .alert("Memory", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} } message: { Text(error ?? "") }
    }
    private func step(_ delta: Int) { index = min(max(index + delta, 0), max(memory.assets.count - 1, 0)) }
}
