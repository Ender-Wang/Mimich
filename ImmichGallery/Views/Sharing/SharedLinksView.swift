import SwiftUI
import AppKit

@MainActor enum SharingClipboard {
    static func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
}

struct SharedLinksView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @State private var editing: SharedLink?
    @State private var sharingLink: SharedLink?
    @State private var deleting: SharedLink?
    @State private var showCreate = false
    @State private var albumID = ""
    // Shared links: the Immich web app's tabs, as view options.
    @WindowValue(\.linkFilter) private var filter
    @WindowValue(\.hideExpired) private var hideExpired
    @State private var loading = true
    @State private var refresh = 0

    private var arrangement: SharedLinksArrangement { SharedLinksArrangement(filter: filter, hideExpired: hideExpired) }

    var body: some View {
        @Bindable var sharing = session.sharing
        let links = arrangement.links(sharing.links)
        Group {
            if links.isEmpty && loading {
                ProgressView().controlSize(.large)
            } else if !sharing.linksAvailable {
                ContentUnavailableView("Shared Links Unavailable", systemImage: "link", description: Text("Shared links are disabled or unavailable on this server."))
            } else if links.isEmpty, let error = sharing.linksLoadError {
                CatalogLoadFailure(title: "Couldn’t Load Shared Links", message: error) { refresh += 1 }
            } else if links.isEmpty && !sharing.links.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Links", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No links match the selected view options.")
                } actions: {
                    Button("Show All Links", action: showAllLinks)
                }
            } else {
                List {
                    if sharing.links.isEmpty { Text("No public links. Select photos or choose an album to create one.").foregroundStyle(.secondary) }
                    ForEach(links) { link in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(link.title, systemImage: link.type == "ALBUM" ? "rectangle.stack" : "photo.on.rectangle")
                                Spacer()
                                Button("Copy Link") { Task { await copy(link) } }.mimmichLabelHover()
                                Button("Share…") { sharingLink = link }.mimmichLabelHover()
                                Button("Edit…") { editing = link }.mimmichLabelHover()
                                Button("Delete…", role: .destructive) { deleting = link }.mimmichLabelHover(destructive: true)
                            }
                            Text(link.expiresAt.flatMap(ImmichDate.parse).map { $0 <= Date() ? "Expired" : "Expires \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Never expires").font(.caption).foregroundStyle(.secondary)
                            if link.type == "INDIVIDUAL" {
                                Button("Manage \(link.assets.count) Photos") {
                                    navigation.openPage(.sharedLinkAssets(link.id))
                                }
                                .buttonStyle(.link)
                                .mimmichLabelHover()
                            }
                        }.padding(.vertical, 6)
                            .browseListRow(link.id)
                    }
                }
                .rememberListPosition(session.browsing.links, ids: links.map(\.id),
                                      scope: BrowseScope(filter: arrangement.isFiltered ? "\(filter.rawValue)-\(hideExpired)" : ""))
            }
        }
        .catalogPageTitle(String(localized: "Shared Links"))
        .navigationTitle("Shared Links")
        .mimmichPageToolbar {
            MimmichToolbarButtonGroup {
                Menu {
                    ForEach(session.albums) { album in
                        Button(album.albumName) { albumID = album.id; showCreate = true }
                    }
                } label: {
                    MimmichToolbarIcon(title: "Share Album", symbol: "plus")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .disabled(!sharing.linksAvailable || session.albums.isEmpty)
            }
        } actions: {
            MimmichToolbarButtonGroup {
                Button { refresh += 1 } label: {
                    MimmichToolbarIcon(title: "Refresh", symbol: "arrow.clockwise")
                }
                .disabled(loading)
                viewOptions.disabled(!sharing.linksAvailable)
            }
        }
        .sheet(item: $sharingLink) { SharedLinkURLSheet(link: $0) }
        .sheet(item: $editing) { SharedLinkEditor(link: $0) }
        .sheet(isPresented: $showCreate) { SharedLinkEditor(albumID: albumID) }
        .confirmationDialog("Delete public link?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete Link", role: .destructive) {
                if let link = deleting { Task { await sharing.perform { try await session.client.deleteSharedLink(link.id) } } }
            }
        } message: { Text("Anyone with this link will lose access. The photos remain in your library.") }
        .sharingError()
        .task(id: refresh) {
            loading = true
            await sharing.reload()
            loading = false
        }
    }

    private func showAllLinks() {
        filter = .all
        hideExpired = false
    }

    private var viewOptions: some View {
        let scope = ViewOptionsScope(filters: [
            filter == .all ? nil : filter.title,
            hideExpired ? "Hide Expired Links" : nil,
        ], fallback: SharedLinksFilter.all.title, clear: showAllLinks)
        return ViewOptionsButton(scope: scope) {
            ViewOptionsGroup("Show", symbol: "link") {
                Picker("Show", selection: $filter.animation(.smooth(duration: 0.35))) {
                    ForEach(SharedLinksFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
            }
            Divider()
            Toggle("Hide Expired Links", isOn: $hideExpired.animation(.smooth(duration: 0.35)))
                .mimmichRowHover()
        }
    }

    private func copy(_ link: SharedLink) async {
        do { SharingClipboard.copy(try await session.client.sharingPublicURL(link)) }
        catch { session.sharing.error = error.localizedDescription }
    }
}

struct SharedLinkAssetsView: View {
    @Environment(LibrarySession.self) private var session
    let linkID: String
    @State private var link: SharedLink?
    @State private var selected: Set<String> = []

    var body: some View {
        let title = link?.title ?? "Shared Photos"
        List(selection: $selected) {
            Text("To add photos, select them in Library and choose Share → Add to Public Link.")
                .foregroundStyle(.secondary)
                .padding(.vertical, 8)
            ForEach(link?.assets ?? []) { asset in
                HStack {
                    RemoteThumbnail(pipeline: session.pipeline, assetID: asset.id).frame(width: 48, height: 48)
                    Text(asset.originalFileName)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .mimmichRowHover(selected: selected.contains(asset.id))
                .tag(asset.id).browseListRow(asset.id)
            }
        }
        .rememberListPosition(session.browsing.links.row(linkID), ids: link?.assets.map(\.id) ?? [])
        .catalogPageTitle(title)
        .navigationTitle(title)
        .mimmichPageToolbar {
            MimmichToolbarButtonGroup {
                Button {
                    Task {
                        await session.sharing.perform { try await session.client.changeSharedLinkAssets(linkID, assetIDs: Array(selected), adding: false) }
                        await load()
                    }
                } label: {
                    MimmichToolbarIcon(title: "Remove Selected Photos", symbol: "minus.circle")
                }
                .disabled(selected.isEmpty || session.sharing.busy)
            }
        }
        .sharingError()
        .task { await load() }
    }
    private func load() async {
        do {
            let current = try await session.client.sharedLink(linkID)
            guard !Task.isCancelled else { return }
            selected = []
            link = current
        } catch {
            guard !Task.isCancelled else { return }
            selected = []
            link = nil
            session.sharing.error = error.localizedDescription
        }
    }
}

private struct SharingErrorModifier: ViewModifier {
    @Environment(LibrarySession.self) private var session
    func body(content: Content) -> some View {
        content.alert("Sharing Failed", isPresented: Binding(get: { session.sharing.error != nil }, set: { if !$0 { session.sharing.error = nil } })) {
            Button("OK") { session.sharing.error = nil }
        } message: { Text(session.sharing.error ?? "") }
    }
}
extension View {
    func sharingError() -> some View { modifier(SharingErrorModifier()) }
}

private struct SharedLinkURLSheet: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.dismiss) private var dismiss
    let link: SharedLink
    @State private var url: URL?
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(link.title).font(.title2.bold())
            if let url {
                Text(url.absoluteString).textSelection(.enabled)
                HStack {
                    Button("Copy Link") { SharingClipboard.copy(url) }
                    ShareLink(item: url)
                }
            } else if let error { Text(error).foregroundStyle(.red) }
            else { ProgressView("Loading Public URL…") }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }.padding(24).frame(width: 440)
        .task {
            do { url = try await session.client.sharingPublicURL(link) }
            catch { self.error = error.localizedDescription }
        }
    }
}
