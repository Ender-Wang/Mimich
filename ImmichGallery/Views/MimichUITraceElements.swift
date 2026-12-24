import SwiftUI

enum MimichUIElement: String, CaseIterable {
    case photosTab, videosTab, albumsTab, mapTab, libraryTab, searchTab
    case historyBack, account, thumbnail, favorite, dateStop
    case photosScope, timelineGrouping, timelineOptions, gridInfo, thumbnailSize, thumbnailCrop
    case searchField, searchCollapse, searchMode, searchFilter, searchPicker, searchResults
    case albumScope, albumSearch, albumOptions, albumCover, newAlbum
    case peopleSearch, placesSearch, tagsSearch, foldersSearch
    case mapZoomIn, mapZoomOut, mapArea, mapFilters, mapCluster, mapTimeMachine
    case libraryRow, libraryCard, libraryShortcut
    case viewer, viewerBack, viewerPrevious, viewerNext, viewerInfo, viewerShare, viewerMore, filmstrip
    case settings, settingsPane, settingsSection, serverProxy, importWindow, importAction

    var traceIdentifier: String { "mimich.trace.\(rawValue)" }

    #if DEBUG
    static let publicIdentifiers = Dictionary(uniqueKeysWithValues: allCases.map { ($0.traceIdentifier, $0.rawValue) })
    #endif
}

extension View {
    @ViewBuilder func traceMimichElement(_ element: MimichUIElement) -> some View {
        #if DEBUG
        if MimichUITrace.isEnabled { accessibilityIdentifier(element.traceIdentifier) }
        else { self }
        #else
        self
        #endif
    }
}
