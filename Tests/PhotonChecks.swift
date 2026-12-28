import Foundation

private actor PhotonStub {
    var replies: [(Int, String)]
    var requests: [URL] = []
    init(_ replies: [(Int, String)]) { self.replies = replies }

    func send(_ url: URL) throws -> (Data, HTTPURLResponse) {
        requests.append(url)
        precondition(!replies.isEmpty, "Unexpected Photon request \(requests)")
        let (status, body) = replies.removeFirst()
        let headers = status == 429 ? ["Retry-After": "120"] : [:]
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }

    func check(_ languages: [String], host: String = "photon.komoot.io") {
        precondition(requests.count == languages.count)
        for (url, language) in zip(requests, languages) {
            precondition(url.host() == host && url.user == nil && url.password == nil)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            precondition(items.first { $0.name == "lang" }?.value == language)
            precondition(items.allSatisfy { ["lat", "lon", "lang", "limit", "osm_tag", "radius"].contains($0.name) })
        }
    }
}

@MainActor private final class PlaceCacheStub: PhotonResultCache {
    var places: [String: PlaceLocation] = [:]
    func place(for key: String) async -> PlaceLocation? { places[key] }
    func remember(_ location: PlaceLocation, for key: String) async { places[key] = location }
}

@main struct PhotonChecks {
    static let point = PlaceCoordinate(latitude: 31.12345678, longitude: 121.12345678)!
    static let road = #"{"properties":{"osm_key":"highway","name":"Road","district":"Pudong","city":"Shanghai","state":"Shanghai","country":"China","countrycode":"cn"}}"#
    static let statue = #"{"properties":{"osm_key":"historic","name":"Statue","countrycode":"CN","city":"Shanghai"},"geometry":{"type":"Point","coordinates":[121.15,31.15]}}"#
    static let park = #"{"properties":{"osm_key":"leisure","osm_value":"park","name":"Park","countrycode":"CN","extent":[121.1,31.19,121.19,31.1]}}"#
    static let garden = #"{"properties":{"osm_key":"leisure","osm_value":"garden","name":"Garden","countrycode":"CN","extent":[121.12,31.16,121.16,31.12]}}"#
    static func json(_ features: String...) -> String { "{\"features\":[\(features.joined(separator: ","))]}" }

