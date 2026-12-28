import SwiftUI

/// Map owns a single vertical viewport and the full city grid in both launch states.
/// The caller supplies the renderer, permitted controls, artwork and navigation destinations.
struct MapCatalog<Canvas: View, Thumbnail: View, Leading: View, Actions: View, Detail: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(LibrarySession.self) private var session
    @Environment(\.mimichPrimaryChromeHeight) private var primaryChromeHeight
    @Environment(\.mimichNativePrimaryToolbar) private var usesNativeToolbar
    @State private var scrollOffset: CGFloat = 0
    @FocusState private var focusedPlace: SidebarItem?

    let position: BrowsePosition
    let sort: MapPlaceSort
    let places: [ExploreMapPlace]
    var showsPlaces = true
    let destination: SidebarItem?
    let cover: (SidebarItem) -> CGImage?
    let openPlaces: () -> Void
    let openCard: (SidebarItem) -> Void
    @ViewBuilder let map: () -> Canvas
    @ViewBuilder let thumbnail: (String) -> Thumbnail
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let detail: (String, String) -> Detail

    var body: some View {
        MimichCardReveal(destination: destination, cover: cover, onReturn: { focusedPlace = $0 }) { phase in
            catalog(phase)
                .mimichPageToolbar(leading: leading, actions: actions)
        } detail: { card in
            if case .placeCard(.city(let id, let city)) = card { detail(id, city) }
        }
    }

    private func catalog(_ phase: MimichCardCatalogPhase) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Group {
                        // Keep the list's scroll position while releasing the renderer behind a settled timeline.
                        if phase == .covered { Color.clear }
                        else { map() }
                    }
                    .frame(height: max(380, geometry.size.height - 86))
                    .browseItem("map")
                    if showsPlaces { placesList.padding(.bottom, 18) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .suppressHoverWhileScrolling()
            .rememberPosition(position, ids: ["map"] + places.map { "city." + $0.city },
                              scope: BrowseScope(order: sort.rawValue))
            .background(ExploreMapSurface.background(for: colorScheme))
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                if !usesNativeToolbar { scrollOffset = offset }
            }
            // Move the scroll host so a native map mounted mid-push shares its position.
            .mimichSlidingPageContent()
            .overlay(alignment: .top) {
                if !usesNativeToolbar {
                    HStack {
                        leading()
                        Spacer()
                        actions()
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: MimichChromeMetrics.secondaryRowHeight)
                    .padding(.top, primaryChromeHeight)
                    .offset(y: -scrollOffset)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .clipped()
                    .mimichPageControlsHandoff()
                }
            }
        }
    }

    private var placesList: some View {
        MimichBrowseRow(title: "Places", symbol: "globe.europe.africa", open: openPlaces, showsCoverGrid: true) {
            ForEach(places) { place in
                placeCard(id: place.id, city: place.city)
            }
        }
    }

    private func placeCard(id: String, city: String) -> some View {
        let card = SidebarItem.placeCard(.city(id: id, name: city))
        return Button {
            openCard(card)
        } label: {
            VStack(spacing: 6) {
                MimichCatalogCover(route: card) {
                    thumbnail(id)
                }
                .accessibilityHidden(true)
                PlaceName(text: session.services.placeSync?.city(city, id: id) ?? city)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mimichMediaTarget()
        .traceMimichElement(.libraryCard)
        .focused($focusedPlace, equals: card)
        .browseItem("city." + city)
    }
}
