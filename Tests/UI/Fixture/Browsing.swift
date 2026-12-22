import SwiftUI

// Fixed artwork and data for the production browse views. No image decoding or network.
struct Album {
    let id = "album"
    let albumThumbnailAssetId = "A"
    let shared = true
    let albumName = "A long album name for testing a two-line caption"
    let assetCount = 20
    let createdAt: String? = nil, updatedAt: String? = nil, endDate: String? = nil, startDate: String? = nil
}
enum AlbumsSortBy { case title, itemCount, dateCreated, dateModified, mostRecentPhoto, oldestPhoto }
struct Person { let id = "p"; let name = "Person" }
struct ImagePipeline {
    func personThumbnail(_ id: String) async -> CGImage? { nil }
}
struct DisplayThumbnail {
    enum Surface { case card }
    let size: RemoteThumbnail.Size
    let pixelWidth: CGFloat
    let pixelHeight: CGFloat
    let surface: Surface
}
struct MimmichBrowsePreview {}
@Observable final class LibrarySession {
    var services: LibrarySession { self }
    let hiddenAssetIDs = Set<String>()
    let pipeline = ImagePipeline()
}
extension ImmichDate {
    static func parse(_ value: String) -> Date? {
        try? Date.ISO8601FormatStyle().year().month().day().parse(value)
    }
}
extension SampleAsset {
    var localDateTime: String? { nil }
    var ratio: CGFloat { 2 }
}
struct ExploreMemory {
    let id: String
    let type = "memory", title = "On This Day", yearsAgo = "1 year ago"
    let memoryAt: String? = nil
    var assets: [SampleAsset] { [SampleAsset(id: id)] }
}
@Observable final class MimmichBrowseAnchors {
    var movingID: String?
    var frames: [String: CGRect] = [:]
}
struct ViewerFrameAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
struct CropPreview: View {
    let fit: Bool
    let asset: SampleAsset? = .init(id: "A")
    let interaction = EmptyModifier()
    let movingAsset: String? = nil
    func picture(corner: CGFloat) -> some View { Color.red.clipShape(.rect(cornerRadius: corner)) }
}

extension View {
    func timelineSelection(_ selected: Bool, corner: CGFloat) -> some View { self }
    func mimmichCardSource(_ route: SidebarItem?, cornerRadius: CGFloat) -> some View { self }
    func reportMimmichScrollDistance() -> some View { self }
    func trackMimmichNavigationScroll(_ enabled: Bool) -> some View { self }
}

struct CatalogFixture: View {
    let anchors = MimmichBrowseAnchors()
    let session = LibrarySession()
    let ids = ["A", "B", "C", "D", "E", "F", "G"]

    var body: some View {
        VStack(spacing: 20) {
            MimmichBrowseRail(title: "Memories", ids: ids) {
                ForEach(ids, id: \.self) { id in
                    MimmichMemoryCard(memory: ExploreMemory(id: id), anchors: anchors, isTimeline: true)
                        .browseItem(id)
                }
            }
            .frame(height: 176)
            HStack(alignment: .top, spacing: 20) {
                AlbumCell(album: Album(), pipeline: ImagePipeline(), sortBy: .title)
                    .frame(width: 144).mimmichMediaTarget()
                MimmichPersonCard(pipeline: ImagePipeline(), person: Person())
            }
            Spacer()
        }
        .environment(session)
    }
}

struct SearchQuery {
    var text = ""
    var chips: [String] = []
    var city: String?
}
enum SearchExploreGroup {
    struct Item { let value: String; let data: SampleAsset }
}
struct SearchFixture: View {
    let populated: Bool
    init(populated: Bool = true) { self.populated = populated }
    var body: some View {
        let history = [SearchQuery(text: "Blue sky"), SearchQuery(text: "Trees by the lake")]
        let places = ["A", "B", "C", "D", "E"].map {
            SearchExploreGroup.Item(value: "A city with a long name \($0)", data: SampleAsset(id: $0))
        }
        SearchLandingView(memory: BrowsePosition(), query: SearchQuery(),
                          recent: populated ? history : [], places: populated ? places : [],
                          select: { _ in }, clearHistory: {}, openPlaces: {})
            .environment(LibrarySession())
    }
}
