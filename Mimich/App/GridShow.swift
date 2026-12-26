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
