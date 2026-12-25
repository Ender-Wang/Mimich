import Observation
import Sparkle
import SwiftUI

/// In-app updates with Sparkle. The feed URL and the public signing key are in Info.plist;
/// releases publish a signed appcast next to the ZIP (see docs/Updates.md).
@MainActor @Observable
final class AppUpdater {
    static let shared = AppUpdater()
    #if DEBUG
    static let isDevelopment = true
    #else
    static let isDevelopment = false
    #endif
    static let available: Bool = {
        guard !isDevelopment, let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https", url.host != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return false }
        return true
    }()

    @ObservationIgnored private let controller = SPUStandardUpdaterController(
        startingUpdater: AppUpdater.available, updaterDelegate: nil, userDriverDelegate: nil)
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    private var updater: SPUUpdater { controller.updater }

    private(set) var canCheckForUpdates = false

    /// Checks when the app opens and once a day.
    var automaticallyChecks = false {
        didSet {
            if updater.automaticallyChecksForUpdates != automaticallyChecks {
                updater.automaticallyChecksForUpdates = automaticallyChecks
            }
        }
    }

    /// Downloads updates silently and installs them when the app quits, instead of asking first.
    var automaticallyDownloads = false {
        didSet {
            if updater.automaticallyDownloadsUpdates != automaticallyDownloads {
                updater.automaticallyDownloadsUpdates = automaticallyDownloads
            }
        }
    }

    var allowsAutomaticDownloads: Bool { Self.available && updater.allowsAutomaticUpdates }

    var versionDescription: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private init() {
        guard Self.available else { return }
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            MainActor.assumeIsolated { self?.canCheckForUpdates = updater.canCheckForUpdates }
        }
        refresh()
    }

    /// Re-reads the preferences, which Sparkle's update window can also change.
    func refresh() {
        guard Self.available else { return }
        automaticallyChecks = updater.automaticallyChecksForUpdates
        automaticallyDownloads = updater.automaticallyDownloadsUpdates
    }

    /// Shows the progress and the result, including "You're up to date".
    func checkForUpdates() { if Self.available { updater.checkForUpdates() } }

    /// Called once at launch. Unless updates install automatically, a new version opens
    /// Sparkle's window with the release notes and Install / Remind Me Later / Skip.
    /// With automatic updates, it is downloaded quietly and installed when the app quits.
    func checkAtLaunch() {
        guard Self.available, updater.automaticallyChecksForUpdates else { return }
        Task {
            // Let the library window appear first.
            try? await Task.sleep(for: .seconds(3))
            if !updater.sessionInProgress { updater.checkForUpdatesInBackground() }
        }
    }
}

struct UpdateCommands: Commands {
    let updater: AppUpdater
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates)
        }
    }
}

struct UpdateSettingsView: View {
    @Bindable private var updater = AppUpdater.shared

    var body: some View {
        Section {
            Section {
                Toggle("Check for Updates Automatically", isOn: $updater.automaticallyChecks)
                    .mimichRowHover()
                    .disabled(!AppUpdater.available)
                if updater.allowsAutomaticDownloads {
                    Toggle("Download and Install Updates Automatically", isOn: $updater.automaticallyDownloads)
                        .mimichRowHover()
                        .disabled(!updater.automaticallyChecks)
                }
            } footer: {
                if AppUpdater.isDevelopment {
                    Text("Development builds update automatically from the local source code.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if AppUpdater.available {
                    Text("Mimich checks when it opens and once a day. Automatic updates install the next time you quit the app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("A signed Mimich update feed hasn’t been configured.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                LabeledContent("Current Version", value: updater.versionDescription)
                HStack {
                    Spacer()
                    Button("Check for Updates…") { updater.checkForUpdates() }.mimichLabelHover()
                        .disabled(!updater.canCheckForUpdates)
                }
            }
        } header: {
            SettingsHeading.updates
        }
        .onAppear { updater.refresh() }
    }
}
