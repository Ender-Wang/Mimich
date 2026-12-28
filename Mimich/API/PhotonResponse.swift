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

    func distance(to other: Self) -> Double {
        let rad = Double.pi / 180
        let a = pow(sin((other.latitude - latitude) * rad / 2), 2)
            + cos(latitude * rad) * cos(other.latitude * rad) * pow(sin((other.longitude - longitude) * rad / 2), 2)
        return 12_742_000 * asin(sqrt(min(1, a)))
    }
}

struct PlaceLocation: Codable, Equatable, Sendable {
    let title: String
    let address: String
    let countryCode: String
    let language: String
    let city: String?
    let country: String?
    var osmID: String?
    var landmark: Bool?
}

struct PlaceCandidate: Identifiable, Equatable, Sendable {
    let location: PlaceLocation
    let distance: Double?
    var id: String { location.osmID ?? location.address }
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
            let osm_type: String?
            // OSM IDs can be numeric or strings on custom instances.
            private struct OSMID: Decodable, Sendable {
                let value: Int64?
                init(from decoder: Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    value = (try? container.decode(Int64.self)) ?? (try? container.decode(String.self)).flatMap(Int64.init)
                }
            }
            private let osm_id: OSMID?
            var identity: String? {
                guard let osm_type, let id = osm_id?.value else { return nil }
                return "\(osm_type):\(id)"
            }
            var tag: String { "\(osm_key ?? ""):\(osm_value ?? "")" }
            var isComplex: Bool { PhotonResponse.complexes.contains(tag) }
            var isPark: Bool { PhotonResponse.parks.contains(tag) }
            var isVenue: Bool { PhotonResponse.venues.contains(tag) }
            var maximumSpan: Double {
                switch tag {
                case "boundary:national_park": 0.5
                case "aeroway:aerodrome": 0.2
                case "amenity:university", "amenity:college", "tourism:zoo", "tourism:theme_park",
                     "leisure:resort", "tourism:resort", "leisure:water_park", "natural:beach",
                     "historic:archaeological_site": 0.1
                default: isPark ? 0.1 : 0.01
                }
            }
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

    // Use the same tags for Photon filters and local ranking. Botanical gardens and
    // opera houses often arrive under the primary garden and theatre tags.
    static let parks = ["leisure:park", "leisure:garden", "leisure:nature_reserve", "boundary:national_park"]
    private static let complexes = [
        "shop:mall", "amenity:conference_centre", "amenity:exhibition_centre", "leisure:sports_centre",
        "aeroway:aerodrome", "leisure:resort", "tourism:resort", "tourism:theme_park", "leisure:water_park",
    ]
    static let venues = [
        "aeroway:terminal", "railway:station", "public_transport:station", "building:train_station", "amenity:ferry_terminal",
        "amenity:place_of_worship", "building:temple", "building:church", "building:cathedral",
        "building:chapel", "building:mosque", "building:shrine", "building:synagogue",
        "amenity:cinema", "amenity:library", "amenity:theatre", "amenity:opera_house", "amenity:arts_centre",
        "amenity:concert_hall", "amenity:events_venue", "building:theatre", "building:opera_house",
        "building:museum", "tourism:museum", "tourism:gallery", "tourism:zoo", "tourism:aquarium",
        "tourism:attraction", "tourism:viewpoint", "natural:beach", "leisure:amusement_arcade",
        "leisure:stadium", "building:stadium", "amenity:university", "building:university", "amenity:college",
        "amenity:research_institute", "amenity:research_institution", "office:research",
        "historic:castle", "historic:monument", "historic:memorial", "historic:archaeological_site",
        "historic:ruins", "historic:building",
    ] + parks + complexes

    var hasGeometry: Bool {
        guard let first = features.first else { return false }
        return point(first) != nil || bounds(first.properties.boundsValues) != nil
    }

    // An out-of-bounds first hit must not win again through the address fallback.
    func primaryLocation(at capture: PlaceCoordinate, language: String) -> PlaceLocation? {
        guard let first = features.first else { return nil }
        let p = first.properties
        if p.boundsValues != nil, p.isVenue, enclosingBounds(p, capture) == nil {
            return location(language: language, includeName: false)
        }
        return location(language: language)
    }

    private typealias Bounds = (west: Double, north: Double, east: Double, south: Double, area: Double)

    private func enclosingBounds(_ p: Feature.Properties, _ capture: PlaceCoordinate) -> Bounds? {
        guard let box = bounds(p.boundsValues), contains(capture, in: box),
              max(box.east - box.west, box.north - box.south) <= p.maximumSpan else { return nil }
        return box
    }