    @MainActor static func checkVenues() async throws {
        let theatre = #"{"properties":{"name":"上海商城剧院","osm_key":"amenity","osm_value":"theatre","osm_type":"W","osm_id":123,"countrycode":"CN","extent":[121.123,31.124,121.124,31.123]},"geometry":{"type":"Point","coordinates":[121.1235,31.1235]}}"#
        try await checkComplexes(theatre: theatre)
        let outside = theatre.replacingOccurrences(of: "121.124,", with: "121.1231,")
        let foreign = theatre.replacingOccurrences(of: "CN", with: "DE")
        let campus = theatre.replacingOccurrences(of: "theatre", with: "university")
            .replacingOccurrences(of: "上海商城剧院", with: "Campus").replacingOccurrences(of: "121.124,", with: "121.130,")
        let footpath = road.replacingOccurrences(of: #"{"properties""#, with: #"{"geometry":{"type":"Point","coordinates":[121.1235,31.1235]},"properties""#)
        let alias = theatre.replacingOccurrences(of: #""osm_id":123"#, with: #""osm_id":"123""#)
            .replacingOccurrences(of: "上海商城剧院", with: "Theatre")
        let stub = PhotonStub([(200, json(footpath, campus, theatre)), (200, json(footpath)), (200, json(theatre)),
                               (200, json(road, outside, foreign)), (200, json(theatre, alias, road)), (200, json(theatre))])
        let client = PhotonPlaceLookup { try await stub.send($0) }
        client.update { $0.enabled = true; $0.endpoint = "https://private.test/geo"; $0.localCountries = ["CN"] }
        let cache = PlaceCacheStub()
        client.resultCache = cache
        let winner = try await client.lookup(point, country: "CN", allowPublic: true)
        precondition(winner?.title == "上海商城剧院" && winner?.address == "上海商城剧院 · Pudong · Shanghai · China")
        precondition(winner?.landmark == true && winner?.osmID == "W:123")
        let extra = try await client.lookup(point, country: "CN", allowPublic: true, cacheAllowed: false)
        precondition(extra == winner)
        let fallback = try await client.lookup(point, country: "CN", allowPublic: true, cacheAllowed: false)
        precondition(fallback?.title == "Pudong" && fallback?.landmark == false)
        let saved = cache.places
        let choices = try await client.candidates(at: point, country: "CN")
        precondition(choices.map(\.location.title) == ["上海商城剧院", "Road"] && choices[0].distance! < 10)
        let search = try await client.candidates(at: point, country: "CN", search: " 剧院 ")
        precondition(search.first?.id == "W:123" && saved == cache.places)
        let urls = await stub.requests
        precondition(urls.count == 6 && urls[4].path == "/geo/reverse" && urls[5].path == "/geo/api")
        precondition(urls[2].query?.contains("osm_tag") == true && urls[4].query?.contains("limit=5") == true)
        let items = URLComponents(url: urls[5], resolvingAgainstBaseURL: false)!.queryItems!
        precondition(items.contains(.init(name: "q", value: "剧院")) && items.contains(.init(name: "lang", value: "default")))
        client.update { $0.endpoint = PhotonEndpoint.standard }
        do {
            _ = try await client.candidates(at: point, country: "CN")
            preconditionFailure("Never request persistent choices from the public service")
        } catch is CancellationError {}
    }

    @MainActor static func checkComplexes(theatre: String) async throws {
        // Reproduce the concert result with synthetic coordinates. A mall can be
        // the best supported name even when nearby businesses have point names.
        let mall = #"{"properties":{"name":"上海商城","osm_type":"W","osm_id":321,"osm_key":"shop","osm_value":"mall","countrycode":"CN","district":"南京西路街道","extent":[121.1225,31.1243,121.1245,31.1227]}}"#
        let cafe = #"{"properties":{"name":"Coffee","osm_key":"amenity","osm_value":"cafe","countrycode":"CN"}}"#
        let store = #"{"properties":{"name":"Store","osm_key":"shop","osm_value":"supermarket","countrycode":"CN"}}"#
        let hotel = #"{"properties":{"name":"Hotel","osm_key":"tourism","osm_value":"hotel","countrycode":"CN"}}"#
        let outside = mall.replacingOccurrences(of: "121.1245", with: "121.1231")
        let pointOnly = mall.replacingOccurrences(of: #","extent":[121.1225,31.1243,121.1245,31.1227]"#, with: "")
        let sameBuilding = mall.replacingOccurrences(of: "121.1225,31.1243,121.1245,31.1227", with: "121.123,31.124,121.124,31.123")
        let sports = mall.replacingOccurrences(of: #""shop","osm_value":"mall""#, with: #""leisure","osm_value":"sports_centre""#)
            .replacingOccurrences(of: "上海商城", with: "Sports Centre")
        let stub = PhotonStub([(200, json(mall, store, cafe, hotel, cafe)), (200, json(outside)),
                               (200, json(sameBuilding, theatre)), (200, json(mall)), (200, json(theatre)),
                               (200, json(outside)), (200, json()), (200, json(pointOnly)),
                               (200, json(road, sports)), (503, "")])
        let client = PhotonPlaceLookup { try await stub.send($0) }
        client.update { $0.enabled = true; $0.endpoint = "https://private.test"; $0.localCountries = ["CN"] }
        let cache = PlaceCacheStub()
        client.resultCache = cache
        func resolve() async throws -> PlaceLocation? {
            try await client.lookup(point, country: "CN", allowPublic: false, forPlaceSync: true, refresh: true)
        }
        let result = try await resolve()
        precondition(result?.title == "上海商城" && result?.address == "上海商城 · 南京西路街道")
        precondition(result?.osmID == "W:321" && result?.landmark == true && cache.places.values.first == result)
        let nested = try await resolve()
        let discovered = try await resolve()
        precondition(nested?.title == "上海商城剧院" && discovered == nested)
        for _ in 0..<2 {
            let district = try await resolve()
            precondition(district?.title == "南京西路街道" && district?.landmark == false)
        }
        let retained = try await resolve()
        precondition(retained?.title == "Sports Centre")
        let requests = await stub.requests
        let items = URLComponents(url: requests[1], resolvingAgainstBaseURL: false)!.queryItems!
        precondition(items.contains(.init(name: "osm_tag", value: "shop:mall")))
    }

    @MainActor static func checkLandmarkRanking() async throws {
        func area(_ tag: String, _ name: String, extent: String = "[121.123,31.124,121.124,31.123]") -> String {
            let parts = tag.split(separator: ":")
            return #"{"properties":{"name":"\#(name)","osm_key":"\#(parts[0])","osm_value":"\#(parts[1])","countrycode":"CN","district":"District","extent":\#(extent)}}"#
        }
        let cafe = #"{"properties":{"name":"Café","osm_key":"amenity","osm_value":"cafe","countrycode":"CN"},"geometry":{"type":"Point","coordinates":[121.1235,31.1235]}}"#
        let types = ["aeroway:aerodrome", "aeroway:terminal", "railway:station", "amenity:ferry_terminal",
                     "amenity:place_of_worship", "building:temple", "building:church", "building:mosque", "building:shrine",
                     "amenity:cinema", "amenity:library", "amenity:theatre", "building:opera_house",
                     "historic:archaeological_site", "historic:ruins", "historic:building", "boundary:national_park",
                     "leisure:garden", "tourism:viewpoint", "natural:beach", "leisure:resort",
                     "leisure:amusement_arcade", "leisure:water_park"]
        for tag in types {
            let data = Data(json(cafe, road, area(tag, "Destination")).utf8)
            let matches = try JSONDecoder().decode(PhotonResponse.self, from: data)
            let venue = matches.enclosingVenue(at: point, country: "CN", language: "en")
            precondition(venue?.location.title == "Destination" && venue?.location.landmark == true, tag)
        }
        let museum = area("tourism:museum", "Museum")
        let library = area("amenity:library", "Library")
        let station = area("railway:station", "Station", extent: "[121.12,31.13,121.13,31.12]")
        let outside = area("amenity:cinema", "Outside", extent: "[121.124,31.124,121.125,31.123]")
        let wrong = library.replacingOccurrences(of: "CN", with: "DE")
        let stub = PhotonStub([(200, json(cafe, museum)), (200, json(cafe)), (200, json(library)),
                               (200, json(station, museum)), (200, json(outside, wrong)), (200, json()),
                               (200, json(cafe)), (503, ""), (200, json(cafe, station)), (200, json(cafe))])
        let client = PhotonPlaceLookup { try await stub.send($0) }
        client.update { $0.enabled = true; $0.endpoint = "https://private.test" }
        for title in ["Museum", "Library", "Museum", "District", "Café"] {
            let place = try await client.lookup(point, country: "CN", allowPublic: true)
            precondition(place?.title == title, "\(title) expected, got \(String(describing: place))")
        }
        client.update { $0.endpoint = PhotonEndpoint.standard }
        for title in ["Station", "Café"] {
            let place = try await client.lookup(point, country: "CN", allowPublic: true)
            precondition(place?.title == title)
        }
        let requests = await stub.requests
        precondition(requests.count == 10)
        let query = URLComponents(url: requests[2], resolvingAgainstBaseURL: false)!.queryItems!
        let tags = query.filter { $0.name == "osm_tag" }.compactMap(\.value)
        precondition(Set(types).isSubset(of: Set(tags)) && tags.count == Set(tags).count)
    }

    @MainActor static func main() async throws {
        try await checkVenues()
        try await checkLandmarkRanking()
        let cache = PlaceCacheStub()
        let provider = PhotonStub([(200, json(road)), (200, json(road)), (200, json(road))])
        let cached = PhotonPlaceLookup { try await provider.send($0) }
        cached.resultCache = cache
        cached.update { $0.enabled = true; $0.endpoint = "https://private.test"; $0.automatic = true }
        let initial = try await cached.lookup(point, allowPublic: false)
        let again = try await cached.lookup(point, allowPublic: false)
        precondition(initial != nil && initial == again && cache.places.count == 1)
        cached.update { $0.localCountries = ["JP"] }
        let unchanged = try await cached.lookup(point, country: "China", allowPublic: true)
        precondition(unchanged == initial)
        cached.update { $0.language = "fr" }
        _ = try await cached.lookup(point, country: "China", allowPublic: false)
        precondition(cache.places.count == 2)
        cached.update { $0.language = "en" }
        let reusedEnglish = try await cached.lookup(point, allowPublic: false)
        precondition(reusedEnglish == initial)
        await provider.check(["en", "fr"], host: "private.test")
        cached.update { $0.localCountries = [] }
        cached.update { $0.endpoint = PhotonEndpoint.standard }
        _ = try await cached.lookup(point, allowPublic: true)
        precondition(cache.places.count == 2)
        let privateURL = "https://example.invalid/reverse?lat=31.1234&lon=121.1234"
        let failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                              userInfo: [NSLocalizedDescriptionKey: privateURL, NSURLErrorFailingURLStringErrorKey: privateURL])
        precondition(PhotonLog.reason(failure) == "networkError code=\(NSURLErrorTimedOut)")
        precondition(PhotonLog.reason(PhotonProxyOriginError()) == "proxyOriginBlocked")
        precondition(PhotonLog.reason(CancellationError()) == "cancelled")
        for invalid in ["example", "ftp://host", "https://user@host", "https://host?q", "https://host/#foo", "https://."] {
            precondition((try? PhotonEndpoint(invalid)) == nil)
        }
        precondition(PlaceCoordinate(latitude: 0, longitude: 0) != nil)
        precondition(PlaceCoordinate(latitude: .nan, longitude: 0) == nil)
        for host in ["PHOTON.KOMOOT.IO.", "Photon.Komoot.de"] {
            let endpoint = try PhotonEndpoint("https://\(host)/reverse/")
            let publicURL = try endpoint.url(point, language: "en")
            precondition(endpoint.isPublic && publicURL.absoluteString.contains("lat=31.1235&lon=121.1235"))
        }
        let custom = try PhotonEndpoint("https://GEOCODER.test./a%2Fb/reverse/reverse/")
        let exact = try custom.url(point, language: "fr")
        precondition(exact.absoluteString == "https://geocoder.test/a%2Fb/reverse?lat=31.12345678&lon=121.12345678&lang=fr&limit=5")
        precondition(!PhotonRedirectPolicy.allows(from: exact, to: URL(string: "https://photon.komoot.de/reverse")!))
        precondition(PhotonRedirectPolicy.allows(from: exact, to: custom.base))

        let malformed = statue.replacingOccurrences(of: #""name":"Statue""#, with: #""name":"Statue","extent":[1,2,3]"#)
        let invalid = malformed.replacingOccurrences(of: "[1,2,3]", with: #""invalid""#)
        let limited = try JSONDecoder().decode(PhotonResponse.self, from: Data(json(invalid, road, road, road, road, park).utf8))
        precondition(limited.features.count == 5 && !limited.needsParkContext)
        precondition(limited.location(language: "en")?.title == "Statue")
        let oversized = park.replacingOccurrences(of: "121.1,31.19,121.19,31.1", with: "120,32,122,30")
        let elsewhere = garden.replacingOccurrences(of: "121.16", with: "121.13")
        let wrongCountry = garden.replacingOccurrences(of: "CN", with: "DE")
        let outside = garden.replacingOccurrences(of: "[121.12,", with: "[121.14,")
        let stub = PhotonStub([(200, json(road, oversized)), (200, json(statue, park, garden)), (200, json(malformed)),
                               (200, json(statue)), (200, json(elsewhere, wrongCountry, outside)),
                               (200, json(garden)), (200, json(park)), (200, json(statue)), (503, ""), (200, json())])
        let client = PhotonPlaceLookup { try await stub.send($0) }
        precondition(!client.preferences.enabled)
        let beforeOptIn = try await client.lookup(point, allowPublic: true)
        precondition(beforeOptIn == nil)
        await stub.check([])
        client.update { $0.enabled = true }
        let skipped = try await client.lookup(point, allowPublic: false)
        precondition(skipped == nil)
        let address = try await client.lookup(point, allowPublic: true)
        precondition(address?.title == "Pudong" && address?.address == "Pudong · Shanghai · China")
        for title in ["Statue · Garden", "Statue", "Statue", "Garden · Park", "Statue"] {
            let result = try await client.lookup(point, allowPublic: true)
            precondition(result?.title == title, "\(String(describing: result))")
        }
        let none = try await client.lookup(point, allowPublic: true)
        precondition(none == nil)
        await stub.check(Array(repeating: "en", count: 10))

        let local = #"{"properties":{"city":"上海","country":"中国","countrycode":"CN"}}"#
        let languages = PhotonStub([(200, json(road)), (200, json(local)), (200, json(local)),
                                    (200, json(local)), (200, json(road))])
        let localized = PhotonPlaceLookup { try await languages.send($0) }
        localized.update {
            $0.enabled = true
            $0.localCountries.insert("CN")
        }
        for country in [nil, "China"] {
            let result = try await localized.lookup(point, country: country, allowPublic: true)
            precondition(result?.address == "上海 · 中国")
        }
        localized.update { $0.language = "fr" }
        let overridden = try await localized.lookup(point, country: "CN", allowPublic: true)
        precondition(overridden?.language == "default")
        localized.update { $0.localCountries.remove("CN") }
        let restored = try await localized.lookup(point, country: "CN", allowPublic: true)
        precondition(restored?.language == "fr")
        await languages.check(["en", "default", "default", "default", "fr"])

        let name = "PhotonChecks." + UUID().uuidString
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        store.set("https://old.invalid", forKey: "mimich.photon.endpoint")
        store.set(true, forKey: "mimich.photon.automatic")
        PhotonPlaceLookup.adoptLegacyPreferences(accounts: ["old"], defaults: store)
        PhotonPlaceLookup.adoptLegacyPreferences(accounts: ["old", "a"], defaults: store)
        let offline: PhotonPlaceLookup.Transport = { _ in preconditionFailure("Unexpected network request") }
        let old = PhotonPlaceLookup(account: "old", defaults: store, transport: offline)
        precondition(!old.preferences.enabled && old.preferences.endpoint == "https://old.invalid" && old.preferences.automatic)
        let beforeSwitch = Data(#"{"endpoint":"https://old.invalid","language":"fr","localCountries":["CN"],"automatic":true}"#.utf8)
        let restoredSettings = try JSONDecoder().decode(PhotonPreferences.self, from: beforeSwitch)
        precondition(!restoredSettings.enabled && restoredSettings.endpoint == "https://old.invalid")
        precondition(restoredSettings.language == "fr" && restoredSettings.localCountries == ["CN"] && restoredSettings.automatic)
        old.update { $0.enabled = true }
        precondition(PhotonPlaceLookup(account: "old", defaults: store, transport: offline).preferences.enabled)
        old.update { $0.enabled = false }
        let disabled = PhotonPlaceLookup(account: "old", defaults: store, transport: offline)
        precondition(!disabled.preferences.enabled)
        for allowPublic in [true, false] {
            let result = try await disabled.lookup(point, allowPublic: allowPublic)
            precondition(result == nil)
        }
        do {
            try await disabled.testAndSave(endpoint: PhotonEndpoint.standard)
            preconditionFailure("A disabled account tested a server")
        } catch is CancellationError {}
        disabled.update { $0.enabled = true }
        precondition(disabled.preferences.endpoint == "https://old.invalid" && disabled.preferences.automatic)
        let server = PhotonStub([(200, json()), (200, "not JSON"), (429, "")])
        let first = PhotonPlaceLookup(account: "a", defaults: store) { try await server.send($0) }
        precondition(first.preferences == PhotonPreferences())
        first.update {
            $0.enabled = true
            $0.language = "fr"
        }
        precondition(PhotonPlaceLookup(account: "a", defaults: store, transport: offline).preferences.preferredLanguage == "fr")
        try await first.testAndSave(endpoint: "https://geocoder.test/base/")
        first.update { $0.automatic = true }
        let settings = first.preferences
        do {
            try await first.testAndSave(endpoint: "https://geocoder.test/other")
            preconditionFailure("Invalid payload saved")
        } catch {}
        precondition(first.preferences == settings && settings.automatic)
        precondition(PhotonPlaceLookup(account: "a", defaults: store, transport: offline).preferences == settings)
        precondition(PhotonPlaceLookup(account: "b", defaults: store, transport: offline).preferences == PhotonPreferences())
        for _ in 0..<2 {
            do {
                _ = try await first.lookup(point, allowPublic: false)
                preconditionFailure("Expected backoff")
            } catch {}
        }
        await server.check(["fr", "fr", "fr"], host: "geocoder.test")
        first.update { $0.endpoint = "https://PHOTON.komoot.de." }
        precondition(!first.preferences.automatic)
        let blocked = try await first.lookup(point, allowPublic: false)
        precondition(blocked == nil)
        let redirect = PhotonPlaceLookup { url in
            precondition(url.host() == "private.test")
            let target = URL(string: "https://photon.komoot.io/reverse")!
            return (Data(json(road).utf8), HTTPURLResponse(url: target, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        redirect.update {
            $0.enabled = true
            $0.endpoint = "https://private.test"
        }
        do {
            _ = try await redirect.lookup(point, allowPublic: true)
            preconditionFailure("Accepted a redirect from a custom server to public Photon")
        } catch {}
        try await checkCancellation()
        print("Photon endpoint, response selection, languages, privacy, backoff and ownership passed")
    }

    @MainActor private static func checkCancellation() async throws {
        // Hold the response until both main-actor calls have entered the service.
        let (requests, arrived) = AsyncStream<URL>.makeStream()
        var iterator = requests.makeAsyncIterator()
        let (responses, release) = AsyncStream<String>.makeStream()
        let client = PhotonPlaceLookup { url in
            arrived.yield(url)
            for await body in responses {
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            throw CancellationError()
        }
        client.update { $0.enabled = true }
        let a = Task { try await client.lookup(point, allowPublic: true) }
        let b = Task { try await client.lookup(point, allowPublic: true) }
        _ = await iterator.next()
        a.cancel()
        _ = await a.result
        release.yield(json(road))
        let value = try await b.value
        precondition(value?.title == "Pudong")
        let test = Task { try await client.testAndSave(endpoint: "https://other.test") }
        let request = await iterator.next()
        precondition(request?.host() == "other.test")
        client.retire()
        release.yield(json())
        if case .success = await test.result { preconditionFailure("Retired account saved preferences") }
        precondition(client.preferences == PhotonPreferences(enabled: true))
        try await checkInFlightCancellation(disablePhoton: false)
        try await checkInFlightCancellation(disablePhoton: true)
    }

    @MainActor private static func checkInFlightCancellation(disablePhoton: Bool) async throws {
        let (starts, start) = AsyncStream<Void>.makeStream()
        let (ends, end) = AsyncStream<Void>.makeStream()
        let last = PhotonPlaceLookup { _ in
            start.yield(())
            defer { end.finish() }
            let pending = AsyncStream<Void> { _ in }
            for await _ in pending {}
            throw CancellationError()
        }
        last.update { $0.enabled = true }
        let task = Task { try await last.lookup(point, allowPublic: true) }
        var started = starts.makeAsyncIterator()
        _ = await started.next()
        if disablePhoton { last.update { $0.enabled = false } }
        else { task.cancel() }
        do {
            _ = try await task.value
            preconditionFailure("Cancelled consumer published")
        } catch is CancellationError {}
        for await _ in ends {}
    }
}
