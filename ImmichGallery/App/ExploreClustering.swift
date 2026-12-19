import Foundation
import MapKit

/// One cover per city across the filtered map, independent of viewport clusters.
struct ExploreMapPlace: Identifiable, Sendable {
    let id: String
    let city: String
    let newestIndex: Int
    private(set) var oldestIndex = 0
    private(set) var count = 0

    // Immich's mapMarkersQuery orders by fileCreatedAt descending, but omits the
    // timestamps. Keep both ends of each city's history before grouping loses that order.
    static func group(_ markers: [ExploreMarker]) -> [Self] {
        var cities: [String: Self] = [:]
        for (index, marker) in markers.enumerated() {
            guard let city = marker.city, !city.isEmpty else { continue }
            cities[city, default: Self(id: marker.id, city: city, newestIndex: index)].includeMarker(at: index)
        }
        return Array(cities.values)
    }

    private mutating func includeMarker(at index: Int) {
        oldestIndex = index
        count += 1
    }
}

enum MapPlaceSort: String, CaseIterable, Identifiable, Sendable {
    case mostRecentItem, oldestItem, mostItems, fewestItems, nameAscending, nameDescending
    var id: Self { self }
    var title: LocalizedStringResource {
        switch self {
        case .mostRecentItem: "Most Recent Item"
        case .oldestItem: "Oldest Item"
        case .mostItems: "Most Items"
        case .fewestItems: "Fewest Items"
        case .nameAscending: "Name (A–Z)"
        case .nameDescending: "Name (Z–A)"
        }
    }

    func precedes(_ a: ExploreMapPlace, _ b: ExploreMapPlace) -> Bool {
        switch self {
        case .mostRecentItem: return a.newestIndex < b.newestIndex
        case .oldestItem: return a.oldestIndex > b.oldestIndex
        case .mostItems where a.count != b.count: return a.count > b.count
        case .fewestItems where a.count != b.count: return a.count < b.count
        case .nameDescending: return a.city.localizedStandardCompare(b.city) == .orderedDescending
        default: return a.city.localizedStandardCompare(b.city) == .orderedAscending
        }
    }
}

struct ExploreMapCluster: Identifiable, Sendable {
    let id: String
    let lat: Double
    let lon: Double
    let assets: [String]
    let bbox: String
    static func make(_ markers: [ExploreMarker], latitude: Double, longitude: Double, latSpan: Double, lonSpan: Double) -> [Self] {
        guard latitude.isFinite, longitude.isFinite, latSpan.isFinite, lonSpan.isFinite else { return [] }
        let latitude = min(90, max(-90, latitude))
        let wrappedLongitude = longitude.truncatingRemainder(dividingBy: 360)
        let longitude = wrappedLongitude < -180 ? wrappedLongitude + 360 : (wrappedLongitude > 180 ? wrappedLongitude - 360 : wrappedLongitude)
        let latSpan = min(180, max(0.00001, abs(latSpan)))
        let lonSpan = min(360, max(0.00001, abs(lonSpan)))
        // Keep cell boundaries fixed between zoom levels, including small camera rounding changes.
        let latStep = pow(2, ceil(log2(max(latSpan / 12, 0.00001))))
        let lonStep = pow(2, ceil(log2(max(lonSpan / 16, 0.00001))))
        struct Cell: Hashable { let row: Int; let column: Int }
        var groups: [Cell: [ExploreMarker]] = [:]
        for marker in markers where marker.lat.isFinite && marker.lon.isFinite && abs(marker.lat) <= 90 && abs(marker.lon) <= 180 {
            guard !Task.isCancelled else { return [] }
            let distance = abs((marker.lon - longitude + 540).truncatingRemainder(dividingBy: 360) - 180)
            guard abs(marker.lat - latitude) <= latSpan * 0.65, distance <= lonSpan * 0.65 else { continue }
            let key = Cell(row: Int(floor(marker.lat / latStep)), column: Int(floor(marker.lon / lonStep)))
            groups[key, default: []].append(marker)
        }
        var clusters: [Self] = []
        clusters.reserveCapacity(groups.count)
        for markers in groups.values {
            guard !Task.isCancelled else { return [] }
            let group = markers.sorted { $0.id < $1.id }
            var latitudeSum = 0.0, longitudeSum = 0.0
            var south = 90.0, west = 180.0, north = -90.0, east = -180.0
            var ids: [String] = []
            ids.reserveCapacity(group.count)
            for marker in group {
                guard !Task.isCancelled else { return [] }
                latitudeSum += marker.lat
                longitudeSum += marker.lon
                south = min(south, marker.lat)
                west = min(west, marker.lon)
                north = max(north, marker.lat)
                east = max(east, marker.lon)
                ids.append(marker.id)
            }
            // An unchanged group keeps its annotation and thumbnail across zooms and server ordering changes.
            clusters.append(Self(id: group[0].id, lat: latitudeSum / Double(group.count), lon: longitudeSum / Double(group.count), assets: ids,
                                 bbox: "\(max(-180, west - 0.000001)),\(max(-90, south - 0.000001)),\(min(180, east + 0.000001)),\(min(90, north + 0.000001))"))
        }
        return clusters.sorted { $0.id < $1.id }
    }

    static func initialBounds(_ markers: [ExploreMarker]) -> MKMapRect? {
        var bounds = MKMapRect.null
        for marker in markers where marker.lat.isFinite && marker.lon.isFinite && abs(marker.lat) <= 90 && abs(marker.lon) <= 180 {
            // Mercator cannot represent the poles; fit their nearest visible latitude instead.
            let point = MKMapPoint(CLLocationCoordinate2D(latitude: min(85, max(-85, marker.lat)), longitude: marker.lon))
            bounds = bounds.union(MKMapRect(x: point.x, y: point.y, width: 0, height: 0))
        }
        guard !bounds.isNull else { return nil }
        // Leave room for thumbnails, with a useful minimum area for a single location.
        let padded = bounds.insetBy(dx: -max(bounds.width * 0.15, 10_000), dy: -max(bounds.height * 0.15, 10_000))
            .intersection(.world)
        guard !padded.isNull, !padded.isEmpty, padded.origin.x.isFinite, padded.origin.y.isFinite,
              padded.width.isFinite, padded.height.isFinite else { return nil }
        return padded
    }
}


extension ExploreMapCluster: Hashable {}
