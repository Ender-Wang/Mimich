import SwiftUI

struct MimmichLibraryView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                destination("Favorites", symbol: "heart", item: .favorites)
                destination("Memories", symbol: "sparkles.rectangle.stack", item: .explore(.memories))
                destination("People", symbol: "person.2", item: .people)
                destination("Archive", symbol: "archivebox", item: .archive)
                if session.sharing.partnersAvailable {
                    destination("Partner Sharing", symbol: "person.2.badge.plus", item: .partners)
                }
                if session.sharing.linksAvailable {
                    destination("Public Links", symbol: "link", item: .sharedLinks)
                }
                destination("Trash", symbol: "trash", item: .trash)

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
    }

    @ViewBuilder
    private var utilities: some View {
        shortcut("Tags", symbol: "tag", item: .explore(.tags))
        shortcut("Folders", symbol: "folder", item: .explore(.folders))
        shortcut("Duplicates", symbol: "square.on.square", item: .duplicates)
        shortcut("Large Files", symbol: "externaldrive", item: .largeFiles)
        shortcut("Assign Location", symbol: "mappin", item: .geolocation)
        shortcut("Locked Folder", symbol: "lock", item: .explore(.locked))
    }

    private func destination(_ title: LocalizedStringResource, symbol: String, item: SidebarItem) -> some View {
        Button { navigation.select(item) } label: {
            HStack(spacing: 8) {
                Label { Text(title) } icon: { Image(systemName: symbol) }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .font(.headline)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
    }

    private func shortcut(_ title: LocalizedStringResource, symbol: String, item: SidebarItem) -> some View {
        Button { navigation.select(item) } label: {
            Label { Text(title) } icon: { Image(systemName: symbol) }
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .adaptiveGlass(in: Capsule(), interactive: true)
    }
}
