import SwiftUI

struct PlaceName: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String

    var body: some View {
        Text(verbatim: text)
            .contentTransition(.opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: text)
    }
}

struct SearchLandingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let memory: BrowsePosition
    let query: SearchQuery
    let recent: [SearchQuery]
    let places: [SearchExploreGroup.Item]
    let select: (SearchQuery) -> Void
    let clearHistory: () -> Void
    var peopleRow: AnyView?
    var recentAssets: AnyView?
    let openPlaces: () -> Void
    var canDockControls = false
    var localPlacesRow: AnyView?
    var placeTitle: (SearchExploreGroup.Item) -> String = { $0.value }

    var body: some View {
        let sections = [recent.isEmpty ? nil : "history", peopleRow == nil ? nil : "people",
                        places.isEmpty && localPlacesRow == nil ? nil : "places", recentAssets == nil ? nil : "recent"].compactMap { $0 }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !recent.isEmpty { history.browseSection("history", in: memory) }
                if let peopleRow { peopleRow.browseSection("people", in: memory) }
                if let localPlacesRow { localPlacesRow.browseSection("places", in: memory) }
                else if !places.isEmpty { placesRow.browseSection("places", in: memory) }
                if let recentAssets { recentAssets.browseItem("recent") }
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 24)
            .reportMimichScrollDistance()
        }
        .rememberPosition(memory, ids: sections)
        .trackMimichNavigationScroll(canDockControls)
        .mimichSlidingPageContent()
    }

    private var history: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(recent.prefix(6).enumerated()), id: \.offset) { _, entry in
                    Button { select(entry) } label: {
                        Label(entry.text.isEmpty ? entry.chips.joined(separator: ", ") : entry.text,
                              systemImage: "clock.arrow.circlepath")
                            .lineLimit(1)
                            .frame(maxWidth: 164)
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
                Button(action: clearHistory) { Label("Clear", systemImage: "trash") }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
            .labelStyle(MimichIconLabelStyle())
            .containerRelativeFrame(.horizontal) { length, _ in max(length, 320) }
        }
        .contentMargins(.horizontal, MimichChromeMetrics.catalogSideInset, for: .scrollContent)
        .accessibilityLabel("Recent Searches")
    }

    private var placesRow: some View {
        MimichBrowseRow(title: "Places", symbol: "globe.europe.africa", open: openPlaces, ids: places.map(\.data.id)) {
            ForEach(Array(places.enumerated()), id: \.offset) { _, place in
                let title = placeTitle(place)
                Button {
                    var next = query
                    next.city = place.value
                    select(next)
                } label: {
                    MimichBrowseCard(assetID: place.data.id, title: title)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: title)
                }
                .buttonStyle(.plain)
                .help(title)
                .browseItem(place.data.id)
            }
        }
    }
}
