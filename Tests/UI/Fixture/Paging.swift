import SwiftUI

enum ExplorePage: Hashable { case map, places }
enum SidebarItem: Hashable {
    case library, videos, albums, album(String), explore(ExplorePage), placeCard(String), search, discovery
    case scopedTimeline(MimichTab, GridRoute)
    var isWindowPageDetail: Bool { if case .scopedTimeline = self { true } else { false } }
}
enum GridSource: Hashable { case library }
@Observable final class SearchFieldModel {
    var hasResultsRequest = false
    func dismissResults() { hasResultsRequest = false }
}

struct TabFixture: View {
    @State var navigation = PageNavigation()
    var body: some View {
        TabPreview(navigation: navigation)
            .modifier(PageSwipeNavigation(navigation: navigation, viewerPresented: false,
                                          chooseTab: { navigation.selectTab($0) }))
            .frame(width: 400, height: 240)
            .background(.white)
            .environment(\.colorScheme, .light)
    }
}

struct TabPreview: View {
    @Environment(\.pageSwipePreview) var pagePreview
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let navigation: PageNavigation
    let tabWidth: CGFloat = 60
    let tabSpacing: CGFloat = 2
    var activeTab: MimichTab { MimichTab(item: navigation.item) }
    func tabButton(_ tab: MimichTab) -> some View {
        Button { navigation.selectTab(tab) } label: {
            Image(systemName: tab.symbol).frame(width: tabWidth, height: 32)
        }
        .buttonStyle(MimichControlStyle(selected: tab == activeTab))
        .accessibilityLabel(Text(tab.title))
    }
    func searchSlot(width: CGFloat) -> some View { tabButton(.search) }

    var body: some View {
        VStack(spacing: 0) {
            tabs(searchWidth: 0)
            ZStack {
                artwork(navigation.displayedItem).offset(x: pagePreview?.outgoing ?? 0)
                if let page = pagePreview?.pageTarget {
                    artwork(page).offset(x: pagePreview?.incoming ?? 0)
                }
            }.clipped()
        }
    }

    func artwork(_ page: SidebarItem) -> Color {
        switch page {
        case .library: .red
        case .videos: .blue
        case .albums: .green
        default: .orange
        }
    }
}

struct SampleAsset: Identifiable {
    let id: String
    let date: Date? = nil
    var color: Color { id == "A" ? .red : id == "B" ? .blue : .green }
}
enum ImmichDate { static func long(_ date: Date) -> String { "" } }
struct RemoteThumbnail: View {
    let pipeline: ImagePipeline
    let assetID: String?
    enum Size { case thumbnail, preview }
    var size: Size = .thumbnail
    var placeholderSystemImage = ""
    var displayRendition: DisplayThumbnail?
    var traceAlbumCover = false
    var body: some View { SampleAsset(id: assetID ?? "A").color }
}
@MainActor @Observable final class ViewerFixture {
    let assets = ["A", "B", "C"].map { SampleAsset(id: $0) }
    var index = 0
    var position = ViewerPagePosition()
    var viewerDirection = 0
    var imageRevision = 0
    var metadata: ViewerFixture { self }
    let pipeline = ImagePipeline()
    func filmstrip(around id: String, radius: Int) -> [SampleAsset] { assets }
    func open(_ id: String) { index = assets.firstIndex { $0.id == id }! }
}

struct ViewerPreview: View {
    let model: ViewerFixture
    var imageRevision: Int { model.metadata.imageRevision }
    func stripImage(_ asset: SampleAsset) -> some View {
        RemoteThumbnail(pipeline: model.pipeline, assetID: asset.id)
    }
    var item: SampleAsset { model.assets[model.index] }
    var pageFraction: CGFloat { model.position.fraction }
    let mediaTransition = AnyTransition.identity
    var mediaItem: Color { item.color }
    @State var pageSize = CGSize.zero
    var landing: (id: String, outgoing: SampleAsset, distance: Int, spring: ViewerPageSpring)? { nil }
    func cancelSteps() { model.position = ViewerPagePosition() }
    let turnID: UUID? = nil
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    func neighbour(_ step: Int) -> SampleAsset? {
        let i = model.index + step
        return model.assets.indices.contains(i) ? model.assets[i] : nil
    }
    func preview(_ asset: SampleAsset) -> Color { asset.color }

    var body: some View {
        VStack(spacing: 0) { stage; filmstrip }
            .frame(width: 400, height: 256).background(.black)
    }
}
