import AppKit
import CryptoKit
import Observation

/// Opt in with MIMICH_TRACE_LAUNCH=1. Each milestone prints once, without account or media data.
@MainActor enum LaunchTrace {
    #if DEBUG
    private static let start: ContinuousClock.Instant? = ProcessInfo.processInfo.environment["MIMICH_TRACE_LAUNCH"] == "1" ? .now : nil
    private static var recorded = Set<String>()
    #endif

    static func mark(_ stage: String) {
        #if DEBUG
        guard let start, recorded.insert(stage).inserted else { return }
        let time = start.duration(to: .now).components
        print("launch stage=\(stage) elapsedMs=\(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000)")
        #endif
    }
}

@MainActor @Observable
final class AppModel {
    enum Phase {
        case launching
        case signedOut
        case signedIn(AccountServices)
    }
    private(set) var phase: Phase = .launching {
        didSet { // Widget
            switch phase {
            case .signedIn(let services): WidgetFeedUpdater.shared.start(services)
            case .signedOut: WidgetFeedUpdater.shared.clear()
            case .launching: break
            }
        }
    }
    private(set) var entries: [AccountVault.Entry] = []
    private(set) var switching = false
    private(set) var currentAccountID: String?
    private(set) var offlineLaunch: OfflineLaunch?

    /// Only exposes cached responses. No signed-in services or request fallback before verification.
    struct CatalogLaunch {
        let store: LibraryIndexStore
        let lease: IndexLease
        let browser: CatalogBrowser
        let maps: OfflineMaps
        let coverage: LibraryIndexStore.Coverage
        let snapshotOnly: Bool
        private let client: ImmichClient
        let mediaSync: ManagedMediaSync
        var supportsLockedFolder: Bool { client.exploreSupportsLockedFolder }

        @MainActor init(store: LibraryIndexStore, client: ImmichClient, account: String, maps: OfflineMaps,
                        snapshotOnly: Bool = false) async throws {
            let lease = IndexLease()
            let browser = CatalogBrowser(store: store, lease: lease, options: WindowBrowsing(account: account))
            self.snapshotOnly = snapshotOnly
            if snapshotOnly { browser.useSnapshot() }
            else { try await browser.prepare() }
            self.lease = lease
            self.store = store
            self.client = client
            self.browser = browser
            // No path monitor or transfer session until account verification.
            mediaSync = ManagedMediaSync(store: store, client: client)
            self.maps = maps
            coverage = snapshotOnly ? .init() : try await store.coverage()
        }

        @concurrent func artwork(_ id: String, preview: Bool, person: Bool = false, globe: Bool = false,
                                 saved: URL? = nil) async -> CGImage? {
            guard lease.valid, !Task.isCancelled else { return nil }
            let pixels = preview ? 1600 : 384
            func trace(_ source: ThumbnailSourceTrace.Source) {
                if !preview, !person, lease.valid, !Task.isCancelled { ThumbnailSourceTrace.record(source) }
            }
            func managed() async -> CGImage? {
                guard !person, lease.valid, !Task.isCancelled,
                      let data = await mediaSync.reader.data(id), lease.valid, !Task.isCancelled,
                      let image = ImagePipeline.decode(data, maxPixelSize: pixels) else { return nil }
                return globe ? GlobeThumbnail.project(image) : image
            }
            if !preview, let image = await managed() {
                trace(.offlineManaged)
                return image
            }
            guard lease.valid, !Task.isCancelled else { return nil }
            if let saved, let data = try? Data(contentsOf: saved, options: .mappedIfSafe),
               let image = ImagePipeline.decode(data, maxPixelSize: pixels) {
                trace(.offlineSnapshot)
                return globe ? GlobeThumbnail.project(image) : image
            }
            guard lease.valid, !Task.isCancelled else { return nil }
            let cache = client.session.configuration.urlCache
            let sizes: [ImmichClient.ThumbnailSize] = preview ? [.fullsize, .preview, .thumbnail] : [.thumbnail, .preview]
            let requests = person ? [client.personThumbnailRequest(id)] : sizes.map { client.thumbnailRequest(id, size: $0) }
            for request in requests {
                if let hit = cache?.cachedResponse(for: request), let http = hit.response as? HTTPURLResponse,
                   http.statusCode == 200, let image = ImagePipeline.decode(hit.data, maxPixelSize: pixels) {
                    guard lease.valid, !Task.isCancelled else { return nil }
                    trace(.offlineHTTP)
                    return globe ? GlobeThumbnail.project(image) : image
                }
            }
            trace(.offlineMiss)
            return preview ? await managed() : nil
        }
    }

    private(set) var catalogLaunch: CatalogLaunch? {
        didSet {
            oldValue?.lease.cancel()
            oldValue?.mediaSync.stop()
        }
    }

    private func clearLaunch() {
        catalogLaunch = nil
        offlineLaunch = nil
    }

    var accountError: String?

    var services: AccountServices? {
        if case .signedIn(let services) = phase { services } else { nil }
    }

    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    @ObservationIgnored private var offlineStores: [UUID: OfflinePhotoStore] = [:]
    @ObservationIgnored private var indexStores: [UUID: LibraryIndexStore] = [:]
    @ObservationIgnored private var mapStores: [UUID: OfflineMaps] = [:]

    private func maps(for id: UUID) -> OfflineMaps {
        if let existing = mapStores[id] { return existing }
        let maps = OfflineMaps(authorization: id)
        mapStores[id] = maps
        return maps
    }

    init() {
        LaunchTrace.mark("app-model")
        MacIntegrationRouter.shared.app = self
    }

    private func refreshEntries() throws {
        entries = try AccountVault.loadEntries()
    }

    func restore() async {
        if let restoreTask { await restoreTask.value; return }
        guard case .launching = phase else { return }
        let task = Task { await restoreAccount() }
        restoreTask = task
        await task.value
        restoreTask = nil
    }

    func retryOfflineValidation() async {
        guard case .signedOut = phase, offlineLaunch != nil || catalogLaunch != nil, !switching else { return }
        phase = .launching
        await restore()
    }

    private func offlineStore(_ entry: AccountVault.Entry?) -> OfflinePhotoStore? {
        guard let id = entry?.offlineAuthorization else { return nil }
        if let existing = offlineStores[id] { return existing }
        let store = OfflinePhotoStore(authorization: id)
        offlineStores[id] = store
        return store
    }

