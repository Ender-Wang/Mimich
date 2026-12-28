import Foundation

/// Logical file sizes across accounts. Cache budgets and SQLite record counts are separate measurements.
struct StorageFootprint: Sendable, Equatable {
    var media: Int64 = 0
    var browsing: Int64 = 0
    var index: Int64 = 0
    var maps: Int64 = 0
    var widgets: Int64 = 0
    var finder: Int64 = 0
    var support: Int64 = 0
    var incomplete = false

    var other: Int64 { widgets + finder + support }
    var total: Int64 { media + browsing + index + maps + other }

    struct Locations: Sendable {
        let support: URL
        let caches: URL
        var sharedMedia: URL?
        var widgets: URL?
        var finder: URL?
        var mapCache: URL?
    }

    @concurrent static func availableOnMac() async -> Int64? {
        let values = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    @concurrent static func measure(_ locations: Locations) async throws -> Self {
        try Task.checkCancellation()
        let manager = FileManager.default
        var result = Self()

        // Only descend into known app-owned roots. Never follow a link into user documents.
        func bytes(_ url: URL?) throws -> Int64 {
            guard let url else { return 0 }
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
            let values: URLResourceValues
            do { values = try url.resourceValues(forKeys: keys) }
            catch CocoaError.fileReadNoSuchFile { return 0 }
            catch { result.incomplete = true; return 0 }
            if values.isRegularFile == true { return Int64(values.fileSize ?? 0) }
            guard values.isDirectory == true else { return 0 }
            guard let files = manager.enumerator(at: url, includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
                if (error as? CocoaError)?.code != .fileReadNoSuchFile { result.incomplete = true }
                return true
            }) else { result.incomplete = true; return 0 }
            var sum: Int64 = 0
            for case let file as URL in files {
                try Task.checkCancellation()
                do {
                    let info = try file.resourceValues(forKeys: keys)
                    if info.isRegularFile == true { sum += Int64(info.fileSize ?? 0) }
                } catch CocoaError.fileReadNoSuchFile {
                    // Cache entries can be evicted while the pane is open.
                } catch { result.incomplete = true }
            }
            return sum
        }

        for root in [locations.support, locations.caches] where manager.fileExists(atPath: root.path) {
            for child in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                let size = try bytes(child)
                switch child.lastPathComponent {
                case "Media": result.media += size
                case "AccountImages": result.browsing += size
                case "LibraryIndex": result.index += size
                case "OfflineMaps": result.maps += size
                default: result.support += size
                }
            }
        }
        if locations.sharedMedia != locations.support.appending(path: "Media") {
            result.media += try bytes(locations.sharedMedia)
        }
        result.widgets = try bytes(locations.widgets)
        result.finder = try bytes(locations.finder)
        result.support += try bytes(locations.mapCache)
        return result
    }
}
