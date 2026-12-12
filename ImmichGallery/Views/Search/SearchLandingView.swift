import SwiftUI

struct SearchLandingView<Controls: View>: View {
    @Environment(\.mimmichWindowToolbarInset) private var windowToolbarInset
    let pipeline: ImagePipeline
    let query: SearchQuery
    let recent: [SearchQuery]
    let places: [SearchExploreGroup.Item]
    let controls: Controls
    let select: (SearchQuery) -> Void
    let clearHistory: () -> Void
    var peopleRow: AnyView?
    var recentAssets: AnyView?
    var openPlaces: (() -> Void)?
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
            .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)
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
            .containerRelativeFrame(.horizontal) { length, _ in max(length, 320) }
        }
        .accessibilityLabel("Recent Searches")
    }

    private var placesRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let openPlaces {
                Button(action: openPlaces) {
                    HStack(spacing: 8) {
                        Label("Places", systemImage: "globe.europe.africa")
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .font(.headline)
                    .frame(minHeight: 28)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
            } else {
                Text("Places").font(.headline).accessibilityAddTraits(.isHeader)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(Array(places.enumerated()), id: \.offset) { _, place in
                        Button {
                            var next = query
                            next.city = place.value
                            select(next)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                RemoteThumbnail(pipeline: pipeline, assetID: place.data.id)
                                    .frame(width: 144, height: 90)
                                    .clipShape(.rect(cornerRadius: 7))
                                Text(place.value).font(.callout.weight(.medium)).lineLimit(1)
                            }
                            .frame(width: 144, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(place.value)
                    }
                }
            }
            .accessibilityLabel("Places")
        }
    }
}