    private func indexStore(_ entry: AccountVault.Entry) -> LibraryIndexStore? {
        guard let id = entry.offlineAuthorization else { return nil }
        if let existing = indexStores[id] { return existing }
        let identity = Data(SHA256.hash(data: Data(entry.id.utf8))).base64EncodedString()
        let mediaBase = FinderAccess.signingTeam == nil ? nil : FinderAccess.appGroup.flatMap {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0 + ".media")
        }
        let store = LibraryIndexStore(authorization: id, account: identity, owner: entry.userID, mediaBase: mediaBase)
        indexStores[id] = store
        return store
    }

    private func retireOffline(for entry: AccountVault.Entry) async {
        guard let store = offlineStore(entry) else { return }
        do { try AccountVault.revokeOfflineAuthorization(entry) }
        catch { accountError = error.localizedDescription }
        do { try await store.retire() }
        catch { accountError = error.localizedDescription }
        do { try await indexStore(entry)?.retire() }
        catch { accountError = error.localizedDescription }
        if let id = entry.offlineAuthorization {
            do { try await maps(for: id).retire() }
            catch { accountError = error.localizedDescription }
            mapStores.removeValue(forKey: id)
            offlineStores.removeValue(forKey: id)
            indexStores.removeValue(forKey: id)
        }
    }

    private func readOfflineLaunch(for selected: AccountVault.Entry, from store: OfflinePhotoStore) async {
        guard let snapshot = try? await store.snapshot(), snapshot.count > 0,
              let page = try? await store.page(snapshot), !page.isEmpty,
              !Task.isCancelled, currentAccountID == selected.id, case .launching = phase else { return }
        offlineLaunch = OfflineLaunch(store: store, snapshot: snapshot, initialPage: page)
    }

    private func restoreAccount() async {
        do {
            LaunchTrace.mark("restore")
            let snapshot = try AccountVault.launchAccount()
            entries = snapshot.entries
            PhotonPlaceLookup.adoptLegacyPreferences(accounts: entries.map(\.id))
            let selected = snapshot.selected
            if currentAccountID != selected?.id || selected?.offlineAuthorization == nil {
                clearLaunch()
            } else if let selected, let launch = catalogLaunch, launch.store !== indexStore(selected) {
                clearLaunch()
            }
            guard let account = selected?.account ?? AccountVault.legacyAccountForMigration else {
                phase = .signedOut
                return
            }
            currentAccountID = selected?.id
            // Keep saved accounts available for repair even if the selected proxy is invalid.
            let client = try selected == nil
                ? AccountVault.client(for: account)
                : AccountVault.client(for: account, proxy: AccountVault.resolve(snapshot.profile))
            LaunchTrace.mark("identity-request")
            // The cache and identity request run independently. The network result owns the decision to retain it.
            let cacheTask = Task {
                guard let selected else { return }
                if let store = indexStore(selected), let authorization = selected.offlineAuthorization,
                   selected.account.apiURL == client.apiURL, currentAccountID == selected.id,
                   catalogLaunch?.store !== store,
                   let launch = try? await CatalogLaunch(store: store, client: client.accountIsolated(userID: authorization.uuidString),
                                                        account: selected.id, maps: maps(for: authorization)),
                   !Task.isCancelled, currentAccountID == selected.id, case .launching = phase {
                    catalogLaunch = launch
                    let feed = launch.browser.opening.first?.selection?.feed ?? .photos
                    LibraryIndexLog.event("launch source=\(feed) railMonths=\(launch.browser.opening.count) mode=local")
                }
                if let store = offlineStore(selected) { await readOfflineLaunch(for: selected, from: store) }
                // A manually saved snapshot can predate the first successful index.
                if catalogLaunch == nil, offlineLaunch != nil, let store = indexStore(selected),
                   let authorization = selected.offlineAuthorization, selected.account.apiURL == client.apiURL,
                   let launch = try? await CatalogLaunch(store: store, client: client.accountIsolated(userID: authorization.uuidString),
                                                        account: selected.id, maps: maps(for: authorization), snapshotOnly: true),
                   !Task.isCancelled, currentAccountID == selected.id, case .launching = phase {
                    catalogLaunch = launch
                }
            }
            let user: User?
            do {
                let identity = try await client.currentUser()
                if let selected, identity.id != selected.userID { throw ImmichError.unauthorized(nil) }
                LaunchTrace.mark("identity-verified")
                user = identity
            }
            catch ImmichError.unauthorized {
                cacheTask.cancel()
                clearLaunch()
                currentAccountID = nil
                phase = .signedOut
                if let selected {
                    await retireOffline(for: selected)
                    try LockedFolderTouchID.forget(server: selected.account.serverURL, userID: selected.userID)
                    try AccountVault.remove(selected.id)
                    try removeSavedCache(selected)
                    // Finder access: the account's location goes too. Its key can't be deleted with a refused login.
                    await FinderAccessModel.shared.accountRemoved(apiURL: selected.account.apiURL, userID: selected.userID, client: nil)
                }
                try refreshEntries()
                UserDefaults.standard.set(true, forKey: "accountVaultMigrated")
                return
            } catch {
                if ImmichClient.permitsOffline(error), selected?.offlineAuthorization != nil {
                    await cacheTask.value
                    accountError = catalogLaunch == nil && offlineLaunch == nil ? error.localizedDescription : nil
                    phase = .signedOut
                    return
                }
                cacheTask.cancel()
                clearLaunch()
                if selected?.offlineAuthorization != nil {
                    accountError = error.localizedDescription
                    phase = .signedOut
                    if let selected { await retireOffline(for: selected) }
                    return
                }
                if client.proxy != nil { accountError = error.localizedDescription }
                user = nil
            }
            cacheTask.cancel()
            if let user {
                if selected?.offlineAuthorization == nil || selected?.name != user.name || selected?.email != user.email {
                    try AccountVault.save(account: account, user: user)
                    try refreshEntries()
                }
                currentAccountID = account.apiURL.absoluteString + "|" + user.id
            }
            // Credential identity is stable even before a legacy user's ID is available.
            let cacheID = try user?.id ?? selected?.userID ?? "offline-" + JSONEncoder().encode(account.credential).base64EncodedString()
            start(client: client, user: user, cacheUserID: cacheID)
        } catch {
            clearLaunch()
            accountError = error.localizedDescription
            phase = .signedOut
        }
    }

    func signIn(client: ImmichClient, credential: Credential) async throws {
        guard !switching, restoreTask == nil else { return }
        switching = true
        defer { switching = false }
        let authed = client.with(credential: credential)
        let user = try await authed.currentUser()
        let account = AccountStore.Account(serverURL: authed.serverURL, apiURL: authed.apiURL, credential: credential)
        let id = account.apiURL.absoluteString + "|" + user.id
        let previousEntry = entries.first { $0.id == id }
        let replacingCredential = previousEntry.map { $0.account.credential != credential || $0.account.serverURL != account.serverURL } == true
        let key = ServerProxy.serverKey(account.serverURL)
        let proxyChanged = try AccountVault.proxyProfile(for: key) != authed.proxy.map(AccountVault.ProxyProfile.configured)
        let changedServer = entries.first { $0.id == id }.map { ServerProxy.serverKey($0.account.serverURL) != key } == true
        if proxyChanged || changedServer || authed.proxy != nil {
            try await FinderAccessModel.shared.updateProxyPolicy(account: account, userID: user.id, entries: entries, proxy: authed.proxy) {
                try AccountVault.save(account: account, user: user, proxy: authed.proxy)
                finishCredentialCutover(id: id, replacing: replacingCredential)
                if proxyChanged { ImmichClient.invalidateAccountSessions(serverURL: account.serverURL) }
            }
        } else {
            try AccountVault.save(account: account, user: user)
            finishCredentialCutover(id: id, replacing: replacingCredential)
        }
        try refreshEntries()
        currentAccountID = id
        if let previousEntry, replacingCredential {
            await retireOffline(for: previousEntry)
            do { try removeSavedCache(previousEntry) }
            catch { accountError = error.localizedDescription }
        }
        let changedActiveRoute = proxyChanged && services.map {
            ServerProxy.serverKey($0.client.serverURL) == key
        } == true
        start(client: authed, user: user, cacheUserID: user.id, preservingCache: changedActiveRoute)
    }

    private func finishCredentialCutover(id: String, replacing: Bool) {
        clearLaunch()
        guard replacing, currentAccountID == id, let services else { return }
        endSession(services)
        phase = .signedOut
    }

    func updateProxy(_ proxy: ServerProxy?, for entry: AccountVault.Entry) async throws {
        guard !switching else { return }
        switching = true
        defer { switching = false }
        let account = entry.account
        let key = ServerProxy.serverKey(account.serverURL)
        let proxyChanged = try AccountVault.proxyProfile(for: key) != proxy.map(AccountVault.ProxyProfile.configured)
        let candidate = try AccountVault.client(for: account, proxy: proxy)
        guard try await candidate.currentUser().id == entry.userID else {
            throw ImmichError.http(400, String(localized: "The server answered for a different account."))
        }

        let active = services.flatMap { ServerProxy.serverKey($0.client.serverURL) == key ? $0 : nil }
        let replacement: ImmichClient?
        if let active, let credential = active.client.credential, proxyChanged {
            let activeAccount = AccountStore.Account(serverURL: active.client.serverURL, apiURL: active.client.apiURL, credential: credential)
            replacement = try AccountVault.client(for: activeAccount, proxy: proxy)
        } else { replacement = nil }

        try await FinderAccessModel.shared.updateProxyPolicy(account: account, userID: entry.userID, entries: entries, proxy: proxy) {
            try AccountVault.saveProxy(proxy, for: account.serverURL)
            if proxyChanged { ImmichClient.invalidateAccountSessions(serverURL: account.serverURL) }
            if let active, let replacement {
                start(client: replacement, user: active.user, cacheUserID: active.cacheUserID, preservingCache: true)
            }
        }
    }

    func signOut() async {
        guard !switching, let services else { return }
        switching = true
        defer { switching = false }
        var userIDForFinder: String?
        let retiringEntry = entries.first { $0.id == currentAccountID }
        do {
            // Persist removal first: a vault failure must leave the live login intact. The kept Locked Folder PIN
            // goes before the vault entry, so it can't outlive the account.
            let userID = services.user?.id ?? entries.first { $0.id == currentAccountID }?.userID
            userIDForFinder = userID
            try LockedFolderTouchID.forget(server: services.client.serverURL, userID: userID)
            if let currentAccountID { try AccountVault.remove(currentAccountID) }
            else { _ = try AccountVault.loadEntries() }
            UserDefaults.standard.set(true, forKey: "accountVaultMigrated")
            try refreshEntries()
        } catch { accountError = error.localizedDescription; return }
        guard self.services === services else { return }
        endSession(services)
        phase = .signedOut
        currentAccountID = nil
        if let retiringEntry { await retireOffline(for: retiringEntry) }
        // Finder access: remove the account's location and its server key while the login still works.
        if let userID = services.user?.id ?? userIDForFinder {
            await FinderAccessModel.shared.accountRemoved(apiURL: services.client.apiURL, userID: userID, client: services.client)
            if let error = FinderAccessModel.shared.error { accountError = error }
        }
        if case .accessToken = services.client.credential { try? await services.client.logout() }
        do { try clearCache(services) } catch { accountError = error.localizedDescription }
    }

    func switchAccount(_ entry: AccountVault.Entry) async throws {
        guard !switching, restoreTask == nil, currentAccountID != entry.id else { return }
        switching = true
        defer { switching = false }
        let previous = services
        let account = entry.account
        let client = try AccountVault.client(for: account)
        let user: User
        do {
            user = try await client.currentUser()
            guard user.id == entry.userID else { throw ImmichError.unauthorized(nil) }
        } catch ImmichError.unauthorized {
            await retireOffline(for: entry)
            throw ImmichError.unauthorized(nil)
        }
        guard services === previous else { return }
        try AccountVault.save(account: account, user: user)
        try refreshEntries()
        currentAccountID = entry.id
        start(client: client, user: user, cacheUserID: user.id)
    }

    func removeAccount(_ entry: AccountVault.Entry) throws {
        guard !switching else { return }
        let cleanupClient = try? AccountVault.client(for: entry.account)
        try LockedFolderTouchID.forget(server: entry.account.serverURL, userID: entry.userID)
        try AccountVault.remove(entry.id)
        try refreshEntries()
        // Finder access: the account's location and its server key go too.
        Task { await FinderAccessModel.shared.accountRemoved(apiURL: entry.account.apiURL, userID: entry.userID, client: cleanupClient) }
        if currentAccountID == entry.id {
            clearLaunch()
            let old = services
            if let old { endSession(old) }
            phase = .signedOut
            currentAccountID = nil
            if let old { try clearCache(old) }
        }
        Task { await retireOffline(for: entry) }
        try removeSavedCache(entry)
    }

    private func endSession(_ services: AccountServices, clearingCache: Bool = true) {
        services.mediaSync?.stop()
        services.libraryIndex?.stop()
        services.photon.retire()
        services.bootstrapTask?.cancel()
        services.versionTask?.cancel()
        services.notificationTask?.cancel()
        services.upload.cancelAll()
        services.offline?.cancel()
        services.maps?.cancel()
        for window in services.windows.allObjects { window.endSession() }
        if clearingCache { services.pipeline.removeAll() }
        MacIntegrationRouter.shared.destination = nil
    }

    private func removeSavedCache(_ entry: AccountVault.Entry) throws {
        if let authorization = entry.offlineAuthorization {
            try ImmichClient.removeAccountCache(apiURL: entry.account.apiURL, userID: authorization.uuidString)
        }
        try ImmichClient.removeAccountCache(apiURL: entry.account.apiURL, userID: entry.userID)
        let fallback = try JSONEncoder().encode(entry.account.credential).base64EncodedString()
        try ImmichClient.removeAccountCache(apiURL: entry.account.apiURL, userID: "offline-" + fallback)
    }

    private func clearCache(_ services: AccountServices) throws {
        try ImmichClient.removeAccountCache(apiURL: services.client.apiURL, userID: services.transportCacheID)
        if let credential = services.client.credential {
            let fallback = try JSONEncoder().encode(credential).base64EncodedString()
            try ImmichClient.removeAccountCache(apiURL: services.client.apiURL, userID: "offline-" + fallback)
        }
        try ImmichClient.removeAccountCache(apiURL: services.client.apiURL, userID: services.cacheUserID)
        if let id = services.user?.id, id != services.cacheUserID {
            try ImmichClient.removeAccountCache(apiURL: services.client.apiURL, userID: id)
        }
    }

    private func start(client: ImmichClient, user: User?, cacheUserID: String, preservingCache: Bool = false) {
        let local = catalogLaunch
        clearLaunch()
        accountError = nil
        let entry = entries.first { $0.id == currentAccountID }
        let transportCacheID = entry?.offlineAuthorization?.uuidString ?? cacheUserID
        let isolated = client.accountIsolated(userID: transportCacheID)
        var libraryIndex: LibraryIndex?
        if let entry, let user, !user.id.isEmpty, user.id == entry.userID,
           entry.account.apiURL == isolated.apiURL, let store = indexStore(entry) {
            libraryIndex = LibraryIndex(store: store, client: isolated, owner: user.id)
        }
        LibraryIndexLog.event("session binding=\(libraryIndex == nil ? "unavailable" : "verified")", issue: libraryIndex == nil)
        let services = AccountServices(client: isolated, user: user, cacheUserID: cacheUserID,
                                       transportCacheID: transportCacheID, offline: offlineStore(entry).map(OfflineLibrary.init),
                                       libraryIndex: libraryIndex)
        if libraryIndex != nil, let id = entry?.offlineAuthorization { services.maps = maps(for: id) }
        if let local { services.resumeCatalog(local.browser) }
        let legacyCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ImageCache", isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: legacyCache.path) { try FileManager.default.removeItem(at: legacyCache) }
        } catch { accountError = error.localizedDescription }
        services.onUnauthorized = { [weak self, weak services] in
            Task {
                guard let self, self.services === services else { return }
                await self.signOut()
            }
        }
        services.onUserLoaded = { [weak self, weak services] user in
            guard let self, self.services === services, !self.switching, let credential = client.credential else { return }
            do {
                try AccountVault.save(account: .init(serverURL: client.serverURL, apiURL: client.apiURL, credential: credential), user: user)
                try self.refreshEntries()
                self.currentAccountID = client.apiURL.absoluteString + "|" + user.id
            } catch { self.accountError = error.localizedDescription }
        }
        if let previous = self.services { endSession(previous, clearingCache: !preservingCache) }
        phase = .signedIn(services)
        services.mediaSync?.start(services)
        LaunchTrace.mark("session")
        services.bootstrapTask = Task { await services.bootstrap() }
        FinderAccessModel.shared.start() // Finder access: keeps enabled locations current while the app runs.
    }
}

