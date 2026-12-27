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
    @Environment(AppModel.self) private var app
    @State private var cacheSize: Int64 = 0
    @AppStorage(WheelScroll.multiplierKey) private var wheelMultiplier = WheelScroll.defaultMultiplier
    @AppStorage(HDRPhotos.enabledKey) private var showHDR = true
    @AppStorage(MimichTabStyle.key) private var tabStyle = MimichTabStyle.iconAndText
    @AppStorage(MimichAppearance.key) private var appearance = MimichAppearance.system
    @AppStorage("viewer.videoLoop") private var loopVideos = false
    @AppStorage("mimich.autoplayVideo") private var autoplay = true
    @AppStorage("mimich.livePhotoSound") private var livePhotoSound = false
    @AppStorage("mimich.offline.photoQuality") private var offlineQuality = OfflinePhotoQuality.thumbnail
    @AppStorage("mimich.offline.playback") private var offlineVideos = false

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

        if let session = app.services {
            Section {
                LabeledContent("Image Cache", value: ImmichByteCount.format(cacheSize))
                Button("Clear Cache") {
                    session.pipeline.removeAll()
                    session.metadata.imageRevision += 1
                    session.invalidateGrids()
                    cacheSize = 0
                }
                .mimichLabelHover()
            } header: {
                SettingsHeading.storage
            }
            .onChange(of: ObjectIdentifier(session), initial: true) {
                cacheSize = Int64(session.client.session.configuration.urlCache?.currentDiskUsage ?? 0)
            }
            if let cache = session.mediaSync {
                ManagedMediaSettings(cache: cache).id(ObjectIdentifier(cache))
            }
            if let maps = session.maps {
                OfflineMapSettings(maps: maps, index: session.libraryIndex).id(ObjectIdentifier(maps))
            }
            if let offline = session.offline, let user = session.user {
                Section {
                    Picker("Photo Quality", selection: $offlineQuality) {
                        ForEach(OfflinePhotoQuality.allCases) { Text($0.title).tag($0) }
                    }
                    .mimichPickerHover()
                    Toggle("Save Video Playback", isOn: $offlineVideos).mimichRowHover()
                    if let snapshot = offline.snapshot {
                        LabeledContent("Thumbnails", value: snapshot.count.formatted())
                        if snapshot.previewCount > 0 { LabeledContent("Photo Previews", value: snapshot.previewCount.formatted()) }
                        if snapshot.playbackCount > 0 { LabeledContent("Playable Videos", value: snapshot.playbackCount.formatted()) }
                        LabeledContent("Last Refreshed") { Text(snapshot.date, format: .dateTime.month().day().hour().minute()) }
                    }
                    if let progress = offline.progress {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Saving assets… \(progress)")
                            Button("Cancel") { offline.cancel() }.mimichLabelHover()
                        }
                    } else {
                        Button("Refresh Offline Photos") {
                            offline.refresh(client: session.client, owner: user.id, quality: offlineQuality,
                                            videos: offlineVideos, handle: session.handle)
                        }
                        .mimichLabelHover()
                        if offline.snapshot != nil {
                            Button("Remove Offline Photos", role: .destructive) { Task { await offline.clear() } }
                                .mimichLabelHover(destructive: true)
                        }
                    }
                    if let error = offline.error { Text(error).foregroundStyle(.red) }
                } header: {
                    Text("Offline Photos")
                } footer: {
                    Text("Saves recent months of your own timeline, up to 800 assets and 2 GiB. Video playback is saved when available and within the storage limit.")
                }
                .task { await offline.load() }
            }
        } else if let launch = app.catalogLaunch {
            ManagedMediaSettings(cache: launch.mediaSync).id(ObjectIdentifier(launch.mediaSync))
            OfflineMapSettings(maps: launch.maps, index: nil).id(ObjectIdentifier(launch.maps))
        }
    }
}
