import Foundation
import Observation

/// Extra state for a memory in the inline viewer. The grid owns the current asset and selection.
@MainActor @Observable
final class MemoryPlayback {
    enum Status { case playing, paused, finished }

    private(set) var memory: ExploreMemory
    let duration: Int
    var status = Status.playing
    private(set) var replay = 0
    private(set) var editing = false
    private let changed: (ExploreMemory) -> Void

    init(memory: ExploreMemory, duration: Int, changed: @escaping (ExploreMemory) -> Void) {
        self.memory = memory
        self.duration = max(1, duration)
        self.changed = changed
    }

    func toggle(in model: AssetGridModel) {
        switch status {
        case .playing: status = .paused
        case .paused: status = .playing
        case .finished:
            guard let first = memory.assets.first else { return }
            replay += 1
            model.open(first.id)
            status = .playing
        }
    }

    func advance(from id: String, in model: AssetGridModel) {
        guard status == .playing, !editing, model.viewerID == id, let position = model.position(of: id) else { return }
        let next = position.item + 1
        if memory.assets.indices.contains(next) {
            model.open(memory.assets[next].id)
        } else {
            status = .finished
        }
    }

    func remove(_ ids: Set<String>) {
        memory.assets.removeAll { ids.contains($0.id) }
        changed(memory)
    }

    func setFavorite(_ ids: Set<String>, _ value: Bool) {
        for index in memory.assets.indices where ids.contains(memory.assets[index].id) {
            memory.assets[index].isFavorite = value
        }
        changed(memory)
    }

    func toggleSaved(in model: AssetGridModel) async {
        guard let saved = memory.isSaved, let session = model.session, !editing else { return }
        editing = true
        defer { editing = false }
        do {
            memory.isSaved = try await session.client.setMemorySaved(memory.id, saved: !saved).isSaved
            changed(memory)
        } catch {
            session.handle(error)
            model.lastError = error.localizedDescription
        }
    }

    func removeAsset(_ id: String, in model: AssetGridModel) async {
        guard let session = model.session, !editing, model.item(id) != nil else { return }
        editing = true
        defer { editing = false }
        do {
            try await session.client.exploreRemoveMemoryAsset(memory.id, asset: id)
            model.removeMemoryItems([id])
        } catch {
            session.handle(error)
            model.lastError = error.localizedDescription
        }
    }
}
