import Foundation

struct PlaceCoordinate: Hashable, Sendable {
    let latitude: Double
    let longitude: Double

    init?(latitude: Double?, longitude: Double?) {
        guard let latitude, let longitude, latitude.isFinite, longitude.isFinite,
              (-90 ... 90).contains(latitude), (-180 ... 180).contains(longitude) else { return nil }
        self.latitude = latitude
        self.longitude = longitude
    }
}

struct PlaceLocation: Codable, Equatable, Sendable {
    let title: String
    let address: String
    let countryCode: String
    let language: String
    let city: String?
    let country: String?
}

/// Decode all address components from one language-specific response.
struct PhotonResponse: Decodable, Sendable {
    struct Feature: Decodable, Sendable {
        struct Geometry: Decodable, Sendable {
            let type: String
            let coordinates: [Double]?

            private enum CodingKeys: String, CodingKey { case type, coordinates }

            init(from decoder: any Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                type = try values.decode(String.self, forKey: .type)
                coordinates = type == "Point" ? try? values.decode([Double].self, forKey: .coordinates) : nil
            }
        }

        struct Properties: Decodable, Sendable {
            let name: String?
            let osm_key: String?
            let osm_value: String?
            // A malformed area is not proof that this is a point landmark.
            private struct Extent: Decodable, Sendable {
                let values: [Double]
                init(from decoder: Decoder) throws {
                    values = (try? [Double](from: decoder)) ?? []
                }
            }
            private let extent: Extent?
            var boundsValues: [Double]? { extent?.values }
            let district: String?
            let locality: String?
            let city: String?
            let county: String?
            let state: String?
            let country: String?
            let countrycode: String?
        }

        let properties: Properties
        let geometry: Geometry?
    }

    let features: [Feature]

    private enum CodingKeys: CodingKey { case features }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var matches = try container.nestedUnkeyedContainer(forKey: .features)
        var result: [Feature] = []
        while !matches.isAtEnd && result.count < 5 {
            result.append(try matches.decode(Feature.self))
        }
        features = result
    }

    private init(features: [Feature]) { self.features = features }
    private static let landmarkKeys: Set<String> = ["tourism", "leisure", "historic", "amenity", "man_made", "natural"]
    private static let parkValues: Set<String> = ["park", "garden", "nature_reserve"]

    var needsParkContext: Bool {
        guard let feature = features.first, feature.properties.countrycode?.isEmpty == false else { return false }
        let value = feature.properties
        if bounds(value.boundsValues) != nil {
            return (value.osm_key == "leisure" && Self.parkValues.contains(value.osm_value ?? ""))
                || (value.osm_key == "amenity" && value.osm_value == "shelter")
                || (value.osm_key == "tourism" && ["artwork", "attraction", "viewpoint"].contains(value.osm_value ?? ""))
                || (value.osm_key == "historic" && ["memorial", "monument"].contains(value.osm_value ?? ""))
        }
        // A point POI may be a statue or scenic stop within a larger park.
        // Malformed area extents must not be treated as point-only evidence.
        return value.boundsValues == nil && Self.landmarkKeys.contains(value.osm_key ?? "") && point(feature) != nil
    }

    /// Photon extents are bounding boxes, not exact boundaries. Require a nested
    /// park extent or landmark point as well as GPS, rather than any nearby park.
    func enclosingPark(in candidates: PhotonResponse, coordinate: PlaceCoordinate, language: String) -> PlaceLocation? {
        guard needsParkContext, let original = features.first?.properties,
              let country = original.countrycode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !country.isEmpty else { return nil }
        let inner = bounds(original.boundsValues)
        let originalPoint = features.first.flatMap(point)
        let parents = candidates.features.filter { feature in
            let value = feature.properties
            guard value.osm_key == "leisure", Self.parkValues.contains(value.osm_value ?? ""),
                  value.countrycode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == country,
                  let outer = bounds(value.boundsValues), value.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  contains(coordinate, in: outer) else { return false }
            if let inner {
                return outer.west <= inner.west && outer.east >= inner.east
                    && outer.south <= inner.south && outer.north >= inner.north
                    && outer.area > inner.area
            }
            return originalPoint.map { contains($0, in: outer) } ?? false
        }
        // Prefer the closest enclosing level, rather than an unrelated large area.
        guard let parent = parents.min(by: { bounds($0.properties.boundsValues)!.area < bounds($1.properties.boundsValues)!.area }) else { return nil }
        return PhotonResponse(features: [parent]).location(language: language, detailName: original.name)
    }

    private func point(_ feature: Feature) -> PlaceCoordinate? {
        guard feature.geometry?.type == "Point", let coordinates = feature.geometry?.coordinates,
              coordinates.count == 2 else { return nil }
        return PlaceCoordinate(latitude: coordinates[1], longitude: coordinates[0])
    }

    private func contains(_ coordinate: PlaceCoordinate, in bounds: (west: Double, north: Double, east: Double, south: Double, area: Double)) -> Bool {
        bounds.west <= coordinate.longitude && coordinate.longitude <= bounds.east
            && bounds.south <= coordinate.latitude && coordinate.latitude <= bounds.north
    }

    private func bounds(_ extent: [Double]?) -> (west: Double, north: Double, east: Double, south: Double, area: Double)? {
        guard let extent, extent.count == 4, extent.allSatisfy(\.isFinite),
              extent[0] < extent[2], extent[3] < extent[1],
              extent[0] >= -180, extent[2] <= 180, extent[3] >= -90, extent[1] <= 90 else { return nil }
        return (extent[0], extent[1], extent[2], extent[3], (extent[2] - extent[0]) * (extent[1] - extent[3]))
    }

    func location(language: String, detailName: String? = nil) -> PlaceLocation? {
        // Do not promote an arbitrary later POI when the best match is a road.
        guard let value = features.first?.properties else { return nil }
        let name = Self.landmarkKeys.contains(value.osm_key ?? "") ? value.name : nil
        let names = [detailName, name]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let parts = [detailName, name, value.locality, value.district, value.city, value.county, value.state, value.country]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var unique: [String] = []
        for part in parts where !unique.contains(part) {
            unique.append(part)
        }
        guard let fallbackTitle = unique.first else { return nil }
        let title = unique.prefix(Set(names).count).joined(separator: " · ")
        return .init(title: title.isEmpty ? fallbackTitle : title, address: unique.joined(separator: " · "),
                     countryCode: value.countrycode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? "", language: language,
                     city: value.city, country: value.country)
    }
}
