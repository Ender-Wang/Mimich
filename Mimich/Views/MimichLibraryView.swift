import SwiftUI

struct MimichLibraryView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.mimichNativePrimaryToolbar) private var usesNativeToolbar
    @Environment(\.mimichSecondaryBarOffset) private var secondaryBarOffset
    @State private var preview: MimichBrowsePreview?
    @State private var savedPartners: [IndexedShare] = []
    @State private var savedLinks: [IndexedShare] = []

    var body: some View {
        let position = session.browsing.library
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                assetRow(.favorites, title: "Favorites", icon: "heart") { navigation.select(.favorites) }
                    .browseSection("favorites", in: position)
                MimichMemoriesRow().browseSection("memories", in: position)
                if session.features.facialRecognition { MimichPeopleBrowseRow().browseSection("people", in: position) }
                assetRow(.recentlyTaken, title: "Recently Taken", icon: MimichSymbol.recentlyTaken) {
                    navigation.openTimeline(GridRoute(source: .recentlyTaken, title: String(localized: "Recently Taken")))
                }
                .browseSection("taken", in: position)
                if GridArrangement.supportsDateAdded(session.version) {
                    assetRow(.recentlyAdded, title: "Recently Added", icon: MimichSymbol.recentlyAdded) {
                        navigation.openTimeline(GridRoute(source: .recentlyAdded, title: String(localized: "Recently Added")))
                    }
                    .browseSection("added", in: position)
                }
                assetRow(.archive, title: "Archive", icon: "archivebox") { navigation.select(.archive) }
                    .browseSection("archive", in: position)
                if session.sharing.partnersAvailable {
                    let pending = session.sharing.data.finished || !session.sharing.receivedPartners.isEmpty ? [] : savedPartners
                    MimichBrowseRow(title: "Partner Sharing", symbol: "person.2.badge.plus", open: { navigation.select(.partners) },
                                     ids: pending.map(\.id) + session.sharing.receivedPartners.map(\.id)) {
                        ForEach(pending) { partner in
                            MimichBrowseCard(title: partner.title, icon: "person.2").browseItem(partner.id)
                        }
                        ForEach(session.sharing.receivedPartners) { partner in
                            Button { navigation.select(.partner(partner.id)) } label: {
                                MimichBrowseCard(title: partner.name, subtitle: partner.email, icon: "person.2")
                            }
                            .buttonStyle(.plain)
                            .browseItem(partner.id)
                        }
                    }
                    .browseSection("partners", in: position)
                }
                if session.sharing.linksAvailable {
                    let pending = session.sharing.data.finished || !session.sharing.links.isEmpty ? [] : savedLinks
                    MimichBrowseRow(title: "Public Links", symbol: "link", open: { navigation.select(.sharedLinks) },
                                     ids: pending.map(\.id) + session.sharing.links.map(\.id)) {
                        ForEach(pending) { link in
                            MimichBrowseCard(title: link.title, icon: "link").browseItem(link.id)
                        }
                        ForEach(session.sharing.links) { link in
                            Button {
                                navigation.select(.sharedLinks)
                                navigation.openPage(.sharedLinkAssets(link.id))
                            } label: {
                                MimichBrowseCard(assetID: link.album?.albumThumbnailAssetId
                                                  ?? link.assets.first(where: { $0.visibility != "locked" })?.id,
                                                  title: link.title, icon: "link")
                            }
                            .buttonStyle(.plain)
                            .browseItem(link.id)
                        }
                    }
                    .browseSection("links", in: position)
                }
                if session.features.trash {
                    assetRow(.trash, title: "Trash", icon: "trash") { navigation.select(.trash) }
                        .browseSection("trash", in: position)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 24)
        }
        .rememberPosition(position, ids: sections)
        .suppressHoverWhileScrolling()
        .modifier(MimichNavigationInset(fadesControls: false) { utilitiesBar })
        .mimichSlidingPageContent()
        .modifier(MimichBrowsePresentation(preview: $preview))
        .task {
            guard !session.sharing.data.finished, let library = session.services.libraryIndex else { return }
            savedPartners = await library.read([IndexedShare].self, .partners) ?? []
            savedLinks = await library.read([IndexedShare].self, .sharedLinks) ?? []
        }
        .task(id: session.version?.description) {
            guard let version = session.version, version.major >= 3 else { return }
            do {
                let available: [ImmichWorkflowSummary] = try await session.client.get("workflows")
                if !Task.isCancelled { session.libraryWorkflows = available }
            } catch ImmichError.http(403, _), ImmichError.http(404, _) {
                if !Task.isCancelled { session.libraryWorkflows = nil }
            } catch { if !Task.isCancelled { session.handle(error) } }
        }
    }

    private var sections: [String] {
        var ids = ["favorites", "memories"]
        if session.features.facialRecognition { ids.append("people") }
        ids.append("taken")
        if GridArrangement.supportsDateAdded(session.version) { ids.append("added") }
        ids.append("archive")
        if session.sharing.partnersAvailable { ids.append("partners") }
        if session.sharing.linksAvailable { ids.append("links") }
        if session.features.trash { ids.append("trash") }
        return ids
    }

    private var utilitiesBar: some View {
        let inset = MimichChromeMetrics.windowSideInset + (usesNativeToolbar ? abs(secondaryBarOffset) : 0)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { utilities }
                .fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 8) { utilities }
                .labelStyle(.iconOnly)
        }
        .alignMimichSecondaryBar()
        .frame(maxWidth: .infinity)
        .frame(height: MimichChromeMetrics.secondaryRowHeight)
        .padding(.horizontal, inset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Utilities")
    }

    @ViewBuilder
    private var utilities: some View {
        if session.exploreTagsEnabled { shortcut("Tags", symbol: "tag", item: .explore(.tags)) }
        if session.services.explorePreferences?.folders?.enabled == true { shortcut("Folders", symbol: "folder", item: .explore(.folders)) }
        shortcut("Duplicates", symbol: "square.on.square", item: .duplicates)
        shortcut("Large Files", symbol: "externaldrive", item: .largeFiles)
        shortcut("Assign Location", symbol: MimichSymbol.location, item: .geolocation)
        if session.libraryWorkflows != nil {
            utilityButton("Workflows", symbol: "arrow.triangle.branch") { navigation.openPage(.workflows) }
        }
        if session.client.exploreSupportsLockedFolder { shortcut("Locked Folder", symbol: "lock", item: .explore(.locked)) }
    }

    private func assetRow(_ source: GridSource, title: LocalizedStringResource, icon: String,
                          open: @escaping () -> Void) -> some View {
        MimichAssetBrowseRow(source: source, title: title, symbol: icon, open: open) { preview = $0 }
    }

    private func shortcut(_ title: LocalizedStringResource, symbol: String, item: SidebarItem) -> some View {
        utilityButton(title, symbol: symbol) { navigation.select(item) }
    }

    private func utilityButton(_ title: LocalizedStringResource, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(title) } icon: { Image(systemName: symbol).mimichIcon(.compact) }
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .contentShape(Capsule())
        }
        .buttonStyle(MimichControlStyle())
        .adaptiveGlass(in: Capsule(), interactive: true)
        .help(Text(title))
        .traceMimichElement(.libraryShortcut)
    }
}