/// Everything that belongs to one signed-in server/user.
/// A catalog window can read owned media only for the lifetime of its launch lease.
@MainActor final class CatalogMedia {
    let launch: AppModel.CatalogLaunch
    private var snapshot: OfflinePhotoStore.Snapshot?
    private var files: [String: OfflinePhoto] = [:]

    let savedOnly: Bool

    init(_ launch: AppModel.CatalogLaunch, savedOnly: Bool) {
        self.launch = launch
        self.savedOnly = savedOnly || launch.snapshotOnly
    }

    func savedItems(for source: GridSource, options: GridArrangement) -> [AssetItem]? {
        guard launch.lease.valid, source == .library || source == .videos || source == .favorites else { return nil }
        return files.values.filter { row in
            if (source == .favorites || options.show == .favorites) && !row.isFavorite { return false }
            if source == .videos { return row.isVideo }
            return options.mediaType == .all || row.isVideo == (options.mediaType == .videos)
        }.sorted { a, b in
            let lhs = (a.date ?? .distantPast, a.id), rhs = (b.date ?? .distantPast, b.id)
            return options.order == .oldestFirst ? lhs < rhs : lhs > rhs
        }.map(AssetItem.init(saved:))
    }

    func attach(_ saved: OfflineLaunch?) async {
        snapshot = nil
        files = [:]
        guard let saved else { return }
        var rows = saved.initialPage
        while rows.count < saved.snapshot.count, launch.lease.valid, !Task.isCancelled {
            guard let next = try? await saved.store.page(saved.snapshot, from: rows.count), !next.isEmpty else { break }
            rows += next
        }
        guard launch.lease.valid, !Task.isCancelled else { return }
        snapshot = saved.snapshot
        files = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func detail(_ id: String) async -> AssetResponse? {
        guard !savedOnly, let detail = await launch.browser.read(IndexedDetail.self, .detail, key: id),
              detail.row.id == id, let rows = try? await launch.store.members([id], lease: launch.lease),
              rows.first?.owner == detail.row.owner, launch.lease.valid, !Task.isCancelled else { return nil }
        return detail.asset
    }

    func saved(_ id: String) -> URL? { snapshot?.file(files[id]?.previewName ?? files[id]?.imageName) }
    func playback(_ id: String) -> URL? { snapshot?.file(files[id]?.playbackName) }

    func thumbnail(_ id: String, person: Bool) async -> CGImage? {
        let file = person ? nil : snapshot?.file(files[id]?.imageName ?? files[id]?.previewName)
        let image = await launch.artwork(id, preview: false, person: person, saved: file)
        return launch.lease.valid && !Task.isCancelled ? image : nil
    }
}

@MainActor @Observable
final class AccountServices {
    let catalog: CatalogMedia?
    var catalogReader: (any LibraryCatalogReader)? {
        if let catalog { return catalog.launch.browser }
        return libraryIndex
    }

