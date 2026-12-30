import SwiftUI

enum MimichAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    static let key = "mimich.appearance"
    var id: Self { self }
    var title: LocalizedStringResource {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct SettingsView: View {
    @AppStorage(WheelScroll.multiplierKey) private var wheelMultiplier = WheelScroll.defaultMultiplier
    @AppStorage(HDRPhotos.enabledKey) private var showHDR = true
    @AppStorage(MimichTabStyle.key) private var tabStyle = MimichTabStyle.iconAndText
    @AppStorage(MimichAppearance.key) private var appearance = MimichAppearance.system
    @AppStorage("viewer.videoLoop") private var loopVideos = false
    @AppStorage("mimich.autoplayVideo") private var autoplay = true
    @AppStorage("mimich.livePhotoSound") private var livePhotoSound = false

    var body: some View {
        Section {
            Picker("Appearance", selection: $appearance) {
                ForEach(MimichAppearance.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .mimichPickerHover()
            Picker("Tab Style", selection: $tabStyle) {
                ForEach(MimichTabStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .mimichPickerHover()
            HStack(spacing: 3) {
                ForEach(MimichTab.allCases) { tab in
                    tab.label(for: tabStyle)
                        .frame(width: tabStyle.tabWidth, height: MimichChromeMetrics.primaryControlHeight)
                }
            }
            .frame(maxWidth: .infinity)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tab style preview")
        } header: {
            SettingsHeading.appearance
        }

        Section {
            Toggle("Show Photos in High Dynamic Range", isOn: $showHDR).mimichRowHover()
            Toggle("Play Live Photos with Sound", isOn: $livePhotoSound).mimichRowHover()
            Toggle("Play Videos Automatically", isOn: $autoplay).mimichRowHover()
            Toggle("Loop Videos", isOn: $loopVideos).mimichRowHover()
        } header: {
            SettingsHeading.playback
        } footer: {
            Text("On an HDR display, photos with HDR highlights are shown at their full brightness. To find them, the viewer downloads the original of each photo you open.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section {
            Slider(value: $wheelMultiplier, in: 1...8, step: 0.5) {
                Text("Mouse Wheel Speed")
            } minimumValueLabel: {
                Image(systemName: "tortoise").mimichIcon(.compact)
            } maximumValueLabel: {
                Image(systemName: "hare").mimichIcon(.compact)
            }
            .mimichRowHover()
        } header: {
            SettingsHeading.input
        } footer: {
            Text("How far each notch of a mouse wheel scrolls the photo grid. Trackpads are not affected.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct StorageSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var cacheSize: Int64 = 0
    @State private var footprint: StorageFootprint?

    var body: some View {
        if app.services != nil || app.catalogLaunch != nil {
            StorageOverview(footprint: $footprint, cacheSize: $cacheSize)
        }
        if let store = app.services?.libraryIndex?.store ?? app.catalogLaunch?.store {
            TransferSettings(store: store).id(store.downloadFolderKey + ".transfers")
            DownloadSettings(key: store.downloadFolderKey).id(store.downloadFolderKey)
        }
        if let session = app.services {
            if session.catalog == nil, session.preferences == nil || session.preferences?.download != nil {
                AccountPreferencesView(session: session, section: .archives).id(ObjectIdentifier(session))
            }
            LibraryIndexSettings(session: session).id(ObjectIdentifier(session))
            if session.libraryIndex == nil { savedSize(.libraryIndex, footprint?.index) }
            if let places = session.placeSync {
                PlaceCacheSettings(sync: places).id(ObjectIdentifier(places))
            }
            if let cache = session.mediaSync {
                ManagedMediaSettings(cache: cache).id(ObjectIdentifier(cache))
            } else {
                savedSize(.mediaCache, footprint?.media)
            }
            browsingCache(session)
            if let maps = session.maps {
                OfflineMapSettings(maps: maps, index: session.libraryIndex).id(ObjectIdentifier(maps))
            } else {
                savedSize(.offlineAccess, footprint?.maps)
            }
        } else if let launch = app.catalogLaunch {
            savedSize(.libraryIndex, footprint?.index)
            ManagedMediaSettings(cache: launch.mediaSync).id(ObjectIdentifier(launch.mediaSync))
            savedSize(.browsingCache, footprint?.browsing)
            OfflineMapSettings(maps: launch.maps, index: nil).id(ObjectIdentifier(launch.maps))
        } else {
            ContentUnavailableView("Sign In to View This Pane", systemImage: "person.crop.circle")
        }
        if let footprint, app.services != nil || app.catalogLaunch != nil {
            Section {
                LabeledContent("Widgets", value: footprint.widgets, format: .byteCount(style: .decimal))
                LabeledContent("Finder", value: footprint.finder, format: .byteCount(style: .decimal))
                LabeledContent("App Support and Caches", value: footprint.support, format: .byteCount(style: .decimal))
            } header: {
                SettingsHeading.otherStorage
            }
        }
    }

    // A cached launch can show disk usage before account-specific controls are available.
    @ViewBuilder private func savedSize(_ heading: SettingsHeading, _ bytes: Int64?) -> some View {
        if let bytes {
            Section {
                LabeledContent("All Accounts", value: bytes, format: .byteCount(style: .decimal))
            } header: {
                heading
            }
        }
    }

    private func browsingCache(_ session: AccountServices) -> some View {
        Section {
            LabeledContent("Storage Used", value: cacheSize, format: .byteCount(style: .decimal))
            Button("Clear Browsing Cache") {
                session.pipeline.removeAll()
                session.metadata.imageRevision += 1
                session.invalidateGrids()
                cacheSize = 0
            }
            .mimichLabelHover()
        } header: {
            SettingsHeading.browsingCache
        } footer: {
            let limit = Int64(ImmichClient.browsingCacheDiskCapacity)
            Text("Mimich automatically caches up to \(limit, format: .byteCount(style: .decimal)) per account for faster browsing. Clearing this cache leaves Keep Offline files intact.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: ObjectIdentifier(session), initial: true) {
            cacheSize = Int64(session.client.session.configuration.urlCache?.currentDiskUsage ?? 0)
        }
    }
}

private struct PlaceCacheSettings: View {
    let sync: PlaceSync
    @State private var bytes: Int64?

    private var status: Text {
        if sync.paused { return Text("Paused") }
        if sync.loading { return Text("Checking Index…") }
        if sync.failed { return Text("Couldn’t Read Place Cache") }
        if sync.total == 0 { return Text("Waiting for Indexed Locations") }
        if sync.running, let retry = sync.retry, retry > Date() {
            return Text("Retrying at \(retry, format: .dateTime.hour().minute().second())")
        }
        if sync.checked == sync.total { return Text("Up to date") }
        if sync.running && sync.rebuilding { return Text("Rebuilding Place Cache…") }
        if sync.running { return Text("Caching Place Names…") }
        return Text("Ready")
    }

    var body: some View {
        Section {
            if sync.available {
                Toggle("Automatically Cache Place Names", isOn: Binding(get: { sync.automatic }, set: sync.setAutomatic))
                    .mimichRowHover()
                VStack(alignment: .leading, spacing: 8) {
                    StorageProgressHeader(title: status, fraction: sync.total > 0 ? Double(sync.checked) / Double(sync.total) : nil,
                                          active: sync.loading)
                    StorageBarCaption(size: bytes.map { Text($0, format: .byteCount(style: .decimal)) } ?? Text("—")) {
                        Text("\(sync.checked.formatted()) of \(sync.total.formatted()) assets with GPS checked")
                    }
                    .help("Cached place records across all languages, included in the Library Index size.")
                    .task(id: StorageSample(sync.checked, updating: sync.loading || sync.running)) {
                        let measured = await sync.cacheBytes()
                        if !Task.isCancelled { bytes = measured }
                    }
                    LabeledContent("Resolved", value: sync.resolved, format: .number)
                        .padding(.top, 4)
                    LabeledContent("No Match", value: sync.unmatched, format: .number)
                    if sync.pendingRefresh > 0 {
                        LabeledContent("Due for Refresh", value: sync.pendingRefresh, format: .number)
                    }
                    LabeledContent("Awaiting Retry", value: sync.awaitingRetry, format: .number)
                }
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                HStack {
                    if sync.running { Button("Pause", action: sync.pause).mimichLabelHover() }
                    if sync.paused { Button("Resume", action: sync.sync).mimichLabelHover() }
                    else if sync.failed || sync.awaitingRetry > 0 { Button("Retry", action: sync.sync).mimichLabelHover() }
                    else {
                        Button("Sync Now", action: sync.sync)
                            .mimichLabelHover()
                            .disabled(sync.running || sync.loading || sync.total == 0)
                    }
                    Button("Rebuild Place Cache", action: sync.rebuild)
                        .mimichLabelHover()
                        .disabled(!sync.canRebuild)
                        .help("Recheck all indexed GPS locations on your custom Photon server. Keep existing names until replacements arrive and preserve manual corrections.")
                }
                .disabled(sync.offline)
            } else {
                Text("Enable Photon with a custom server in Connections → Maps & Places to cache place names.")
            }
        } header: {
            SettingsHeading.placeCache
        } footer: {
            if sync.available {
                Text("Sync sends indexed GPS coordinates to your custom Photon server. Photos and videos stay on their own download schedule.")
            }
        }
    }
}
