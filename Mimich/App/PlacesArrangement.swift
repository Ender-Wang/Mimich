import Foundation

// Places: the Immich web app's places grouping (web/src/routes/(user)/places/PlacesList.svelte).
// The server sends cities by name, and groups keep that order.

enum PlacesGroupBy: String, CaseIterable, Identifiable {
    case none = "None", country = "Country"
    var id: Self { self }
    /// Grouped by country, the places page shows a card per country.
    var title: LocalizedStringResource { self == .none ? "Cities" : "Countries" }
}

struct PlacesGroup: Identifiable {
    enum Header: Hashable {
        case country(String), unknownCountry
    }
    let id: String
    let header: Header?
    var places: [AssetResponse]
}

struct PlacesArrangement {
    var groupBy = PlacesGroupBy.none

    func groups(_ places: [AssetResponse], matching term: String = "",
                additionalMatch: (AssetResponse) -> Bool = { _ in false }) -> [PlacesGroup] {
        guard !places.isEmpty else { return [] }
        func matches(_ place: AssetResponse) -> Bool {
            place.exifInfo?.city?.localizedStandardContains(term) == true ||
                place.exifInfo?.country?.localizedStandardContains(term) == true || additionalMatch(place)
        }
        guard groupBy == .country else {
            let cities = term.isEmpty ? places : places.filter(matches)
            return cities.isEmpty ? [] : [PlacesGroup(id: "places", header: nil, places: cities)]
        }
        // Countries by name, places without one last.
        let countries = Dictionary(grouping: places) { place -> String? in
            place.exifInfo?.country.flatMap { $0.isEmpty ? nil : $0 }
        }
        // Match a country by its name or a city in it. Keep its full cover, count and contents.
        return countries.filter { country, members in
            term.isEmpty || members.contains(where: matches) ||
                (country == nil && String(localized: "Unknown Country").localizedStandardContains(term))
        }.sorted { a, b in
            switch (a.key, b.key) {
            case let (x?, y?): x.localizedCompare(y) == .orderedAscending
            case (_?, nil): true
            default: false
            }
        }
        .map { country, members in
            // Dictionary grouping keeps each group's elements in the server's order.
            PlacesGroup(id: country.map { "country-\($0)" } ?? "country-unknown",
                        header: country.map { .country($0) } ?? .unknownCountry, places: members)
        }
    }
}