    /// No credential, HTTP origin, registered transports, sync worker or live account
    /// identity. Even a missed service call fails before its URLSession work runs.
    convenience init(catalog launch: AppModel.CatalogLaunch, savedOnly: Bool = false) {
        let origin = URL(string: "mimich-local://catalog/")!
        let scope = ImmichSessionScope()
        scope.invalidate()
        let client = ImmichClient(serverURL: origin, apiURL: origin, credential: nil,
                                  session: URLSession(configuration: .ephemeral), sessionScope: scope)
        self.init(client: client, user: nil, cacheUserID: UUID().uuidString, catalog: CatalogMedia(launch, savedOnly: savedOnly))
        openingBrowsing = launch.browser.options
        maps = launch.maps
        let cards = launch.browser.categories
        features.facialRecognition = cards.contains(.people)
        features.trash = false
        features.map = cards.contains(.places)
        exploreTagsEnabled = cards.contains(.tags)
        explorePreferences = ExplorePreferences(memories: .init(enabled: cards.contains(.memories)),
                                                tags: .init(enabled: exploreTagsEnabled),
                                                folders: .init(enabled: cards.contains(.folders)))
    }
    private(set) var openingPage: SidebarItem?
    fileprivate var openingBrowsing: WindowBrowsing?

    func resumeCatalog(_ browser: CatalogBrowser) {
        guard browser.store === libraryIndex?.store else { return }
        openingPage = browser.page
        openingBrowsing = browser.options
    }

