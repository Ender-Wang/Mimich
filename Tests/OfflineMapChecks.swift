import Foundation

@main struct OfflineMapChecks {
    static func fixture(_ url: URL, _ remaining: Int) async throws -> Data {
        precondition(url.scheme == "https" && url.host == "tiles.openfreemap.org" && url.query == nil)
        if url.path == "/planet" {
            precondition(remaining == MapDownload.byteLimit)
            return Data(#"{"maxzoom":14,"tiles":["https://tiles.openfreemap.org/planet/20261220_080001_pt/{z}/{x}/{y}.pbf"]}"#.utf8)
        }
        precondition(remaining < MapDownload.byteLimit && url.pathExtension == "pbf")
        if url.path.hasPrefix("/fonts/Noto Sans Regular/") { return Data([0x0a, 0]) }
        precondition(url.path.hasPrefix("/planet/20261220_080001_pt/"))
        return Data([0x1a, 0])
    }

    static func main() async throws {
        precondition(MapArea(latitude: .nan, longitude: 0) == nil)
        precondition(MapArea(latitude: 90, longitude: -180) == nil)
        precondition(MapArea(latitude: 0, longitude: -180)?.x == 0)
        precondition(MapArea(latitude: 0, longitude: 180)?.x == 4095)
        let first = MapArea(latitude: 0, longitude: 0)!
        let second = MapArea(latitude: 0, longitude: 0.1)!
        precondition(MapArea(latitude: first.latitude, longitude: first.longitude) == first)
        let groups = await MapArea.suggestions([
            .init(id: "a", latitude: 0, longitude: 0, city: "A", country: nil),
            .init(id: "b", latitude: 0, longitude: 0.01, city: "A", country: nil),
            .init(id: "c", latitude: 0, longitude: 0.1, city: "B", country: nil),
        ])
        precondition(groups.map(\.count) == [2, 1] && groups[0].area == first)
        let small = MapDownload(areas: [first], streets: false)
        let streets = MapDownload(areas: [first], streets: true)
        let pair = MapDownload(areas: [first, second], streets: true)
        precondition(small.tiles.count == 7 && streets.tiles.count == 27 && pair.tiles.count == 48)
        precondition(streets.tiles.contains("14/8192/8192.pbf") && streets.estimate > small.estimate)
        precondition(streets.allowed && !MapDownload(areas: [], streets: false).allowed)
        let many = Set((0..<180).compactMap { MapArea(latitude: 1, longitude: Double($0)) })
        precondition(!MapDownload(areas: many, streets: true).allowed)

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "Maps Test \(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let base = URL(fileURLWithPath: fm.currentDirectoryPath).appending(path: "Mimich/OfflineMap.json")
        let auth = UUID()
        let files = MapFiles(authorization: auth, base: root, baseStyle: base)
        try await files.download(streets, name: "Park", load: fixture) { _ in }
        let saved = try await files.snapshot()
        precondition(saved.maps.count == 1 && saved.maps.first?.bytes == 64)
        let other = try await MapFiles(authorization: UUID(), base: root, baseStyle: base).snapshot()
        precondition(other.maps.isEmpty && other.style == nil)
        let style = saved.style!
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: style)) as! [String: Any]
        let sources = json["sources"] as! [String: [String: Any]]
        let id = saved.maps[0].id
        precondition(sources.count == 2 && sources["land"] != nil)
        let bounds = sources[id.uuidString]!["bounds"] as! [Double]
        precondition(bounds[0] < first.longitude && bounds[2] > first.longitude && bounds[2] < second.longitude)
        precondition(bounds[1] < first.latitude && bounds[3] > first.latitude)
        let template = (sources[id.uuidString]!["tiles"] as! [String])[0]
        let glyphs = json["glyphs"] as! String
        precondition(template.hasPrefix("file:///") && template.hasSuffix("/{z}/{x}/{y}.pbf"))
        precondition(glyphs.hasPrefix("file:///") && glyphs.hasSuffix("/{fontstack}/{range}.pbf"))
        let folder = style.deletingLastPathComponent().appending(path: id.uuidString)
        for path in streets.tiles + ["fonts/0-255.pbf"] {
            precondition(fm.fileExists(atPath: folder.appending(path: path).path))
        }
        do {
            try await files.download(pair, name: "Incomplete", load: { url, remaining in
                if url.path.hasPrefix("/fonts/") { throw URLError(.networkConnectionLost) }
                return try await fixture(url, remaining)
            }) { _ in }
            preconditionFailure("Published incomplete region")
        } catch {
            let failure = error as NSError
            precondition(failure.domain == NSURLErrorDomain && failure.code == URLError.networkConnectionLost.rawValue)
        }
        do {
            try await files.download(pair, name: "Invalid source", load: { url, _ in
                precondition(url.path == "/planet")
                return Data(#"{"maxzoom":14,"tiles":["https://example.com/planet/v1/{z}/{x}/{y}.pbf"]}"#.utf8)
            }) { _ in }
            preconditionFailure("Accepted third-party tile template")
        } catch {
            precondition((error as NSError).code == URLError.badServerResponse.rawValue)
        }
        let cancelled = Task {
            try await files.download(pair, name: "Cancelled", load: { url, remaining in
                if url.pathExtension == "pbf" { withUnsafeCurrentTask { $0?.cancel() } }
                return try await fixture(url, remaining)
            }) { _ in }
        }
        do { try await cancelled.value; preconditionFailure("Ignored cancellation") }
        catch is CancellationError {}
        let entries = try fm.contentsOfDirectory(atPath: style.deletingLastPathComponent().path)
        precondition(!entries.contains { $0.hasSuffix(".partial") })
        let unchanged = try await files.snapshot()
        precondition(unchanged.style == style && unchanged.maps.count == 1)
        let reopened = MapFiles(authorization: auth, base: root, baseStyle: base)
        let restored = try await reopened.snapshot()
        precondition(restored.maps.first?.areas == [first] && restored.style != nil)
        try await reopened.remove(id)
        let empty = try await reopened.snapshot()
        precondition(empty.maps.isEmpty && empty.style == nil)
        try await reopened.retire()
        precondition(!fm.fileExists(atPath: style.deletingLastPathComponent().path))
        print("Offline map checks passed")
    }
}
