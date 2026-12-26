import Foundation
import Observation

@MainActor @Observable
final class SharingModel {
    let client: ImmichClient
    var presentation: SharingPresentation?
    let data: SharingData
    init(client: ImmichClient, data: SharingData? = nil) { self.client = client; self.data = data ?? SharingData() }
    var links: [SharedLink] { get { data.links } set { data.links = newValue } }
    var linksLoadError: String? { data.linksLoadError }
    var receivedPartners: [SharingPartner] { get { data.receivedPartners } set { data.receivedPartners = newValue } }
    var outgoingPartners: [SharingPartner] { get { data.outgoingPartners } set { data.outgoingPartners = newValue } }
    var linksAvailable: Bool { get { data.linksAvailable } set { data.linksAvailable = newValue } }
    var partnersAvailable: Bool { get { data.partnersAvailable } set { data.partnersAvailable = newValue } }
    var error: String? { get { data.error } set { data.error = newValue } }
    var backgroundError: String? { get { data.backgroundError } set { data.backgroundError = newValue } }
    var busy: Bool { get { data.busy } set { data.busy = newValue } }

    func reload() async {
        let revision = UUID()
        data.request = revision
        var linksAvailable = self.linksAvailable
        var partnersAvailable = self.partnersAvailable
        var backgroundError: String?
        do {
            let fresh = try await client.sharedLinks()
            guard data.request == revision, !Task.isCancelled else { return }
            links = fresh
            linksAvailable = true
            data.linksLoadError = nil
        } catch ImmichError.http(403, _), ImmichError.http(404, _) {
            guard data.request == revision, !Task.isCancelled else { return }
            links = []
            linksAvailable = false
            data.linksLoadError = nil
        } catch {
            guard data.request == revision, !Task.isCancelled else { return }
            data.linksLoadError = error.localizedDescription
            backgroundError = error.localizedDescription
        }
        do {
            let received = try await client.sharingPartners(direction: "shared-with")
            let outgoing = try await client.sharingPartners(direction: "shared-by")
            guard data.request == revision, !Task.isCancelled else { return }
            receivedPartners = received
            outgoingPartners = outgoing
            partnersAvailable = true
            data.partnersLoadError = nil
        } catch ImmichError.http(403, _), ImmichError.http(404, _) {
            guard data.request == revision, !Task.isCancelled else { return }
            receivedPartners = []
            outgoingPartners = []
            partnersAvailable = false
            data.partnersLoadError = nil
        } catch {
            guard data.request == revision, !Task.isCancelled else { return }
            data.partnersLoadError = error.localizedDescription
            backgroundError = error.localizedDescription
        }
        // Missing preference subtrees on older servers leave sharing available.
        struct Preferences: Decodable {
            struct Enabled: Decodable { var enabled: Bool? }
            var sharedLinks: Enabled?
        }
        if let preferences: Preferences = try? await client.get("users/me/preferences") {
            if preferences.sharedLinks?.enabled == false { linksAvailable = false }
        }
        guard data.request == revision, !Task.isCancelled else { return }
        self.linksAvailable = linksAvailable
        self.partnersAvailable = partnersAvailable
        self.backgroundError = backgroundError
        data.finished = true
        await data.onReload?()
    }

    @discardableResult
    func perform(_ action: () async throws -> Void) async -> Bool {
        guard !busy else { return false }
        error = nil
        busy = true
        defer { busy = false }
        do { try await action(); await reload(); return true }
        catch { self.error = error.localizedDescription; return false }
    }
}

@MainActor @Observable
final class SharingData {
    @ObservationIgnored var request = UUID()
    var finished = false
    @ObservationIgnored var onReload: (() async -> Void)?
    var links: [SharedLink] = []
    var linksLoadError: String?
    var partnersLoadError: String?
    var receivedPartners: [SharingPartner] = []
    var outgoingPartners: [SharingPartner] = []
    var linksAvailable = true
    var partnersAvailable = true
    var error: String?
    var backgroundError: String?
    var busy = false

}