    let client: ImmichClient
    let sharing: SharingModel // Sharing
    let upload: UploadQueue // Upload
    let metadata = MetadataSharedState()
    let pipeline: ImagePipeline
    let mediaSync: ManagedMediaSync?
    private(set) var user: User?
    private(set) var features = ServerFeatures()
    private(set) var version: ServerVersion?
    private(set) var albums: [Album] = []
    private(set) var hasLiveAlbums = false
    private(set) var albumsLoadError: String?
    private(set) var preferences: AccountPreferences? // Account: loaded preferences for feature consumers.
    var explorePreferences: ExplorePreferences?
    var exploreTags: [ExploreTag] = []
    var exploreTagsEnabled = false
    @ObservationIgnored private(set) var exploreTagsLoaded = false
    @ObservationIgnored private var exploreTagsTask: Task<Void, Never>?
    @ObservationIgnored private var mapStyles: ExploreMapStyles?
    @ObservationIgnored private var mapStylesTask: Task<ExploreMapStyles, Error>?

    func exploreMapStyles() async throws -> ExploreMapStyles {
        if let mapStyles { return mapStyles }
        if let mapStylesTask { return try await mapStylesTask.value }
        let task = Task { try await client.exploreMapStyles() }
        mapStylesTask = task
        defer { mapStylesTask = nil }
        let styles = try await task.value
        mapStyles = styles
        return styles
    }

    func loadExploreTags(refresh: Bool = false) async {
        if let catalog {
            guard exploreTagsEnabled else { return }
            exploreTags = await catalog.launch.browser.read([ExploreTag].self, .tags) ?? []
            exploreTagsLoaded = true
            return
        }
        if let task = exploreTagsTask { await task.value; if !refresh { return } }
        guard refresh || !exploreTagsLoaded else { return }
        let task = Task {
            let ticket = libraryIndex?.lease
            do {
                explorePreferences = try await client.explorePreferences()
                exploreTagsEnabled = explorePreferences?.tags?.enabled == true
                if exploreTagsEnabled, exploreTags.isEmpty, let libraryIndex,
                   let local = await libraryIndex.read([ExploreTag].self, .tags) { exploreTags = local }
                exploreTags = exploreTagsEnabled ? try await client.exploreTags().sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending } : []
                if let ticket, let libraryIndex {
                    await libraryIndex.write(exploreTags, .tags, lease: ticket)
                    LibraryIndexLog.event("collections tagsFetched=\(exploreTags.count)")
                }
                exploreTagsLoaded = true
            } catch {
                exploreTagsLoaded = false
                handle(error)
            }
        }
        exploreTagsTask = task
        await task.value
        exploreTagsTask = nil
    }

    let cacheUserID: String
    let transportCacheID: String
    let offline: OfflineLibrary?
    fileprivate(set) var maps: OfflineMaps?
    let libraryIndex: LibraryIndex?
    private(set) var photon: PhotonPlaceLookup
    @ObservationIgnored var onUserLoaded: (User) -> Void = { _ in }
    @ObservationIgnored var onUnauthorized: () -> Void = {}
    @ObservationIgnored let windows = NSHashTable<LibrarySession>.weakObjects()

