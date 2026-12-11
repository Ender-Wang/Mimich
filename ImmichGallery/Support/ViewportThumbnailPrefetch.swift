import Foundation

@MainActor final class ViewportThumbnailPrefetch {
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.environment["MIMMICH_VIEWPORT_PREFETCH"] != "0"
    #else
    static let enabled = true
    #endif

    private var task: Task<Void, Never>?
    struct Target: Hashable {
        let id: String
        let rendition: DisplayThumbnail
    }

    private var pending: [Target] = []
    private var window: [Target] = []
    private var considered: Set<Target> = []
    private var generation = 0

    /// Visit up to two rows in the direction of travel, crossing only into an already loaded neighbor.
    static func candidates(section: Int, item: Int, backwards: Bool, columns: Int,
                           count: (Int) -> Int?, asset: (Int, Int) -> String?) -> [String] {
        let step = backwards ? -1 : 1
        let limit = min(max(columns, 1), 12) * 2
        var rowSection = section
        var rowIndex = item + step
        var result: [String] = []
        for _ in 0..<limit {
            guard let countInSection = count(rowSection) else { break }
            if !(0..<countInSection).contains(rowIndex) {
                guard rowSection == section, let adjacentCount = count(section + step), adjacentCount > 0 else { break }
                rowSection += step
                rowIndex = backwards ? adjacentCount - 1 : 0
            }
            if let id = asset(rowSection, rowIndex) { result.append(id) }
            rowIndex += step
        }
        return result
    }

    func update(_ targets: [Target], pipeline: ImagePipeline,
                didLoad: @escaping @MainActor () -> Void = {}) {
        guard targets != window else { return }
        window = targets
        considered.formIntersection(targets)
        pending = targets.filter { !considered.contains($0) }
        guard task == nil, !pending.isEmpty else { return }
        let generation = self.generation
        task = Task(priority: .utility) { [weak self] in
            // Visible tiles get the first opportunity to use the loader.
            try? await Task.sleep(for: .milliseconds(35))
            while !Task.isCancelled, let self, self.generation == generation, !pending.isEmpty {
                let target = pending.removeFirst()
                considered.insert(target)
                if await pipeline.prefetchDisplayThumbnail(target.id, rendition: target.rendition), !Task.isCancelled { didLoad() }
            }
            if let self, self.generation == generation { task = nil }
        }
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        pending.removeAll()
        window.removeAll()
        considered.removeAll()
    }
}
