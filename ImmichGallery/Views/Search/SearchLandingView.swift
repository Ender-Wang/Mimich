import SwiftUI

struct SearchLandingView<Controls: View>: View {
    @Environment(\.mimmichWindowToolbarInset) private var windowToolbarInset
    let query: SearchQuery
    let recent: [SearchQuery]
    let places: [SearchExploreGroup.Item]
    let controls: Controls
    let select: (SearchQuery) -> Void
    let clearHistory: () -> Void
    var peopleRow: AnyView?
    var recentAssets: AnyView?
    let openPlaces: () -> Void
    var canDockControls = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !recent.isEmpty { history }
                if let peopleRow { peopleRow }
                if !places.isEmpty { placesRow }
                if let recentAssets { recentAssets }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 24)
        }
        .trackMimmichNavigationScroll(canDockControls)
        .modifier(MimmichNavigationInset(slidesContent: true) {
            controls.frame(maxWidth: .infinity)
        })
        .safeAreaPadding(.top, windowToolbarInset ?? 0)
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
            .labelStyle(MimmichIconLabelStyle())
            .containerRelativeFrame(.horizontal) { length, _ in max(length, 320) }
        }
        .contentMargins(.horizontal, MimmichChromeMetrics.catalogSideInset, for: .scrollContent)
        .accessibilityLabel("Recent Searches")
    }

    private var placesRow: some View {
        MimmichBrowseRow(title: "Places", symbol: "globe.europe.africa", open: openPlaces) {
            ForEach(Array(places.enumerated()), id: \.offset) { _, place in
                Button {
                    var next = query
                    next.city = place.value
                    select(next)
                } label: {
                    MimmichBrowseCard(assetID: place.data.id, title: place.value)
                }
                .buttonStyle(.plain)
                .help(place.value)
            }
        }
    }
}