    init(client: ImmichClient, user: User?, cacheUserID: String, transportCacheID: String? = nil,
         offline: OfflineLibrary? = nil, photon: PhotonPlaceLookup? = nil, libraryIndex: LibraryIndex? = nil,
         catalog: CatalogMedia? = nil) {
        self.catalog = catalog
        self.libraryIndex = libraryIndex
        self.cacheUserID = cacheUserID
        self.transportCacheID = transportCacheID ?? cacheUserID
        self.offline = offline
        self.photon = photon ?? PhotonPlaceLookup(client: client, identity: user?.id ?? cacheUserID)
        self.client = client
        self.sharing = SharingModel(client: client)
        let media = libraryIndex.map { ManagedMediaSync(store: $0.store, client: client) }
        mediaSync = media
        if let catalog {
            self.pipeline = ImagePipeline(client: client, localArtwork: { id, person in
                await catalog.thumbnail(id, person: person)
            })
        } else {
            self.pipeline = ImagePipeline(client: client, managedThumbnail: { [weak media] id in await media?.localThumbnail(id) })
        }
        self.upload = UploadQueue(client: client)
        self.upload.onFinished = { [weak self] in // Upload
            self?.invalidateGrids()
            Task { await self?.reloadAlbums() }
        }
        self.upload.onError = { [weak self] in self?.handle($0) } // Upload
        self.user = user
        self.photon.resultCache = libraryIndex
        sharing.data.onReload = { [weak sharing, weak libraryIndex] in
            guard let sharing, let libraryIndex else { return }
            let ticket = libraryIndex.lease
            let request = sharing.data.request
            if sharing.data.partnersLoadError == nil {
                await libraryIndex.write(sharing.summaries(.partners), .partners, lease: ticket)
            }
            if request == sharing.data.request, sharing.linksLoadError == nil || !sharing.linksAvailable {
                await libraryIndex.write(sharing.summaries(.sharedLinks), .sharedLinks, lease: ticket)
            }
        }
    }

    func invalidateOfflineForMutation(ids: Set<String>, changesVisibility: Bool = true, _ operation: () async throws -> Void) async throws {
        try await libraryIndex?.beforeMutation(ids)
        do {
            if let offline { try await offline.invalidateForMutation(operation) }
            else { try await operation() }
            pipeline.evict(ids: Array(ids))
            do { try await libraryIndex?.store.invalidateMedia(ids, remove: changesVisibility) }
            catch { LibraryIndexLog.event("media invalidation=failed", issue: true) }
            libraryIndex?.afterMutation()
        } catch {
            libraryIndex?.afterMutation()
            // A failed response does not establish whether the server applied the visibility change.
            if libraryIndex != nil, changesVisibility {
                for window in windows.allObjects { window.removeFromGrids(ids) }
                invalidateGrids()
            }
            throw error
        }
    }

    @ObservationIgnored var bootstrapTask: Task<Void, Never>?
    @ObservationIgnored fileprivate var versionTask: Task<ServerVersion?, Never>?

