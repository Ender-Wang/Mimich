import SwiftUI

/// Take a snapshot when the window opens. Only presentation settings have a disk key.
/// Write individual changes so a second window can't overwrite unrelated preferences.
@MainActor
struct BrowsePreferences {
    private let defaults: UserDefaults
    private let prefix: String

    init(account: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        prefix = "browsing.\(account)."
    }

    func read<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
        guard let raw = defaults.string(forKey: prefix + key) ?? defaults.string(forKey: key) else { return fallback }
        return T(rawValue: raw) ?? fallback
    }

    func read(_ key: String) -> Bool {
        defaults.bool(forKey: defaults.object(forKey: prefix + key) == nil ? key : prefix + key)
    }

    func save(_ key: String, _ value: Bool) { defaults.set(value, forKey: prefix + key) }

    func save<T: RawRepresentable>(_ key: String, _ value: T) where T.RawValue == String {
        defaults.set(value.rawValue, forKey: prefix + key)
    }
}

@MainActor @Observable
final class WindowBrowsing {
    let preferences: BrowsePreferences
    let library = BrowsePosition()
    let albums = BrowsePosition()
    let people = BrowsePosition()
    let places = BrowsePosition()
    let memories = BrowsePosition()
    let map = BrowsePosition()
    let tags = BrowsePosition()
    let folders = BrowsePosition()
    let search = BrowsePosition()
    let links = BrowsePosition()
    let partners = BrowsePosition()
    let workflows = BrowsePosition()
    let duplicates = BrowsePosition()
    var expandedFolders: Set<String> = []
    var expandedTags: Set<String> = []
    var savedMemories = false
    var linkFilter = SharedLinksFilter.all
    var hideExpired = false
    var placesGroup: PlacesGroupBy { didSet { preferences.save("places.groupBy", placesGroup) } }
    var heatmap: Bool { didSet { preferences.save("mimich.map.heatmap", heatmap) } }
    var placeSort: MapPlaceSort { didSet { preferences.save("mimich.map.placeSort", placeSort) } }
    var duplicateSort: DuplicatesSortBy { didSet { preferences.save("duplicates.sortBy", duplicateSort) } }
    var peopleOptions = PeopleArrangement()
    var albumFilter = AlbumsFilter.all
    var collapsedGroups = "{}"
    var albumGrouping: AlbumsGroupBy { didSet { preferences.save("albums.groupBy", albumGrouping) } }
    var groupOrder: AlbumsSortOrder { didSet { preferences.save("albums.groupOrder", groupOrder) } }
    var albumSort: AlbumsSortBy { didSet { preferences.save("albums.sortBy", albumSort) } }
    var albumOrder: AlbumsSortOrder { didSet { preferences.save("albums.sortOrder", albumOrder) } }
    private let timelineDefaults: [GridPage: GridArrangement]
    private var timelines: [GridSource: GridArrangement] = [:]
    var timelineModes: [GridSource: LibraryMode] = [:]

    init(account: String, defaults: UserDefaults = .standard) {
        let preferences = BrowsePreferences(account: account, defaults: defaults)
        self.preferences = preferences
        albumGrouping = preferences.read("albums.groupBy", .none)
        groupOrder = preferences.read("albums.groupOrder", .descending)
        albumSort = preferences.read("albums.sortBy", .mostRecentPhoto)
        albumOrder = preferences.read("albums.sortOrder", .ascending)
        placesGroup = preferences.read("places.groupBy", .none)
        heatmap = preferences.read("mimich.map.heatmap")
        placeSort = preferences.read("mimich.map.placeSort", .mostRecentItem)
        duplicateSort = preferences.read("duplicates.sortBy", .server)
        timelineDefaults = Dictionary(uniqueKeysWithValues: GridPage.allCases.map { page in
            (page, GridArrangement(page: page, sortBy: preferences.read(page.key("sortBy"), .dateTaken),
                                   order: preferences.read(page.key("order"), .newestFirst)))
        })
    }

    /// A collection owns its filters. Only its page's ordering seeds future windows.
    subscript(source: GridSource) -> GridArrangement {
        get { timelines[source] ?? source.gridPage.flatMap { timelineDefaults[$0] } ?? GridArrangement() }
        set {
            guard let page = source.gridPage else { return }
            let old = self[source]
            if old.order != newValue.order { preferences.save(page.key("order"), newValue.order) }
            if old.sortBy != newValue.sortBy { preferences.save(page.key("sortBy"), newValue.sortBy) }
            timelines[source] = newValue
        }
    }

    func discard(_ source: GridSource) {
        timelines[source] = nil
    }

    func leavePeople() {
        guard peopleOptions.withHidden else { return }
        peopleOptions.includeHidden = false
        if peopleOptions.show == .hidden { peopleOptions.show = .all }
        people.discardFiltered()
    }
}

/// Read and bind window state from controls, including toolbar popovers.
@propertyWrapper @MainActor
struct WindowValue<Value>: DynamicProperty {
    @Environment(LibrarySession.self) private var session
    private let key: ReferenceWritableKeyPath<WindowBrowsing, Value>

    init(_ key: ReferenceWritableKeyPath<WindowBrowsing, Value>) { self.key = key }

    var wrappedValue: Value {
        get { session.browsing[keyPath: key] }
        nonmutating set { session.browsing[keyPath: key] = newValue }
    }

    var projectedValue: Binding<Value> { Binding(get: { wrappedValue }, set: { wrappedValue = $0 }) }
}
