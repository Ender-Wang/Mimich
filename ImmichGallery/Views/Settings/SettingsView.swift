import SwiftUI

enum MimmichAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    static let key = "mimmich.appearance"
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
    @AppStorage(MimmichTabStyle.key) private var tabStyle = MimmichTabStyle.iconAndText
    @AppStorage(MimmichAppearance.key) private var appearance = MimmichAppearance.system
    @AppStorage("viewer.videoLoop") private var loopVideos = false
    @AppStorage("mimmich.autoplayVideo") private var autoplay = true
    @AppStorage("mimmich.offline.photoQuality") private var offlineQuality = OfflinePhotoQuality.thumbnail
    @AppStorage("mimmich.offline.playback") private var offlineVideos = false
    var section = "general"

    var body: some View {
        Form {
            if section == "general" {
                Section {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(MimmichAppearance.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                    .mimmichPickerHover()
                    Picker("Tab Style", selection: $tabStyle) {
                        ForEach(MimmichTabStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .mimmichPickerHover()
                    HStack(spacing: 3) {
                        ForEach(MimmichTab.allCases) { tab in
                            tab.label(for: tabStyle)
                                .frame(width: tabStyle.tabWidth, height: MimmichChromeMetrics.primaryControlHeight)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Tab style preview")
                }
            }
            if section == "input" {
                Section {
                    Slider(value: $wheelMultiplier, in: 1...8, step: 0.5) {
                        Text("Mouse Wheel Speed")
                    } minimumValueLabel: {
                        Image(systemName: "tortoise").mimmichIcon(.compact)
                    } maximumValueLabel: {
                        Image(systemName: "hare").mimmichIcon(.compact)
                    }
                    .mimmichRowHover()
                } footer: {
                    Text("How far each notch of a mouse wheel scrolls the photo grid. Trackpads are not affected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if section == "playback" {
                Section {
                    Toggle("Show Photos in High Dynamic Range", isOn: $showHDR).mimmichRowHover()
                    Toggle("Play Videos Automatically", isOn: $autoplay).mimmichRowHover()
                    Toggle("Loop Videos", isOn: $loopVideos).mimmichRowHover()
                } footer: {
                    Text("On an HDR display, photos with HDR highlights are shown at their full brightness. To find them, the viewer downloads the original of each photo you open.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if section == "storage", let session = app.services {
                Section {
                    LabeledContent("Image Cache", value: ImmichByteCount.format(cacheSize))
                    Button("Clear Cache") {
                        session.pipeline.removeAll()
                        session.metadata.imageRevision += 1
                        session.invalidateGrids()
                        cacheSize = 0
                    }
                    .mimmichLabelHover()
                }
                if let offline = session.offline, let user = session.user {
                    Section {
                        Picker("Photo Quality", selection: $offlineQuality) {
                            ForEach(OfflinePhotoQuality.allCases) { Text($0.title).tag($0) }
                        }
                        .mimmichPickerHover()
                        Toggle("Save Video Playback", isOn: $offlineVideos).mimmichRowHover()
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
                                Button("Cancel") { offline.cancel() }.mimmichLabelHover()
                            }
                        } else {
                            Button("Refresh Offline Photos") {
                                offline.refresh(client: session.client, owner: user.id, quality: offlineQuality,
                                                videos: offlineVideos, handle: session.handle)
                            }
                            .mimmichLabelHover()
                            if offline.snapshot != nil {
                                Button("Remove Offline Photos", role: .destructive) { Task { await offline.clear() } }
                                    .mimmichLabelHover(destructive: true)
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
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity)
        .onAppear {
            cacheSize = Int64(app.services?.client.session.configuration.urlCache?.currentDiskUsage ?? 0)
        }
    }
}
