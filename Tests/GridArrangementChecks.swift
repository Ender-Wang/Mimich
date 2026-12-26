import Foundation

/// Grid pages: view options become server filters with independent presentation choices.
@main struct GridArrangementChecks {
    private static func checkGridContentIdentity() {
        let options: [GridArrangement] = [
            .init(), .init(show: .favorites), .init(show: .withCameraInfo),
            .init(mediaType: .photos), .init(mediaType: .videos),
            .init(sortBy: .dateAdded), .init(order: .oldestFirst), .init(location: .missing)
        ]
        let grids = options.flatMap { arrangement in
            [false, true].map { GridContentID(arrangement: arrangement, naturalAspect: $0) }
        }
        precondition(Set(grids).count == grids.count, "Different result sets cannot reuse positional rows")
        precondition(grids[1] == GridContentID(arrangement: .init(), naturalAspect: true),
                     "Reapplying the same options must preserve the grid")
    }

    static func main() throws {
        let library = TimelineQuery(withPartners: true)
        checkGridContentIdentity()
        let v2 = ServerVersion(major: 2, minor: 7, patch: 5), v3 = ServerVersion(major: 3, minor: 0, patch: 0)
        precondition(!GridArrangement.supportsDateAdded(v2) && GridArrangement.supportsDateAdded(v3))
        precondition(!GridArrangement.supportsDateAdded(nil))

        // The defaults ask the server for exactly what the page asked for before.
        let plain = GridArrangement().applied(to: library, dateAdded: true)
        precondition(plain == library)
        precondition(plain.parameters["order"] == .some(nil) && plain.parameters["orderBy"] == .some(nil))

        // Favorites drop partners' photos, which the server refuses together with a favorites filter.
        let favorites = GridArrangement(show: .favorites).applied(to: library, dateAdded: true)
        precondition(favorites.isFavorite == true && favorites.withPartners == nil)

        // Oldest first and Date Added, the latter only on servers that support it.
        let added = GridArrangement(sortBy: .dateAdded, order: .oldestFirst)
        precondition(added.applied(to: library, dateAdded: true).parameters["orderBy"] == "createdAt")
        precondition(added.applied(to: library, dateAdded: true).parameters["order"] == "asc")
        precondition(added.applied(to: library, dateAdded: false).orderBy == nil)
        precondition(added.applied(to: library, dateAdded: false).order == "asc")

        // Sections: Date Taken uses the photo's own clock, Date Added the upload time in UTC.
        let taken = "2026-01-01T00:30:00.000Z", uploaded = "2025-12-31T23:30:00.000Z"
        precondition(GridArrangement().month(localDateTime: taken, createdAt: uploaded, dateAdded: true) == "2026-01")
        precondition(added.month(localDateTime: taken, createdAt: uploaded, dateAdded: true) == "2025-12")
        precondition(added.month(localDateTime: taken, createdAt: uploaded, dateAdded: false) == "2026-01")
        precondition(added.month(localDateTime: taken, createdAt: nil, dateAdded: true) == nil)

        // A page accepts only the supported ordering preferences.
        precondition(GridArrangement(page: .library) == GridArrangement())
        precondition(GridArrangement(page: .library, sortBy: .dateAdded, order: .oldestFirst) == added)
        precondition(!GridPage.favorites.offersFavoritesFilter && !GridPage.partner.offersFavoritesFilter)
        var videos = GridArrangement(page: .videos, sortBy: .dateAdded, order: .oldestFirst)
        videos.show = .favorites
        precondition(videos == GridArrangement(show: .favorites, order: .oldestFirst))
        precondition(videos.isFavorite == true && videos.assetType == nil)

        // Large Files always shows the largest first.
        var large = GridArrangement(page: .largeFiles, order: .oldestFirst)
        large.mediaType = .photos
        precondition(large == GridArrangement(mediaType: .photos) && large.isFiltered && large.assetType == "IMAGE" && large.isFavorite == nil)
        precondition(GridArrangement().assetType == nil && GridArrangement().isFavorite == nil)
        precondition(GridMediaType(rawValue: "VIDEO") == .videos)

        let libraryVideos = GridArrangement(mediaType: .videos, sortBy: .dateAdded)
        precondition(libraryVideos.searchesTimeline && libraryVideos.isFiltered)
        precondition(!libraryVideos.sortsByDateAdded(true) && added.sortsByDateAdded(true))
        precondition(libraryVideos.month(localDateTime: taken, createdAt: uploaded, dateAdded: true) == "2026-01")
        precondition([GridPage.library, .favorites, .archive, .person, .tag, .locked, .largeFiles].allSatisfy(\.offersMediaTypeFilter))
        precondition(!GridPage.videos.offersMediaTypeFilter && !GridPage.partner.offersMediaTypeFilter)

        let located = GridArrangement(page: .geolocation)
        precondition(located == GridArrangement(location: .missing) && located.hidesLocated && located.isFiltered)
        precondition(!located.searchesTimeline && !GridArrangement(page: .library).hidesLocated)
        precondition(!GridPage.geolocation.offersFavoritesFilter && !GridPage.geolocation.offersMediaTypeFilter)

        // Scope controls membership only. Both directions of each sort survive a round trip.
        precondition(GridShow.allCases == [.all, .favorites, .withCameraInfo])
        for sort in GridSortBy.allCases {
            for order in GridOrder.allCases {
                var options = GridArrangement(sortBy: sort, order: order)
                for filter in GridShow.allCases + [.all] {
                    options.show = filter
                    precondition(options.sortBy == sort && options.order == order)
                    precondition(options.isFiltered == (filter != .all))
                    let query = options.applied(to: library, dateAdded: true)
                    precondition(query.orderBy == (sort == .dateAdded ? "createdAt" : nil))
                    precondition(query.order == (order == .oldestFirst ? "asc" : nil))
                    precondition(query.isFavorite == (filter == .favorites ? true : nil))
                }
            }
        }
        let camera = GridArrangement(show: .withCameraInfo, sortBy: .dateAdded, order: .oldestFirst)
        precondition(camera.filterTitles == ["With Camera Info"])
        precondition(camera.month(localDateTime: taken, createdAt: uploaded, dateAdded: true) == "2025-12")
        precondition(GridArrangement(show: .favorites, mediaType: .videos).filterTitles == ["Favorites", "Videos"])
        precondition(located.filterTitles == ["Without Location"])

        // Clearing filters preserves the order and the underlying protected source.
        var cleared = GridArrangement(show: .withCameraInfo, mediaType: .videos, sortBy: .dateAdded, order: .oldestFirst)
        cleared.showAllItems()
        precondition(cleared == added && !cleared.isFiltered && videos.isFiltered)
        var locked = GridArrangement(mediaType: .videos)
        locked.showAllItems()
        precondition(!locked.isFiltered && locked.applied(to: TimelineQuery(visibility: "locked"), dateAdded: true).visibility == "locked")
        var everything = GridArrangement(page: .geolocation, order: .oldestFirst)
        everything.showAllItems()
        precondition(everything == GridArrangement(order: .oldestFirst) && !everything.hidesLocated && !everything.searchesTimeline)
        print("Grid view options checks passed.")
    }
}
