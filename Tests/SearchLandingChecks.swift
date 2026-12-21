// Offline presentation check with hidden windows. No app, credentials or live server.
import AppKit
import SwiftUI

// The offline harness has no window toolbar, image pipeline or login session.
// Exercise the landing page's real scroll hierarchy with fixed-size artwork.
enum MimmichChromeMetrics { static let catalogSideInset: CGFloat = 20 }
typealias MimmichIconLabelStyle = TitleAndIconLabelStyle

extension View {
    func reportMimmichScrollDistance() -> some View { self }
    func trackMimmichNavigationScroll(_ enabled: Bool) -> some View { self }
    func mimmichSlidingPageContent() -> some View { self }
}

struct MimmichBrowseRow<Cards: View>: View {
    let title: String
    let symbol: String
    let open: () -> Void
    let ids: [String]
    @ViewBuilder let cards: Cards

    var body: some View {
        VStack {
            Button(title, action: open)
            ScrollView(.horizontal) { LazyHStack { cards }.scrollTargetLayout() }
        }
    }
}

struct MimmichBrowseCard: View {
    let assetID: String
    let title: String
    var body: some View { Text(title).frame(width: 180, height: 150) }
}

@main private struct SearchLandingChecks {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let places = try ["Bergamo", "Brussels", "Burano", "Berlin", "Chicago", "A place with a longer name"].map { city in
            let asset = try JSONDecoder().decode(AssetResponse.self, from: Data(#"{"id":"\#(city)","type":"IMAGE","originalFileName":"fixture.jpg","fileCreatedAt":"2026-01-01T00:00:00Z","localDateTime":"2026-01-01T00:00:00Z","isFavorite":false,"isTrashed":false}"#.utf8))
            return SearchExploreGroup.Item(value: city, data: asset)
        }
        var scene = SearchQuery(); scene.text = "Blue sky"
        var filtered = SearchQuery(); filtered.favorites = true; filtered.city = "Bergamo"
        let output = URL(fileURLWithPath: "build/search-design", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for dark in [false, true] {
            for width: CGFloat in [380, 980] {
                for populated in [false, true] {
                    let content = SearchLandingView(
                        memory: BrowsePosition(),
                        query: SearchQuery(),
                        recent: populated ? [scene, filtered] : [], places: populated ? places : [],
                        select: { _ in }, clearHistory: {}, openPlaces: {})
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .background(Color(nsColor: .windowBackgroundColor))
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 820),
                                          styleMask: [.borderless], backing: .buffered, defer: false)
                    let host = NSHostingView(rootView: content)
                    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    window.contentView = host
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                    host.layoutSubtreeIfNeeded()
                    func checkScroll(_ view: NSView) {
                        if let scroll = view as? NSScrollView, !scroll.hasHorizontalScroller, let document = scroll.documentView {
                            precondition(document.frame.width <= scroll.bounds.width + 1,
                                         "The landing page must fit while its individual rows scroll horizontally")
                        }
                        for child in view.subviews { checkScroll(child) }
                    }
                    checkScroll(host)
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let filename = "\(dark ? "dark" : "light")-\(Int(width))-\(populated ? "places" : "empty").png"
                    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(filename))
                    window.orderOut(nil)
                }
            }
        }
        print("Search landing checks passed: light/dark, narrow/wide, recent and place suggestions, offline rendering")
    }
}
