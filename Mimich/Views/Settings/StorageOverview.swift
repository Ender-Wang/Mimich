import SwiftUI

struct StorageOverview: View {
    let scroll: ScrollViewProxy
    @Binding var footprint: StorageFootprint?
    @Binding var cacheSize: Int64
    @Environment(AppModel.self) private var app
    @State private var available: Int64?
    @State private var failed = false

    var body: some View {
        Section {
            StorageOverviewBar(scroll: scroll, footprint: footprint, failed: failed)
            if failed || footprint?.incomplete == true {
                Text("Some storage could not be measured.").font(.callout).foregroundStyle(.secondary)
            }
            LabeledContent("Available on Mac") {
                if let available {
                    Text(available, format: .byteCount(style: .decimal)).monospacedDigit()
                } else {
                    Text("—")
                }
            }
            .task(id: app.currentAccountID) { await refresh() }
        } header: {
            SettingsHeading.storageOverview
        } footer: {
            Text("Includes local data for all accounts. Select a category to see details. Cache controls apply to the current account.")
        }
    }

    private func refresh() async {
        // Watch cheap counters while visible. A burst of downloads triggers at most one scan per interval.
        var previous: [Int64]?
        while !Task.isCancelled {
            let session = app.services
            let media = session?.mediaSync ?? app.catalogLaunch?.mediaSync
            let maps = session?.maps ?? app.catalogLaunch?.maps
            let coverage = session?.libraryIndex?.background.coverage
            cacheSize = Int64(session?.client.session.configuration.urlCache?.currentDiskUsage ?? 0)
            let counters = [cacheSize, media?.usage.bytes ?? 0, coverage?.bytes ?? 0, Int64(coverage?.details ?? 0),
                            Int64(session?.placeSync?.checked ?? 0), Int64(maps?.saved.reduce(0) { $0 + $1.bytes } ?? 0)]
            if previous != counters {
                do {
                    let measured = try await StorageFootprint.measure(.local)
                    try Task.checkCancellation()
                    footprint = measured
                    previous = counters
                    failed = false
                } catch {
                    if Task.isCancelled { return }
                    failed = true
                }
            }
            let free = await StorageFootprint.availableOnMac()
            if Task.isCancelled { return }
            available = free
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }
}

private extension StorageFootprint.Locations {
    static var local: Self {
        let base = URL.applicationSupportDirectory
        let media = FinderAccess.signingTeam == nil ? nil : FinderAccess.appGroup.flatMap {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0 + ".media")
        }
        return Self(support: base.appending(path: "Mimich"), caches: .cachesDirectory,
                    sharedMedia: media?.appending(path: "Mimich/Media"), widgets: WidgetFeed.directory,
                    finder: FinderAccess.rootDirectory,
                    mapCache: Bundle.main.bundleIdentifier.map { base.appending(path: $0 + "/.mapbox") })
    }
}

struct StorageOverviewBar: View {
    let scroll: ScrollViewProxy
    let footprint: StorageFootprint?
    let failed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingsHighlight) private var highlight

    var body: some View {
        // Reserve the final height so opening Library Index directly keeps its scroll position.
        let size = footprint ?? StorageFootprint()
        StorageBar(title: "Storage Used", summary: Text(size.total, format: .byteCount(style: .decimal)),
                   parts: parts(size)) { destination in
            highlight.wrappedValue = destination
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                scroll.scrollTo(destination.scrollID, anchor: .top)
            }
        }
        .opacity(footprint == nil ? 0 : 1)
        .accessibilityHidden(footprint == nil)
        .allowsHitTesting(footprint != nil)
        .overlay {
            if footprint == nil, !failed { ProgressView("Measuring Storage…").controlSize(.small) }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: footprint == nil)
    }

    private func parts(_ size: StorageFootprint) -> [StorageBar<SettingsHeading>.Part] {
        func part(_ id: SettingsHeading, _ title: LocalizedStringKey, _ color: Color, _ bytes: Int64) -> StorageBar<SettingsHeading>.Part {
            let share = Double(bytes) / Double(max(1, size.total))
            let amount = Text(bytes, format: .byteCount(style: .decimal, includesActualByteCount: true))
            let percent = Text(share, format: .percent.precision(.fractionLength(0...2)))
            return .init(id: id, title: title, color: color, bytes: bytes, detail: Text("\(amount) · \(percent)"))
        }
        return [
            part(.mediaCache, "Media Cache", .blue, size.media),
            part(.browsingCache, "Browsing Cache", .green, size.browsing),
            part(.libraryIndex, "Library Index", .purple, size.index),
            part(.offlineAccess, "Offline Maps", .orange, size.maps),
            part(.otherStorage, "Other", .yellow, size.other)
        ]
    }
}