    func resolveVersion() async {
        guard version == nil else { return }
        let task = versionTask ?? Task { [client] in try? await client.serverVersion() }
        versionTask = task
        let result = await task.value
        guard versionTask == task, !task.isCancelled else { return }
        versionTask = nil
        version = result
        LaunchTrace.mark("version-response")
    }
    var notifications: [AccountNotification] = []
    var notificationsAvailable = true
    var notificationError: String?
    @ObservationIgnored var notificationTask: Task<Void, Never>?
    func reloadNotifications() async throws {
        notifications = try await client.accountNotifications().sorted { $0.createdAt > $1.createdAt }
    }
    func startNotifications() {
        notificationTask = Task { [weak self] in
            var delay = 60
            while !Task.isCancelled {
                guard self != nil else { return }
                do {
                    try await self?.reloadNotifications()
                    self?.notificationError = nil
                    delay = 60
                } catch is CancellationError { return }
                catch ImmichError.http(404, _), ImmichError.http(403, _) { self?.notificationsAvailable = false; return }
                catch {
                    self?.notificationError = error.localizedDescription
                    self?.handle(error)
                    delay = min(delay * 2, 900)
                }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }

    func bootstrap() async {
        startNotifications()
        async let offlineMembership: Void = offline?.revalidateMembership(client: client, handle: handle) ?? ()
        async let features = try? client.serverFeatures()
        await resolveVersion()
        self.features = await features ?? ServerFeatures()
        guard !Task.isCancelled else { return }
        if self.user == nil, let user = try? await client.currentUser(), !Task.isCancelled {
            if cacheUserID != user.id {
                photon.retire()
                photon = PhotonPlaceLookup(client: client, identity: user.id)
            }
            self.user = user
            onUserLoaded(user)
        }
        guard !Task.isCancelled else { return }
        Task { [weak self] in await self?.loadProfilePicture() }
        preferences = try? await client.accountPreferences()
        await reloadAlbums()
        await sharing.reload() // Sharing
        await loadExploreTags()
        await offlineMembership
    }

    /// Preference reads and saves run one after another, so the server ends with the last change and reopening
    /// Settings never reads it before an earlier save has landed.
    @ObservationIgnored private var preferencesQueue: Task<Void, Never>?
    /// Why the last preferences save failed, kept until Settings shows it (a save made as Settings closed).
    var preferencesSaveError: String?

    func queuePreferences<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = preferencesQueue
        let task = Task { await previous?.value; return try await work() }
        preferencesQueue = Task { _ = await task.result }
        return try await task.value
    }

    var preferencesRevision = 0
    func setPreferences(_ value: AccountPreferences) {
        preferences = value
        preferencesRevision += 1
        Task { await loadExploreTags(refresh: true); await sharing.reload() }
    }

    func refreshAccountUser() async throws {
        let refreshed = try await client.currentUser()
        if let user, user.id != refreshed.id {
            mediaSync?.stop()
            libraryIndex?.stop()
            onUnauthorized()
            throw ImmichError.unauthorized(nil)
        }
        user = refreshed
        await loadProfilePicture()
    }

    /// Account: the signed-in user's picture, shown in the sidebar and in Settings.
    private(set) var profilePicture: NSImage?
    func loadProfilePicture() async {
        guard let user, let path = user.profileImagePath, !path.isEmpty else { profilePicture = nil; return }
        let picture: NSImage?
        do {
            var request = try client.request("users/\(user.id)/profile-image")
            request.cachePolicy = .reloadIgnoringLocalCacheData
            picture = NSImage(data: try await client.data(for: request))
        } catch { picture = nil }
        // An older load finishing late must not bring back a replaced or removed picture.
        if self.user?.profileImagePath == path { profilePicture = picture }
    }

    var requiresPasswordChange: Bool {
        guard case .accessToken = client.credential else { return false }
        return user?.requiresPasswordChange(passwordLoginEnabled: features.passwordLogin) == true
    }

    /// The offline directory contains only private albums from this account.
    /// A live directory can also include shared entries and must prove ownership.
    func privateCatalogAlbum(_ id: String) -> Album? {
        if let catalog {
            return catalog.launch.lease.valid ? albums.first { $0.id == id } : nil
        }
        guard let libraryIndex, libraryIndex.lease.valid,
              let album = albums.first(where: { $0.id == id }), !album.shared,
              !hasLiveAlbums || (album.albumOwner?.id ?? album.ownerId) == libraryIndex.owner else { return nil }
        return album
    }

    // Only defer automatic refreshes that already have something to display.
    var deferringCatalogRefresh: Bool {
        catalog != nil || (libraryIndex != nil && pipeline.deferringThumbnails)
    }

    @discardableResult
    func catalogRefreshFailed(_ error: Error) -> Bool {
        guard libraryIndex != nil, !Task.isCancelled, ImmichClient.permitsOffline(error) else { return false }
        pipeline.deferThumbnails()
        LibraryIndexLog.event("refresh connection=unavailable retrySeconds=15")
        return true
    }

    func catalogRefreshSucceeded() {
        mediaSync?.connectionRestored()
        guard pipeline.resumeThumbnails() else { return }
        LibraryIndexLog.event("refresh connection=restored")
    }

    func reloadAlbums(automatic: Bool = false) async {
        if let catalog {
            let browser = catalog.launch.browser
            await browser.load(.albums)
            guard browser.lease.valid, !Task.isCancelled else { return }
            albums = (browser.directories[.albums] ?? []).compactMap { entry in
                var album = entry.album
                album?.albumThumbnailAssetId = entry.cover
                return album
            }
            return
        }
        let ticket = libraryIndex?.lease
        if !hasLiveAlbums, albums.isEmpty, let libraryIndex, let local = await libraryIndex.read([IndexedAlbum].self, .albums),
           !hasLiveAlbums, albums.isEmpty { albums = local.map(\.album) }
        if automatic, !albums.isEmpty, deferringCatalogRefresh {
            LibraryIndexLog.event("refresh source=albums deferred=true")
            return
        }
        do {
            let fresh = try await client.albumCollections(legacy: (version?.major ?? 3) < 3).sorted { // Albums
                ($0.lastModifiedAssetTimestamp ?? "") > ($1.lastModifiedAssetTimestamp ?? "")
            }
            try Task.checkCancellation()
            catalogRefreshSucceeded()
            albums = fresh
            hasLiveAlbums = true
            albumsLoadError = nil
            if let ticket, let owner = user?.id {
                let local = fresh.compactMap { IndexedAlbum($0, owner: owner) }
                let shared = fresh.filter(\.shared).map { IndexedShare(id: $0.id, title: $0.albumName) }
                await libraryIndex?.write(shared, .sharedAlbums, lease: ticket)
                await libraryIndex?.write(local, .albums, lease: ticket)
            }
        } catch {
            guard !Task.isCancelled else { return }
            catalogRefreshFailed(error)
            albumsLoadError = error.localizedDescription
            handle(error)
        }
    }

    func clearCachedDetails() async throws {
        guard let libraryIndex else { return }
        photon.invalidateRequests()
        try await libraryIndex.clearCachedDetails()
    }

    func invalidateGrids() {
        libraryIndex?.invalidate()
        for window in windows.allObjects { window.invalidateMacWindowGrids() }
        FinderAccessModel.shared.signalSoon() // Finder access
    }

    var hiddenAssetIDs: Set<String> = []

    func removeFromGrids(_ ids: Set<String>) {
        hiddenAssetIDs.formUnion(ids)
        for window in windows.allObjects { window.removeFromGrids(ids) }
        FinderAccessModel.shared.signalSoon() // Finder access
    }

    func handle(_ error: Error) {
        if case ImmichError.unauthorized = error { onUnauthorized() }
    }
}

@MainActor protocol WindowPictureInPicture: AnyObject {
    var assetID: String { get }
    var restoring: Bool { get }
    func viewerDidAppear()
    func stopPictureInPicture()
}

/// Navigation, selection and presentations belong to one window.
@MainActor @Observable
final class LibrarySession {
    let services: AccountServices
    var widgetMemoryID: String?
    let browsing: WindowBrowsing
    var libraryWorkflows: [ImmichWorkflowSummary]?
    /// Set for the session that shows an unlocked Locked Folder inside a window.
    let lockedFolder: LockedFolderMedia?
    @ObservationIgnored var lockFolder: () -> Void = {}
    @ObservationIgnored var closeViewer: () -> Void = {}
    /// The main library window for this browsing session.
    @ObservationIgnored weak var macWindow: NSWindow?
    @ObservationIgnored var pictureInPicture: (any WindowPictureInPicture)?
    func endSession() {
        pictureInPicture?.stopPictureInPicture()
        lockFolder()
        closeViewer()
        for model in gridModels.values { model.cancelLoading() }
        lockFolder = {}
        closeViewer = {}
    }
    let albumActions = AlbumsActions()
    let metadata: MetadataState
    let sharing: SharingModel
    @ObservationIgnored private var gridModels: [GridSource: AssetGridModel] = [:]
    var client: ImmichClient { lockedFolder?.client ?? services.client }
    var pipeline: ImagePipeline { lockedFolder?.pipeline ?? services.pipeline }
    var upload: UploadQueue { services.upload }
    var user: User? { services.user }
    var features: ServerFeatures { services.features }
    var version: ServerVersion? { services.version }
    var albums: [Album] { services.albums }
    var preferences: AccountPreferences? { services.preferences }
    var preferencesRevision: Int { services.preferencesRevision }
    var exploreTags: [ExploreTag] { services.exploreTags }
    var exploreTagsEnabled: Bool { services.exploreTagsEnabled }
    var cacheUserID: String { services.cacheUserID }
    init(services: AccountServices, lockedFolder: LockedFolderMedia? = nil) {
        self.services = services
        if lockedFolder == nil, let opening = services.openingBrowsing {
            browsing = opening
            services.openingBrowsing = nil
        } else {
            browsing = WindowBrowsing(account: services.client.apiURL.absoluteString + "|" + services.cacheUserID)
        }
        self.lockedFolder = lockedFolder
        metadata = MetadataState(shared: services.metadata)
        sharing = SharingModel(client: services.client, data: services.sharing.data)
        services.windows.add(self)
    }
    func reloadAlbums() async { await services.reloadAlbums() }
    func loadExploreTags(refresh: Bool = false) async { await services.loadExploreTags(refresh: refresh) }

