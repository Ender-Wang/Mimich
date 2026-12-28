import Foundation

@main struct StorageFootprintChecks {
    static func main() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        func save(_ path: String, _ count: Int) throws {
            let file = root.appending(path: path)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: count).write(to: file)
        }
        var locations = StorageFootprint.Locations(
            support: root.appending(path: "Mimich"), caches: root.appending(path: "Caches"),
            sharedMedia: root.appending(path: "Shared/Media"), widgets: root.appending(path: "Widget"),
            finder: root.appending(path: "FileProvider"), mapCache: root.appending(path: ".mapbox"))
        let empty = try await StorageFootprint.measure(locations)
        precondition(empty == StorageFootprint())

        try save("Mimich/Media/A/media.sqlite", 10)
        try save("Shared/Media/B/thumbnails/00/image", 200)
        try save("Caches/AccountImages/A/Cache.db", 40)
        try save("Caches/AccountImages/B/data", 50)
        try save("Mimich/LibraryIndex/A/catalog.sqlite", 100)
        try save("Mimich/LibraryIndex/A/catalog.sqlite-wal", 2)
        try save("Mimich/LibraryIndex/A/catalog.sqlite-shm", 3)
        try save("Mimich/OfflineMaps/B/tiles", 60)
        try save("Mimich/PlaceChoices/A.json", 4)
        try save("Widget/feed.json", 5)
        try save("FileProvider/Replica/db", 7)
        try save(".mapbox/cache", 8)
        try save("Exports/image", 900)
        try manager.createSymbolicLink(at: locations.support.appending(path: "linked"), withDestinationURL: root.appending(path: "Exports"))
        let size = try await StorageFootprint.measure(locations)
        precondition(size.media == 210 && size.browsing == 90 && size.index == 105 && size.maps == 60)
        precondition(size.widgets == 5 && size.finder == 7 && size.support == 12 && size.other == 24)
        precondition(size.total == 489 && !size.incomplete)

        try manager.removeItem(at: locations.caches)
        locations.sharedMedia = locations.support.appending(path: "Media")
        let cleared = try await StorageFootprint.measure(locations)
        precondition(cleared.browsing == 0 && cleared.media == 10 && cleared.total == 199)
        print("Storage overview checks passed")
    }
}
