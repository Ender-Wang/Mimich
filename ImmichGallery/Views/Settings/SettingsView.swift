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
    var section = "general"

    var body: some View {
        Form {
            if section == "general" {
                Section("Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(MimmichAppearance.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                    Picker("Tab Style", selection: $tabStyle) {
                        ForEach(MimmichTabStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    HStack(spacing: 12) {
                        ForEach(MimmichTab.allCases) { tab in
                            VStack(spacing: 3) {
                                if tabStyle != .textOnly { Image(systemName: tab.symbol).font(.system(size: 18, weight: .semibold)) }
                                if tabStyle != .iconOnly { Text(tab.title).font(.caption) }
                            }
                            .frame(minWidth: 52)
                        }
                    }
                    .padding(10).adaptiveGlass(in: Capsule())
                    .accessibilityLabel("Tab style preview")
                }
            }
            if section == "input" {
                Section {
                    Slider(value: $wheelMultiplier, in: 1...8, step: 0.5) {
                        Text("Mouse Wheel Speed")
                    } minimumValueLabel: {
                        Image(systemName: "tortoise")
                    } maximumValueLabel: {
                        Image(systemName: "hare")
                    }
                } footer: {
                    Text("How far each notch of a mouse wheel scrolls the photo grid. Trackpads are not affected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if section == "playback" {
                Section {
                    Toggle("Show Photos in High Dynamic Range", isOn: $showHDR)
                    Toggle("Play Videos Automatically", isOn: $autoplay)
                    Toggle("Loop Videos", isOn: $loopVideos)
                } footer: {
                    Text("On an HDR display, photos with HDR highlights are shown at their full brightness. To find them, the viewer downloads the original of each photo you open.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if section == "storage", let session = app.services {
                Section {
                    LabeledContent("Image Cache", value: cacheSize.formatted(.byteCount(style: .file)))
                    Button("Clear Cache") {
                        session.pipeline.removeAll()
                        session.metadata.imageRevision += 1
                        session.invalidateGrids()
                        cacheSize = 0
                    }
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
