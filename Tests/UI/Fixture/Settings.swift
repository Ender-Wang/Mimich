import SwiftUI

// Only the fixture owns these services. No keychain, live server, disk cache or updater.
enum WheelScroll { static let multiplierKey = "wheel"; static let defaultMultiplier = 1.0 }
enum HDRPhotos { static let enabledKey = "hdr" }
enum MimichUITrace { static func action(_ item: MimichUIElement, _ name: String) {} }
enum ImmichError: Error { case http(Int, String) }

extension View {
    func mimichTabCapsule(height: CGFloat) -> some View {
        padding(.horizontal, 4).frame(height: height).background(.thinMaterial, in: .capsule)
    }
}

@MainActor @Observable final class AppModel {
    var services: AccountServices? = AccountServices()
    let store = UserDefaults(suiteName: "io.github.ender-wang.Mimich.tests.fixture.settings")!

    init() {
        store.removePersistentDomain(forName: "io.github.ender-wang.Mimich.tests.fixture.settings")
    }
}

@MainActor @Observable final class AccountServices {
    let photon = PhotonPlaceLookup { url in
        let status = url.host() == "failed.invalid" ? 503 : 200
        return (Data(#"{"features":[]}"#.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    var preferencesSaveError: String?
    var loads = 0
    var loadDelay: Duration = .milliseconds(60)
    var writes: [AccountPreferences] = []
    let serverURL = URL(string: "https://example.invalid")!
    var client: AccountServices { self }
    private var remote = AccountPreferences(
        memories: .init(enabled: true), ratings: .init(enabled: true),
        folders: .init(enabled: true), tags: .init(enabled: true),
        people: .init(enabled: true), sharedLinks: .init(enabled: true),
        download: .init(archiveSize: 4_294_967_296, includeEmbeddedVideos: false),
        emailNotifications: .init(enabled: true)
    )

    func queuePreferences<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try await work()
    }

    func accountPreferences() async throws -> AccountPreferences {
        loads += 1
        try await Task.sleep(for: loadDelay)
        return remote
    }

    func updateAccountPreferences(_ delta: AccountPreferences) async throws -> AccountPreferences {
        writes.append(delta)
        if let value = delta.memories { remote.memories = value }
        if let value = delta.download { remote.download = value }
        if let value = delta.sharedLinks { remote.sharedLinks = value }
        return remote
    }

    func setPreferences(_ value: AccountPreferences) {}
    func handle(_ error: any Error) {}
}

struct StorageSettingsView: View {
    let scroll: ScrollViewProxy
    static var headingY: [SettingsHeading: CGFloat] = [:]

    private func heading(_ section: SettingsHeading) -> some View {
        section.onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
            Self.headingY[section] = $0
        }
    }

    var body: some View {
        Section {
            let size = StorageFootprint(media: 1_000_000_000, browsing: 250_000_000, index: 99_000_000, finder: 500)
            StorageOverviewBar(scroll: scroll, footprint: size, failed: false)
            LabeledContent("Available on Mac", value: "40 GB")
        } header: { heading(.storageOverview) }
        Section { Text("Indexed photos").frame(height: 450) } header: { heading(.libraryIndex) }
        Section { Text("Cached details") } header: { SettingsHeading.metadata }
        Section { Text("Indexed Assets with GPS") } header: { SettingsHeading.placeCache }
        Section { Text("Keep Offline").frame(height: 620) } header: { heading(.mediaCache) }
        Section { Text("Storage Used") } header: { SettingsHeading.browsingCache }
        Section { Text("Maps") } header: { SettingsHeading.offlineAccess }
        Section { Text("App Support and Caches") } header: { SettingsHeading.otherStorage }
    }
}
struct MacNotificationPreference: View {
    var body: some View { Toggle("System Notifications", isOn: .constant(true)) }
}

struct AccountSettingsView: View {
    let session: AccountServices
    var body: some View { Section { Text("Test profile") } header: { SettingsHeading.profile } }
}
struct AccountSecurityView: View {
    let session: AccountServices
    var body: some View { Section { Text("Password") } header: { SettingsHeading.security } }
}
struct AccountUsageView: View {
    let session: AccountServices
    var body: some View { Section { Text("Storage") } header: { SettingsHeading.usage } }
}
struct AccountSwitcherView: View {
    var body: some View { Section { Text("Test server") } header: { SettingsHeading.servers } }
}
struct FinderAccessSettingsView: View {
    var body: some View {
        Section { ForEach(0..<14) { Text("Folder \($0)") } } header: { SettingsHeading.finder }
    }
}
struct CrosslinkSettingsView: View {
    var body: some View { Section { Text("Other Apps") } header: { SettingsHeading.crosslink } }
}
struct UpdateSettingsView: View {
    var body: some View { Section { Text("Version") } header: { SettingsHeading.updates } }
}
