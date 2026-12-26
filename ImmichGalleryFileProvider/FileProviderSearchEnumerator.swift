import FileProvider
import Foundation
import Synchronization

@available(macOS 26, *)
extension FileProviderExtension: NSFileProviderSearching {
    func searchEnumerator(for request: NSFileProviderStringSearchRequest) -> NSFileProviderSearchEnumerator {
        let id = domainID
        let route = FinderAccess.proxyRoute(for: id)
        return FileProviderSearchEnumerator(query: request.query, desired: request.desiredNumberOfResults,
                                            registry: searches, consent: {
            guard !route.isPaused, FinderAccess.proxyRoute(for: id) == route else { return nil }
            return FinderAccess.loadConfiguration(id)?.searchConsent(for: id)
        }, remote: { [weak self] in
            guard let remote = try self?.engine().remote as? ImmichProviderRemote,
                  FinderAccess.domainIdentifier(apiURL: remote.client.apiURL, userID: remote.userID) == id else {
                throw ProviderFailure.notAuthenticated
            }
            return remote
        })
    }
}

/// One registry per extension instance. Revoking consent must not cancel unrelated uploads or downloads.
final class ProviderSearchRegistry: Sendable {
    private let entries = Mutex<[UUID: @Sendable () -> Void]>([:])

    func register(_ id: UUID, cancel: @escaping @Sendable () -> Void) {
        entries.withLock { $0[id] = cancel }
    }

    func remove(_ id: UUID) { entries.withLock { $0[id] = nil } }

    func cancelAll() {
        let cancellations = entries.withLock { entries in
            defer { entries.removeAll() }
            return Array(entries.values)
        }
        for cancel in cancellations { cancel() }
    }
}

@available(macOS 26, *)
final class FileProviderSearchEnumerator: NSObject, NSFileProviderSearchEnumerator, @unchecked Sendable {
    private struct State {
        var search: ProviderSearch?
        var next: Data?
        var task: Task<Void, Never>?
        var invalidated = false
    }

    private let id = UUID()
    private let registry: ProviderSearchRegistry
    private let check: @Sendable () throws -> Void
    private let remote: @Sendable () throws -> ImmichProviderRemote
    private let state: Mutex<State>

    init(query: String, desired: Int, registry: ProviderSearchRegistry, consent: @escaping @Sendable () -> UUID?,
         remote: @escaping @Sendable () throws -> ImmichProviderRemote) {
        self.registry = registry
        self.remote = remote
        let grant = consent()
        check = {
            try Task.checkCancellation()
            guard let grant, consent() == grant else { throw CancellationError() }
        }
        state = Mutex(State(search: grant == nil ? nil : ProviderSearch(query: query, desired: desired)))
        super.init()
        registry.register(id) { [weak self] in self?.invalidate() }
    }

    deinit { registry.remove(id) }

    func invalidate() {
        let task = state.withLock { state in
            defer { state = State(invalidated: true) }
            return state.task
        }
        task?.cancel()
    }

    func enumerateSearchResults(for observer: NSFileProviderSearchEnumerationObserver, startingAt page: NSFileProviderPage?) {
        let observer = Unchecked(observer)
        let token = page?.rawValue
        let failure = state.withLock { state -> ProviderFailure? in
            guard !state.invalidated else { return .cancelled }
            guard state.task == nil, state.next == token else { return .pageExpired }
            let search = state.search
            state.search = nil
            state.task = Task { [self] in await enumerate(search, for: observer.value) }
            return nil
        }
        if let failure { observer.value.finishEnumeratingWithError(FileProviderErrors.nsError(failure)) }
    }

    private func enumerate(_ current: ProviderSearch?, for observer: NSFileProviderSearchEnumerationObserver) async {
        do {
            guard var search = current, observer.maximumNumberOfResultsPerPage > 0 else {
                invalidate()
                observer.finishEnumerating(upTo: nil)
                return
            }
            try check()
            try await search.loadIfNeeded(from: remote(), check: check)
            try check()
            // The SDK terminates the extension if even one result exceeds this observer's limit.
            let limit = observer.maximumNumberOfResultsPerPage
            let results = search.take(limit).map(FileProviderItem.init)
            try check()
            if !results.isEmpty { observer.didEnumerate(results) }
            try check()
            // Only an opaque, single-use token goes to macOS. No search terms or server cursors in page data.
            let next = limit > 0 && search.hasMore ? Data(UUID().uuidString.utf8) : nil
            try state.withLock { state in
                guard !state.invalidated else { throw CancellationError() }
                state = State(search: next == nil ? nil : search, next: next, invalidated: next == nil)
            }
            observer.finishEnumerating(upTo: next.map { NSFileProviderPage($0) })
        } catch {
            invalidate()
            observer.finishEnumeratingWithError(FileProviderErrors.nsError(error))
        }
    }
}

@available(macOS 26, *)
extension FileProviderItem: NSFileProviderSearchResult {}
