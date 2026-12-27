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

    var body: some View {
        if let session = app.services {
            LibraryIndexSettings(session: session).id(ObjectIdentifier(session))
            if let cache = session.mediaSync {
                ManagedMediaSettings(cache: cache).id(ObjectIdentifier(cache))
            }
            browsingCache(session)
            if let maps = session.maps {
                OfflineMapSettings(maps: maps, index: session.libraryIndex).id(ObjectIdentifier(maps))
            }
        } else if let launch = app.catalogLaunch {
            ManagedMediaSettings(cache: launch.mediaSync).id(ObjectIdentifier(launch.mediaSync))
            OfflineMapSettings(maps: launch.maps, index: nil).id(ObjectIdentifier(launch.maps))
        } else {
            ContentUnavailableView("Sign In to View This Pane", systemImage: "person.crop.circle")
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
