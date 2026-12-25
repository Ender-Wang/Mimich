import Foundation

extension ImmichClient {
    /// Share the account's proxy and cancellation scope while keeping Photon data ephemeral.
    func photonSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        return dedicatedSession(configuration)
    }
}

extension PhotonPlaceLookup {
    convenience init(client: ImmichClient, identity: String) {
        let account = identity.hasPrefix("offline-") ? nil : client.apiURL.absoluteString + "|" + identity
        let session = client.photonSession()
        self.init(account: account) { url in
            PhotonLog.event("route proxy=\(client.proxy?.transport.rawValue ?? "system")")
            if client.proxy != nil {
                // URLSession can bypass an explicit proxy for literal addresses and localhost.
                do { try ServerProxy.validateOrigin(url) }
                catch { throw PhotonProxyOriginError() }
            }
            return try await client.withSession(session) { session in
                // Build a plain request so Immich authorization headers never reach Photon.
                var request = URLRequest(url: url)
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.setValue("Mimich (+https://github.com/Ender-Wang/Mimich)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await session.data(for: request, delegate: PhotonRedirectPolicy())
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                return (data, http)
            }
        }
    }
}
