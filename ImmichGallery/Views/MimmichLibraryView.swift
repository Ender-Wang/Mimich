import SwiftUI

struct MimmichLibraryView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @State private var preview: MimmichBrowsePreview?
    @State private var workflows: [ImmichWorkflowSummary]?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                assetRow(.favorites, title: "Favorites", icon: "heart") { navigation.select(.favorites) }
                MimmichMemoriesRow()
                if session.features.facialRecognition { MimmichPeopleBrowseRow() }
                assetRow(.recentlyTaken, title: "Recently Taken", icon: "clock") {
                    navigation.open(GridRoute(source: .recentlyTaken, title: String(localized: "Recently Taken")))
                }
                if GridArrangement.supportsDateAdded(session.version) {
                    assetRow(.recentlyAdded, title: "Recently Added", icon: "arrow.down.to.line") {
                        navigation.open(GridRoute(source: .recentlyAdded, title: String(localized: "Recently Added")))
                    }
                }
                assetRow(.archive, title: "Archive", icon: "archivebox") { navigation.select(.archive) }
                if session.sharing.partnersAvailable {
                    MimmichBrowseRow(title: "Partner Sharing", symbol: "person.2.badge.plus", open: { navigation.select(.partners) }) {
                        ForEach(session.sharing.receivedPartners) { partner in
                            Button { navigation.select(.partner(partner.id)) } label: {
                                MimmichBrowseCard(title: partner.name, subtitle: partner.email, icon: "person.2")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if session.sharing.linksAvailable {
                    MimmichBrowseRow(title: "Public Links", symbol: "link", open: { navigation.select(.sharedLinks) }) {
                        ForEach(session.sharing.links) { link in
                            Button {
                                navigation.select(.sharedLinks)
                                navigation.open(SharedLinkRoute(id: link.id))
                            } label: {
                                MimmichBrowseCard(assetID: link.album?.albumThumbnailAssetId
                                                  ?? link.assets.first(where: { $0.visibility != "locked" })?.id,
                                                  title: link.title, icon: "link")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if session.features.trash {
                    assetRow(.trash, title: "Trash", icon: "trash") { navigation.select(.trash) }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { utilities }
                    VStack(alignment: .leading, spacing: 8) { utilities }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Utilities")
            }
            .frame(maxWidth: 1040, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .mimmichSlidingPageContent()
        .modifier(MimmichBrowsePresentation(preview: $preview))
        .navigationDestination(for: WorkflowDirectoryRoute.self) { _ in ExploreWorkflowsView(workflows: workflows ?? []) }
        .task(id: session.version?.description) {
            guard let version = session.version, version.major >= 3 else { return }
            do {
                let available: [ImmichWorkflowSummary] = try await session.client.get("workflows")
                if !Task.isCancelled { workflows = available }
            } catch ImmichError.http(403, _), ImmichError.http(404, _) {
                workflows = nil
            } catch { if !Task.isCancelled { session.handle(error) } }
        }
    }

    @ViewBuilder
    private var utilities: some View {
        if session.exploreTagsEnabled { shortcut("Tags", symbol: "tag", item: .explore(.tags)) }
        if session.services.explorePreferences?.folders?.enabled == true { shortcut("Folders", symbol: "folder", item: .explore(.folders)) }
        shortcut("Duplicates", symbol: "square.on.square", item: .duplicates)
        shortcut("Large Files", symbol: "externaldrive", item: .largeFiles)
        shortcut("Assign Location", symbol: "mappin", item: .geolocation)
        if workflows != nil {
            utilityButton("Workflows", symbol: "arrow.triangle.branch") { navigation.open(WorkflowDirectoryRoute()) }
        }
        if session.client.exploreSupportsLockedFolder { shortcut("Locked Folder", symbol: "lock", item: .explore(.locked)) }
    }

    private func assetRow(_ source: GridSource, title: LocalizedStringResource, icon: String,
                          open: @escaping () -> Void) -> some View {
        MimmichAssetBrowseRow(source: source, title: title, symbol: icon, open: open) { preview = $0 }
    }

    private func shortcut(_ title: LocalizedStringResource, symbol: String, item: SidebarItem) -> some View {
        utilityButton(title, symbol: symbol) { navigation.select(item) }
    }

    private func utilityButton(_ title: LocalizedStringResource, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(title) } icon: { Image(systemName: symbol) }
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .adaptiveGlass(in: Capsule(), interactive: true)
        .traceMimmichElement(.libraryShortcut)
    }
}