    func timelineMemoryReport() -> MemoryOwnershipReport? {
        #if DEBUG
        let photos = gridModels[.library]?.retention ?? .init()
        let videos = gridModels[.videos]?.retention ?? .init()
        var other = AssetGridModel.Retention()
        var otherModels = 0
        for (source, model) in gridModels where source != .library && source != .videos {
            other.add(model.retention)
            otherModels += 1
        }
        return MemoryOwnershipReport(
            timeline: "\(pipeline.displayCacheReport()) \(photos.report("photos")) \(videos.report("videos"))",
            media: "\(pipeline.legacyMemoryReport()) \(ThumbHash.memoryReport()) \(client.transportMemoryReport())",
            models: "librarySessions=\(services.windows.count) cachedGridModels=\(gridModels.count) otherCachedGridModels=\(otherModels) cachedAlbumDetails=\(albumActions.details.count) \(other.report("otherGrids")) \(mapMemoryReport()) uploadItems=\(upload.items.count) unfinishedUploads=\(upload.items.count - upload.completed) offlineRefreshActive=\(services.offline?.progress != nil)"
        )
        #else
        return nil
        #endif
    }

    func discardGrid(_ source: GridSource) {
        gridModels.removeValue(forKey: source)?.cancelLoading()
        browsing.discard(source)
    }

    func endSelection() {
        for model in gridModels.values where !model.selection.isEmpty || model.selectedMemoryID != nil || model.infoAnchor != nil {
            model.endSelection()
        }
    }

    func restartSearch(_ query: SearchQuery) {
        gridModels[.filteredSearch(query)]?.restartBrowsing()
    }

    func cachedSearch(_ query: SearchQuery) -> AssetGridModel? {
        gridModels[.filteredSearch(query)]
    }

    /// Grid models are cached per source so switching sidebar items keeps loaded data.
    func gridModel(for source: GridSource) -> AssetGridModel {
        if let model = gridModels[source] { return model }
        let previousSearch = gridModels.first { key, _ in
            if case .filteredSearch = key { return true }; return false
        }?.value
        // Only retain the current search, including its loaded pages.
        switch source {
        case .search, .filteredSearch:
            gridModels = gridModels.filter { key, model in
                switch key {
                case .search, .filteredSearch: model.cancelLoading(); return false
                default: return true
                }
            }
        default: break
        }
        let model = AssetGridModel(source: source, session: self, reusing: previousSearch)
        gridModels[source] = model
        return model
    }

    func prepareSearch(_ query: SearchQuery) async -> AssetGridModel? {
        let source = GridSource.filteredSearch(query)
        if let existing = gridModels[source] {
            await existing.loadIfNeeded()
            return Task.isCancelled ? nil : existing
        }
        let previous = gridModels.first { key, _ in
            if case .filteredSearch = key { return true }
            return false
        }?.value
        let candidate = AssetGridModel(source: source, session: self, reusing: previous)
        await withTaskCancellationHandler {
            await candidate.loadIfNeeded()
        } onCancel: {
            Task { @MainActor in candidate.cancelLoading() }
        }
        guard !Task.isCancelled else { return nil }
        gridModels = gridModels.filter { key, model in
            switch key {
            case .search, .filteredSearch: model.cancelLoading(); return false
            default: return true
            }
        }
        gridModels[source] = candidate
        return candidate
    }

    func invalidateAlbumGrid(_ id: String) {
        FinderAccessModel.shared.signalSoon() // Finder access
        for window in services.windows.allObjects {
            window.gridModels[.album(id)]?.markStale()
            window.albumActions.revisions[id, default: 0] += 1
        }
    }

    func discardAlbumGrid(_ id: String) {
        gridModels.removeValue(forKey: .album(id))
        albumActions.details.removeValue(forKey: id)
    }

    var macGridRevision = 0

    /// Reuse the grid's live refresh and scroll restoration without invalidating the index again.
    func invalidateTimelines() {
        gridModels[.library]?.markStale()
        gridModels[.videos]?.markStale()
        macGridRevision += 1
    }

    func invalidateMacWindowGrids() {
        for model in gridModels.values { model.markStale() }
        macGridRevision += 1
    }

    /// Mutations affect cached grids in every window for this account.
    func invalidateGrids(except keep: AssetGridModel? = nil) {
        services.libraryIndex?.invalidate()
        for model in gridModels.values where model !== keep { model.markStale() }
        macGridRevision += 1
        for window in services.windows.allObjects where window !== self { window.invalidateMacWindowGrids() }
        FinderAccessModel.shared.signalSoon() // Finder access
    }

    func setLocationInGrids(_ ids: [String], latitude: Double, longitude: Double) {
        for window in services.windows.allObjects {
            for model in window.gridModels.values { model.setLocation(ids, latitude: latitude, longitude: longitude) }
        }
    }

    // Explore
    func exploreRemoveFromGrids(_ ids: Set<String>) {
        services.removeFromGrids(ids)
    }

    func removeFromGrids(_ ids: Set<String>) {
        if let pictureInPicture, ids.contains(pictureInPicture.assetID) { pictureInPicture.stopPictureInPicture() }
        if let snapshot = metadata.viewerSnapshot, ids.contains(snapshot.id) { metadata.viewerSnapshot = nil }
        for model in gridModels.values {
            // Items moved into the Locked Folder from elsewhere belong in this grid.
            if model.source == .locked { model.markStale(); continue }
            if let id = model.viewerID, ids.contains(id) { closeViewer() }
            model.exploreRemove(ids)
        }
    }

    func handle(_ error: Error) {
        // An expired unlock fails Locked Folder requests; that locks the folder, it doesn't sign out.
        if let lockedFolder { if !error.isCancellation { lockedFolder.requestFailed() }; return }
        services.handle(error)
    }
}
