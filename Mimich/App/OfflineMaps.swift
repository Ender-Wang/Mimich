import Foundation
import Observation

/// One zoom-12 cell covers about 10 km at the equator. Group photos locally before requesting tiles.
struct MapArea: Hashable, Codable, Sendable, Identifiable {
    let x: Int
    let y: Int
    var id: String { "\(x)-\(y)" }
    private static func latitude(_ row: Double) -> Double { atan(sinh(.pi * (1 - 2 * row / 4096))) * 180 / .pi }
    private static func longitude(_ column: Double) -> Double { column / 4096 * 360 - 180 }
    var latitude: Double { Self.latitude(Double(y) + 0.5) }
    var longitude: Double { Self.longitude(Double(x) + 0.5) }
    var center: String { String(format: "%.3f°, %.3f°", latitude, longitude) }

    init?(latitude: Double, longitude: Double) {
        guard abs(latitude) <= 85.05112878, abs(longitude) <= 180 else { return nil }
        x = min(4095, Int((longitude + 180) / 360 * 4096))
        y = max(0, min(4095, Int((1 - asinh(tan(latitude * .pi / 180)) / .pi) * 2048)))
    }

    // Keep MapLibre from looking up every saved region's files on every pan.
    static func bounds(_ areas: Set<MapArea>) -> [Double]? {
        guard let first = areas.first else { return nil }
        var west = first.x, east = first.x, north = first.y, south = first.y
        for area in areas {
            guard (0..<4096).contains(area.x), (0..<4096).contains(area.y) else { return nil }
            west = min(west, area.x)
            east = max(east, area.x)
            north = min(north, area.y)
            south = max(south, area.y)
        }
        return [longitude(Double(west)), latitude(Double(south + 1)), longitude(Double(east + 1)), latitude(Double(north))]
    }

    struct Suggestion: Identifiable, Sendable {
        let area: MapArea
        let place: String
        var count: Int
        var id: String { area.id }
        var name: String { place.isEmpty ? area.center : "\(place) · \(area.center)" }
    }

    @concurrent static func suggestions(_ points: [LibraryIndexStore.Location]) async -> [Suggestion] {
        var groups: [MapArea: Suggestion] = [:]
        for point in points {
            if Task.isCancelled { return [] }
            guard let area = MapArea(latitude: point.latitude, longitude: point.longitude) else { continue }
            let label = [point.city, point.country].compactMap { $0 }.joined(separator: ", ")
            groups[area, default: Suggestion(area: area, place: label, count: 0)].count += 1
        }
        return groups.values.sorted { $0.count == $1.count ? $0.id < $1.id : $0.count > $1.count }
    }
}

struct MapDownload: Sendable {
    let areas: Set<MapArea>
    let zoom: Int
    let tiles: [String]
    static let byteLimit = 50_000_000
    static let tileLimit = 3000

    init(areas: Set<MapArea>, streets: Bool) {
        self.areas = areas
        zoom = streets ? 14 : 12
        var paths = Set<String>()
        // Adjacent regions share parent tiles at lower zoom levels.
        outer: for area in areas {
            for z in 6...zoom {
                let scale = 1 << max(0, z - 12)
                let x0 = (area.x >> max(0, 12 - z)) * scale
                let y0 = (area.y >> max(0, 12 - z)) * scale
                for x in x0..<(x0 + scale) {
                    for y in y0..<(y0 + scale) {
                        paths.insert("\(z)/\(x)/\(y).pbf")
                        if paths.count > Self.tileLimit { break outer }
                    }
                }
            }
        }
        tiles = paths.sorted()
    }

    // Planning estimate for decoded vector data and the label glyphs. Enforce actual bytes separately.
    var estimate: Int { 300_000 + tiles.count * 96_000 }
    var allowed: Bool { !tiles.isEmpty && tiles.count <= Self.tileLimit && estimate <= Self.byteLimit }
}

struct SavedMap: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let areas: Set<MapArea>
    let zoom: Int
    let bytes: Int
}

@MainActor @Observable final class OfflineMaps {
    private let files: MapFiles
    private(set) var saved: [SavedMap] = []
    private(set) var style: URL?
    private(set) var progress: Double?
    private(set) var busy = false
    private(set) var error: String?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored var center: MapArea?

    init(authorization: UUID) {
        files = MapFiles(authorization: authorization)
    }

    func reload() async {
        do {
            let snapshot = try await files.snapshot()
            guard !Task.isCancelled else { return }
            saved = snapshot.maps
            style = snapshot.style
        } catch {
            self.error = error.localizedDescription
        }
    }

    func download(_ plan: MapDownload, name: String) {
        guard !busy, plan.allowed else { return }
        progress = 0
        run {
            try await self.files.download(plan, name: name) { value in self.progress = value }
        }
    }

