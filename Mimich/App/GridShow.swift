import Foundation

/// Mutually exclusive membership filters. Sort key and direction live in GridArrangement.
enum GridShow: String, CaseIterable, Identifiable {
    case all, favorites, withCameraInfo

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .all: "All"
        case .favorites: "Favorites"
        case .withCameraInfo: "With Camera Info"
        }
    }
}

/// The toolbar animates between stable labels, including when only the sort changes.
struct PhotosScopeLabel: Hashable, Identifiable {
    let scope: GridShow
    let dateAdded: Bool

    static let choices = GridShow.allCases.flatMap { scope in
        [Self(scope: scope, dateAdded: false), Self(scope: scope, dateAdded: true)]
    }

    var id: Self { self }

    var title: LocalizedStringResource {
        guard dateAdded else { return scope.title }
        return "\(String(localized: scope.title)) · \(String(localized: "Date Added"))"
    }
}