    // A point near a building or a road is not sufficient evidence of a visit.
    func enclosingVenue(at capture: PlaceCoordinate, country: String, language: String,
                        additional: PhotonResponse? = nil) -> (location: PlaceLocation, properties: Feature.Properties)? {
        var best: (area: Double, feature: Feature)?
        for feature in features + (additional?.features ?? []) {
            let p = feature.properties
            guard !country.isEmpty, p.countrycode?.uppercased() == country.uppercased(),
                  p.isVenue, p.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  let box = enclosingBounds(p, capture) else { continue }
            if let best {
                let winsTie = box.area == best.area && best.feature.properties.isComplex && !p.isComplex
                guard box.area < best.area || winsTie else { continue }
            }
            best = (box.area, feature)
        }
        guard let best else { return nil }
        let properties = best.feature.properties
        guard let place = PhotonResponse(features: [best.feature]).location(
            language: language, detailName: properties.isComplex ? properties.name : nil, fallback: features.first?.properties
        ) else { return nil }
        return (place, properties)
    }

    func candidates(at capture: PlaceCoordinate, language: String) -> [PlaceCandidate] {
        var seen = Set<String>()
        var addresses = Set<String>()
        return features.compactMap { feature in
            let p = feature.properties
            guard let name = p.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let location = PhotonResponse(features: [feature]).location(language: language, detailName: name),
                  addresses.insert(location.address.lowercased()).inserted else { return nil }
            let candidate = PlaceCandidate(location: location, distance: point(feature).map { capture.distance(to: $0) })
            return seen.insert(candidate.id).inserted ? candidate : nil
        }
    }

    var needsParkContext: Bool {
        guard let feature = features.first, feature.properties.countrycode?.isEmpty == false else { return false }
        let value = feature.properties
        if bounds(value.boundsValues) != nil {
            return value.isPark
                || (value.osm_key == "amenity" && value.osm_value == "shelter")
                || (value.osm_key == "tourism" && ["artwork", "attraction", "viewpoint"].contains(value.osm_value ?? ""))
                || (value.osm_key == "historic" && ["memorial", "monument"].contains(value.osm_value ?? ""))
        }
        // A point POI may be a statue or scenic stop within a larger park.
        // Malformed area extents must not be treated as point-only evidence.
        let scenic = ["historic", "natural", "man_made"].contains(value.osm_key ?? "")
            || ["tourism:artwork", "tourism:attraction", "tourism:viewpoint", "amenity:shelter"].contains(value.tag)
        return value.boundsValues == nil && scenic && point(feature) != nil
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
            guard value.isPark,
                  value.countrycode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == country,
                  let outer = enclosingBounds(value, coordinate),
                  value.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return false }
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

    private func contains(_ coordinate: PlaceCoordinate, in bounds: Bounds) -> Bool {
        bounds.west <= coordinate.longitude && coordinate.longitude <= bounds.east
            && bounds.south <= coordinate.latitude && coordinate.latitude <= bounds.north
    }

    private func bounds(_ extent: [Double]?) -> Bounds? {
        guard let extent, extent.count == 4, extent.allSatisfy(\.isFinite),
              extent[0] < extent[2], extent[3] < extent[1],
              extent[0] >= -180, extent[2] <= 180, extent[3] >= -90, extent[1] <= 90 else { return nil }
        return (extent[0], extent[1], extent[2], extent[3], (extent[2] - extent[0]) * (extent[1] - extent[3]))
    }

    func location(language: String, detailName: String? = nil, fallback: Feature.Properties? = nil,
                  includeName: Bool = true) -> PlaceLocation? {
        guard let value = features.first?.properties else { return nil }
        // A complex needs a verified footprint or an explicit picker choice, even at rank one.
        let named = Self.landmarkKeys.contains(value.osm_key ?? "") || value.isVenue
        let name = includeName && named && !value.isComplex ? value.name : nil
        let names = [detailName, name]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let parts = [detailName, name, value.locality ?? fallback?.locality, value.district ?? fallback?.district,
                     value.city ?? fallback?.city, value.county ?? fallback?.county, value.state ?? fallback?.state,
                     value.country ?? fallback?.country]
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
                     city: value.city ?? fallback?.city, country: value.country ?? fallback?.country,
                     osmID: value.identity, landmark: !names.isEmpty)
    }
}