    func remove(_ map: SavedMap) {
        guard !busy else { return }
        run { try await self.files.remove(map.id) }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        error = nil
        operation = Task {
            defer { progress = nil; busy = false; operation = nil }
            do { try await work() }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { await reload() }
        }
    }

    func cancel() { operation?.cancel() }

    func retire() async throws {
        cancel()
        await operation?.value
        saved = []
        style = nil
        try await files.retire()
    }
}

/// A directory rename publishes each complete area. Partial downloads never supply a map style.
actor MapFiles {
    private let root: URL
    private let baseStyle: URL?
    private var retired = false
    private var active: UUID?
    private var currentStyle: (ids: [UUID], url: URL)?
    private let manager = FileManager.default

    init(authorization: UUID, base: URL = .applicationSupportDirectory,
         baseStyle: URL? = Bundle.main.url(forResource: "OfflineMap", withExtension: "json")) {
        root = base.appending(path: "Mimich/OfflineMaps/\(authorization.uuidString)", directoryHint: .isDirectory)
        self.baseStyle = baseStyle
    }

    func retire() throws {
        retired = true
        if manager.fileExists(atPath: root.path) { try manager.removeItem(at: root) }
    }

    func remove(_ id: UUID) throws {
        guard !retired else { throw CancellationError() }
        try manager.removeItem(at: root.appending(path: id.uuidString))
    }

    func snapshot() throws -> (maps: [SavedMap], style: URL?) {
        guard !retired else { throw CancellationError() }
        guard manager.fileExists(atPath: root.path) else { return ([], nil) }
        var maps: [SavedMap] = []
        for url in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            if url.pathExtension == "partial", active == nil { try? manager.removeItem(at: url) }
            guard let id = UUID(uuidString: url.lastPathComponent),
                  let data = try? Data(contentsOf: url.appending(path: "area.json")),
                  let map = try? JSONDecoder().decode(SavedMap.self, from: data),
                  map.id == id, [12, 14].contains(map.zoom) else { continue }
            maps.append(map)
        }
        maps.sort { $0.id.uuidString < $1.id.uuidString }
        return (maps, try localStyle(maps))
    }

    // Absolute sandbox paths can change across launches. Rebuild only when the set of regions changes.
    private func localStyle(_ maps: [SavedMap]) throws -> URL? {
        let ids = maps.map(\.id)
        if currentStyle?.ids == ids { return currentStyle?.url }
        currentStyle = nil
        for file in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where file.lastPathComponent.hasPrefix("style-") && file.pathExtension == "json" {
            try? manager.removeItem(at: file)
        }
        guard let first = maps.first else { return nil }
        guard let base = baseStyle,
              var json = try JSONSerialization.jsonObject(with: Data(contentsOf: base)) as? [String: Any],
              var sources = json["sources"] as? [String: Any], var layers = json["layers"] as? [[String: Any]]
        else { throw CocoaError(.fileReadCorruptFile) }
        json["glyphs"] = root.appending(path: first.id.uuidString).absoluteString + "/{fontstack}/{range}.pbf"
        for map in maps.sorted(by: { $0.zoom < $1.zoom }) {
            guard let bounds = MapArea.bounds(map.areas) else { continue }
            let id = map.id.uuidString
            let template = root.appending(path: id).absoluteString + "/{z}/{x}/{y}.pbf"
            sources[id] = ["type": "vector", "tiles": [template], "bounds": bounds, "minzoom": 6, "maxzoom": map.zoom,
                           "attribution": "OpenFreeMap © OpenMapTiles · © OpenStreetMap contributors"] as [String: Any]
            func layer(_ name: String, _ type: String, _ paint: [String: Any], min: Int = 6,
                       layout: [String: Any] = [:]) {
                layers.append(["id": id + name, "type": type, "source": id, "source-layer": name,
                               "minzoom": min, "paint": paint, "layout": layout])
            }
            layer("landcover", "fill", ["fill-color": "#a6c699"])
            layer("landuse", "fill", ["fill-color": "#d3d5c8"])
            layer("park", "fill", ["fill-color": "#91c68d"])
            layer("water", "fill", ["fill-color": "#83b9d6"])
            layer("waterway", "line", ["line-color": "#83b9d6", "line-width": 1.5])
            layer("building", "fill", ["fill-color": "#b9b4a9", "fill-outline-color": "#9c998f"], min: 13)
            let widths: [Any] = ["interpolate", ["linear"], ["zoom"], 6, 0.45, 14, 2.2, 18, 8]
            layer("transportation", "line", ["line-color": "#fff7e5", "line-width": widths])
            layer("boundary", "line", ["line-color": "#826f87", "line-dasharray": [3, 3]])
            let text: [Any] = ["coalesce", ["get", "name:latin"], ["get", "name:en"], ["get", "name"]]
            for name in ["place", "transportation_name", "poi"] {
                let layout: [String: Any] = ["text-field": text, "text-font": ["fonts"], "text-size": name == "place" ? 14 : 11,
                                            "symbol-placement": name == "transportation_name" ? "line" : "point"]
                layer(name, "symbol", ["text-color": "#25342d", "text-halo-color": "#fbfcf6", "text-halo-width": 1.2],
                      min: name == "place" ? 6 : 14, layout: layout)
            }
        }
        json["sources"] = sources
        json["layers"] = layers
        let url = root.appending(path: "style-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: json).write(to: url, options: .atomic)
        currentStyle = (ids, url)
        return url
    }

    func download(_ plan: MapDownload, name: String, update: @MainActor @Sendable (Double) -> Void) async throws {
        let session = URLSession(configuration: .ephemeral, delegate: NoMapRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try await download(plan, name: name, load: { url, remaining in
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("Mimich/macOS OfflineMaps/1", forHTTPHeaderField: "User-Agent")
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            guard response.expectedContentLength <= remaining else { throw MapFailure.limit }
            var data = Data()
            for try await byte in stream {
                guard data.count < remaining else { throw MapFailure.limit }
                if data.count.isMultiple(of: 16384) { try Task.checkCancellation() }
                data.append(byte)
            }
            return data
        }, update: update)
    }

    func download(_ plan: MapDownload, name: String,
                  load: @Sendable (URL, Int) async throws -> Data,
                  update: @MainActor @Sendable (Double) -> Void) async throws {
        guard plan.allowed, !retired, active == nil else { throw CancellationError() }
        let id = UUID()
        let folder = root.appending(path: id.uuidString + ".partial", directoryHint: .isDirectory)
        active = id
        defer { active = nil; try? manager.removeItem(at: folder) }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var directory = root
        var settings = URLResourceValues()
        settings.isExcludedFromBackup = true
        try directory.setResourceValues(settings)
        func fetch(_ url: URL, remaining: Int) async throws -> Data {
            try Task.checkCancellation()
            guard remaining > 0 else { throw MapFailure.limit }
            let data = try await load(url, remaining)
            try Task.checkCancellation()
            guard data.count <= remaining else { throw MapFailure.limit }
            return data
        }

        // The provider rotates the tile version. Accept only its own HTTPS planet path.
        struct TileJSON: Decodable { let tiles: [String]; let maxzoom: Int }
        let metadata = try await fetch(URL(string: "https://tiles.openfreemap.org/planet")!, remaining: MapDownload.byteLimit)
        var bytes = metadata.count
        let source = try JSONDecoder().decode(TileJSON.self, from: metadata)
        let prefix = "https://tiles.openfreemap.org/planet/"
        let suffix = "/{z}/{x}/{y}.pbf"
        guard source.maxzoom >= plan.zoom, let template = source.tiles.first,
              template.hasPrefix(prefix), template.hasSuffix(suffix) else { throw URLError(.badServerResponse) }
        let version = template.dropFirst(prefix.count).dropLast(suffix.count)
        guard !version.isEmpty, version.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
            throw URLError(.badServerResponse)
        }
        let glyphs = ["0-255", "256-511", "512-767", "768-1023", "1024-1279"]
        let total = plan.tiles.count + glyphs.count
        for (index, path) in (plan.tiles + glyphs.map { "fonts/\($0).pbf" }).enumerated() {
            let tile = index < plan.tiles.count
            let remote = tile ? prefix + version + "/" + path :
                "https://tiles.openfreemap.org/fonts/Noto%20Sans%20Regular/" + path.dropFirst(6)
            guard let url = URL(string: String(remote)) else { throw URLError(.badURL) }
            let data = try await fetch(url, remaining: MapDownload.byteLimit - bytes)
            bytes += data.count
            guard !retired, data.first == (tile ? 0x1a : 0x0a) else { throw URLError(.cannotDecodeContentData) }
            let target = folder.appending(path: path)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            await update(Double(index + 1) / Double(total))
        }
        try Task.checkCancellation()
        guard !retired else { throw CancellationError() }
        let map = SavedMap(id: id, name: name, areas: plan.areas, zoom: plan.zoom, bytes: bytes - metadata.count)
        try JSONEncoder().encode(map).write(to: folder.appending(path: "area.json"))
        try manager.moveItem(at: folder, to: root.appending(path: id.uuidString))
    }
}

private final class NoMapRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum MapFailure: LocalizedError {
    case limit
    var errorDescription: String? {
        String(localized: "This area exceeds 50 MB. Select fewer areas or a lower detail level.")
    }
}
