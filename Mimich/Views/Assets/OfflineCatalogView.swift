import SwiftUI

/// The vault can authorize a read-only catalog while the identity request is outstanding.
/// Nothing in this view holds a transport or an action capable of changing the server.
struct OfflineCatalogView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    let launch: AppModel.CatalogLaunch
    @State private var savedOnly = false
    @State private var selection: IndexedAsset?

    var body: some View {
        Group {
            if savedOnly, let saved = app.offlineLaunch {
                OfflinePhotosView(launch: saved)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(launch.directory, id: \.id) { month in
                                CatalogMonth(launch: launch, month: month.id, count: month.count,
                                             size: thumbnailSize, selection: $selection)
                            }
                        }
                        .padding(GridMetrics.tileInset)
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        HStack {
                            Label("Local Library", systemImage: "internaldrive").font(.headline)
                            if let synced = launch.synced {
                                Text("Synced \(synced, format: .dateTime.month().day().hour().minute())")
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Menu("Jump to Month") {
                                ForEach(launch.directory, id: \.id) { month in
                                    Button(ImmichDate.monthTitle(month.id)) { proxy.scrollTo(month.id, anchor: .top) }
                                }
                            }
                            .fixedSize()
                            if case .launching = app.phase {
                                ProgressView("Connecting…").controlSize(.small)
                            } else {
                                Button("Reconnect") { Task { await app.retryOfflineValidation() } }
                            }
                        }
                        .padding(12)
                        .background(.bar)
                    }
                }
            }
        }
        .toolbar {
            if app.offlineLaunch != nil {
                Toggle("Saved Media", isOn: $savedOnly).toggleStyle(.button)
            }
        }
        .sheet(item: $selection) { row in
            VStack {
                CatalogArtwork(launch: launch, row: row, preview: true)
                if row.video { Text("Video poster only").foregroundStyle(.secondary) }
                Button("Done") { selection = nil }.keyboardShortcut(.cancelAction)
            }
            .padding().frame(width: 720, height: 500)
        }
    }
}

private struct CatalogMonth: View {
    let launch: AppModel.CatalogLaunch
    let month: String
    let count: Int
    let size: Double
    @Binding var selection: IndexedAsset?
    @State private var rows: [IndexedAsset] = []
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading) {
            Text(ImmichDate.monthTitle(month)).font(.headline)
            LazyVGrid(columns: [GridMetrics.tileColumn(size: size)], spacing: GridMetrics.tileSpacing) {
                ForEach(rows) { row in
                    Button { selection = row } label: {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay { CatalogArtwork(launch: launch, row: row, preview: false) }
                            .clipped()
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.video ? "Open video poster" : "Open cached photo")
                }
                if failed {
                    Text("Unavailable offline").foregroundStyle(.secondary)
                } else if rows.count < count {
                    ProgressView().task(id: rows.count) {
                        let offset = rows.count
                        let next = try? await launch.store.localRows(launch.selection, month: month, offset: offset,
                                                                   limit: 120, lease: launch.lease)
                        guard !Task.isCancelled, launch.lease.valid, offset == rows.count else { return }
                        guard let next, !next.isEmpty else { failed = true; return }
                        rows.append(contentsOf: next)
                    }
                }
            }
        }
    }
}

private struct CatalogArtwork: View {
    let launch: AppModel.CatalogLaunch
    let row: IndexedAsset
    let preview: Bool
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle().fill(.quaternary)
                if let image {
                    Image(decorative: image, scale: 1).resizable()
                        .aspectRatio(contentMode: preview ? .fit : .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    Label("Unavailable offline", systemImage: "icloud.slash")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
            }
        }
        .task(id: row.id) {
            let result = await launch.artwork(row.id, preview: preview)
            guard !Task.isCancelled, launch.lease.valid else { return }
            image = result
        }
    }
}
