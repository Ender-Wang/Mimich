import SwiftUI

struct AssetsContextMenu: View {
    @Environment(LibrarySession.self) private var session
    let model: AssetGridModel
    let ids: [String]
    var body: some View {
        if ids.count > 1, model.canMutate(ids) {
            Button("Stack Selection", systemImage: "square.stack.3d.up") {
                Task {
                    do {
                        _ = try await session.client.assetsCreateStack(ids)
                        session.invalidateGrids()
                        await model.reload()
                    } catch { session.handle(error); model.lastError = error.localizedDescription }
                }
            }
        }
    }
}

/// What the grid's More menu and its confirmations share: the menu sits in the grid's toolbar, so it groups with the
/// view options as in Photos.
@MainActor @Observable final class AssetsUtilities {
    var trashAction: String?
    var busy = false
    var trashDays: Int?
    var similarPhotos = false
}

struct AssetsUtilitiesMenu: View {
    @Environment(LibrarySession.self) private var session
    let model: AssetGridModel
    let utilities: AssetsUtilities
    var inline = false
    var beforeAction: () -> Void = {}

    static func supportsLocation(_ source: GridSource) -> Bool {
        switch source {
        case .library, .favorites, .videos, .archive, .recentlyTaken, .recentlyAdded, .largeFiles, .geolocation, .person, .locked: true
        case .album, .memory, .search, .filteredSearch, .partner, .explore, .trash: false
        }
    }

    /// Pages where the menu would be empty leave it out. An album's actions are in its own menu.
    static func hasItems(for source: GridSource) -> Bool {
        source == .trash || supportsLocation(source) || supportsSimilarPhotos(source)
    }

    private static func supportsSimilarPhotos(_ source: GridSource) -> Bool {
        switch source {
        case .library, .favorites, .archive, .person, .largeFiles, .geolocation: true
        default: false
        }
    }

    var body: some View {
        Group {
            if inline {
                VStack(alignment: .leading, spacing: 4) { actions }
                    .labelStyle(MimichIconLabelStyle())
                    .buttonStyle(MimichControlStyle(row: true, padding: model.source == .trash ? .row : .sides))
            } else {
                Menu { actions } label: { Label("More", systemImage: "ellipsis") }
                    .menuIndicator(.hidden)
                    .help("More")
            }
        }
        .disabled(utilities.busy)
    }

    @ViewBuilder
    private var actions: some View {
        if model.source == .trash {
            if let trashDays = utilities.trashDays { Text("Items are deleted after \(trashDays) days.") }
            Button("Restore All…") {
                beforeAction()
                utilities.trashAction = "restore"
            }
            Button("Empty Trash…", role: .destructive) {
                beforeAction()
                utilities.trashAction = "empty"
            }
        } else {
            if Self.supportsLocation(model.source) {
                Button {
                    beforeAction()
                    session.metadata.present(.location, ids: model.selection.sorted())
                } label: {
                    actionLabel("Assign Location…", symbol: MimichSymbol.location)
                }
                .disabled(!model.canMutate(model.selection.sorted()))
            }
            if Self.supportsSimilarPhotos(model.source) {
                Button {
                    beforeAction()
                    utilities.similarPhotos = true
                } label: {
                    actionLabel("Find Similar Photos…", symbol: MimichSymbol.similarPhotos)
                }
            }
        }
    }

    private func actionLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .frame(maxWidth: inline ? .infinity : nil, minHeight: inline ? 26 : nil, alignment: .leading)
            .contentShape(Rectangle())
    }
}

struct AssetsGridUtilities: ViewModifier {
    @Environment(LibrarySession.self) private var session
    let model: AssetGridModel
    let utilities: AssetsUtilities

    func body(content: Content) -> some View {
        let trashAction = utilities.trashAction
        content
            .similarPhotosSheet(isPresented: Bindable(utilities).similarPhotos, model: model)
            .task {
                if model.source == .trash {
                    let config: AssetsServerConfig? = try? await session.client.get("server/config")
                    utilities.trashDays = config?.trashDays
                }
            }
            .confirmationDialog(trashAction == "empty" ? "Permanently delete every item in Recently Deleted?" : "Restore every item in Recently Deleted?",
                                isPresented: Binding(get: { utilities.trashAction != nil }, set: { if !$0 { utilities.trashAction = nil } }), titleVisibility: .visible) {
                let action = trashAction ?? "restore"
                Button(action == "empty" ? "Empty Trash" : "Restore All", role: action == "empty" ? .destructive : nil) {
                    utilities.busy = true
                    Task {
                        defer { utilities.busy = false }
                        do {
                            try await session.client.send("POST", "trash/\(action)")
                            session.invalidateGrids()
                            await model.reload()
                            await session.reloadAlbums()
                        } catch { session.handle(error); model.lastError = error.localizedDescription }
                    }
                }
            } message: { Text(trashAction == "empty" ? "This cannot be undone." : "This restores all trashed items, including items that are not loaded in this view.") }
    }
}

struct AssetsExportMenu: View {
    @Environment(LibrarySession.self) private var session
    let ids: [String]
    let model: AssetGridModel
    var body: some View {
        Menu {
            Group {
                if model.source != .locked && model.source != .trash && session.services.catalog == nil {
                    Button("Download", systemImage: "arrow.down.to.line") {
                        DownloadOptions.download(ids.compactMap(model.item), from: model, session: session)
                    }
                    Button("Download with Options…", systemImage: "arrow.down.circle") {
                        DownloadOptions.download(ids.compactMap(model.item), from: model, session: session, withOptions: true)
                    }
                }
                Button("Export Unmodified Original…", systemImage: "doc.badge.arrow.up") {
                    Exporter.exportOriginals(ids, from: model, session: session)
                }
                if ids.count > 1 {
                    Button("Download as ZIP…", systemImage: "doc.zipper") {
                        let ask = Exporter.isRestricted(ids, from: model, session: session) || ids.contains { model.item($0) == nil }
                        AssetsDownloader.start(ids: ids, session: session, requireChoice: ask) {
                            model.didQueueDownload(ids)
                        }
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        } label: { Label("Export", systemImage: "square.and.arrow.down") }
    }
}

struct AssetsLargeFileBadge: View {
    let asset: AssetItem?
    let source: GridSource
    var body: some View {
        if source == .largeFiles, let bytes = asset?.fileSizeInBytes {
            Text(ImmichByteCount.format(bytes))
                .font(.caption).foregroundStyle(.white).padding(5)
                .background(.black.opacity(0.65), in: .rect(cornerRadius: 4)).padding(5)
        }
    }
}

/// Assign Location: which items have GPS, as in Immich's geolocation utility. Not needed while the page
/// shows only items without a location.
struct AssetsLocationBadge: View {
    let asset: AssetItem?
    let source: GridSource
    let arrangement: GridArrangement?
    var body: some View {
        if source == .geolocation, arrangement?.hidesLocated != true, let asset {
            Group {
                if !asset.hasLocation { Text("No GPS") }
                else if let city = asset.city, !city.isEmpty { Text(verbatim: city) }
                else { Text("GPS") }
            }
            .font(.caption.weight(.medium)).lineLimit(1)
            .foregroundStyle(asset.hasLocation ? Color.black : Color.white)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(asset.hasLocation ? Color.green : Color.red, in: .capsule).padding(5)
        }
    }
}
