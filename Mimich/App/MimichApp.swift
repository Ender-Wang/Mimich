import SwiftUI

@main
struct MimichApp: App {
    @NSApplicationDelegateAdaptor(MacIntegrationLifecycle.self) private var lifecycle
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var indexTimer: Task<Void, Never>?
    @Environment(\.openWindow) private var openWindow

    init() {
        MacTransferCache.prune() // MacIntegration
        SharingTemporaryFiles.sweep() // Sharing
        Task.detached { UploadMultipart.sweepStale() } // Upload
        ViewerState.pruneClipboard() // Viewer
        LockedFolderMedia.sweep() // Explore
    }

    var body: some Scene {
        Window("Mimich", id: "library") {
            MacWindowRoot(app: app)
                .environment(app)
                .frame(minWidth: 780, minHeight: 500)
        }
        .defaultLaunchBehavior(.presented)
        .defaultSize(width: 1280, height: 820)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .onChange(of: MacIntegrationRouter.shared.libraryRequestID, initial: true) {
            if MacIntegrationRouter.shared.libraryRequestID != nil { openWindow(id: "library") }
        }
        .onChange(of: MacIntegrationRouter.shared.crosslinks, initial: true) { openCrosslinks() } // Crosslink
        .onChange(of: app.services.map(ObjectIdentifier.init)) {
            CrosslinkReceiver.accountChanged() // Crosslink: links of the account before are dropped
            openCrosslinks()
        }
        // Observe the whole app so moving between its windows doesn't restart the clock.
        .onChange(of: scenePhase == .active ? app.services.map(ObjectIdentifier.init) : nil, initial: true) { _, account in
            indexTimer?.cancel()
            indexTimer = nil
            guard account != nil, let sync = app.services?.libraryIndex?.background else { return }
            sync.refresh(.activation)
            indexTimer = Task { [weak sync] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15 * 60)) }
                    catch { return }
                    guard !Task.isCancelled, let sync else { return }
                    sync.refresh(.periodic)
                }
            }
        }
        .commands { AppCommands(app: app); AdminCommands(app: app); UploadCommands(app: app); ViewerCommands(); UpdateCommands(updater: .shared) }

        AdminScene(app: app) // Admin

        WidgetPhotoScene(app: app) // Widget

        Window("Import Progress", id: "import-progress") {
            if let services = app.services {
                UploadProgressView(queue: services.upload, albums: services.albums.filter { $0.canEdit(services.user?.id) })
                    .id(services.cacheUserID)
            } else {
                ContentUnavailableView("Sign In to Import", systemImage: "square.and.arrow.up")
            }
        }
        .defaultSize(width: 420, height: 400)

        Settings {
            AccountSettingsTabs() // Account
                .environment(app)
        }
    }

    // Crosslink: links wait until the app knows whether it is signed in.
    private func openCrosslinks() {
        let router = MacIntegrationRouter.shared
        guard !router.crosslinks.isEmpty else { return }
        if case .launching = app.phase {
            Task { try? await Task.sleep(for: .milliseconds(300)); openCrosslinks() }
            return
        }
        let links = router.crosslinks
        router.crosslinks.removeAll()
        for link in links {
            CrosslinkReceiver.open(link, app: app) { openWindow(id: "library") }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        Group {
            if let launch = app.catalogLaunch {
                LibraryLaunchView(launch: launch)
                    .id(launch.lease.id)
            } else {
                switch app.phase {
                case .launching, .signedIn: LibraryLaunchView()
                case .signedOut: LoginView()
                }
            }
        }
        .task { await app.restore() }
    }
}

/// Kept inside the split view's detail column so native sidebar safe areas stay intact.
struct AccountPasswordBanner: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var changingPassword = false

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            if app.services?.requiresPasswordChange == true {
                HStack {
                    Text("Your server asks you to change your password.")
                    Button("Change Password…") { changingPassword = true }
                }.padding(8).frame(maxWidth: .infinity).background(.bar)
            }
        }
        .onChange(of: app.services.map(ObjectIdentifier.init)) { changingPassword = false }
        .sheet(isPresented: $changingPassword, onDismiss: { changingPassword = false }) {
            if let services = app.services {
                VStack {
                    Form { AccountSecurityView(session: services) }
                        .formStyle(.grouped)
                        .suppressHoverWhileScrolling()
                    Button("Done") { changingPassword = false }.padding()
                }.frame(width: 640, height: 650)
            }
        }
    }
}

struct AccountChrome: ViewModifier {
    @Environment(AppModel.self) private var app
    func body(content: Content) -> some View {
        content
            .alert("Account Error", isPresented: Binding(get: { app.accountError != nil }, set: { if !$0 { app.accountError = nil } })) {
                Button("OK") { app.accountError = nil }
            } message: { Text(app.accountError ?? "") }
    }
}

// MARK: - Menu commands

struct SearchActions {
    var find: () -> Void
    var filters: () -> Void
}

extension EnvironmentValues {
    /// Replaces a grid's empty-page message with a quieter note (a folder that holds only subfolders).
    @Entry var gridEmptyNote: LocalizedStringKey?
}

extension FocusedValues {
    @Entry var searchActions: SearchActions?
    @Entry var librarySession: LibrarySession?
    @Entry var pageNavigation: PageNavigation?
    @Entry var gridModel: AssetGridModel?
    @Entry var lockedFolderAction: LockedFolderAction?
    @Entry var gridColumnZoom: GridMetrics.ColumnZoom?
    /// Library's Years, Months and All Photos, while Library is shown.
    @Entry var libraryMode: Binding<LibraryMode>?
    /// While a photo is open, on a server that finds faces.
    @Entry var faceNamesAvailable: Bool?
    /// While a photo is open: ⌘+ and ⌘− zoom it rather than the grid behind it.
    @Entry var photoZoom: PhotoZoomAction?
}

struct AppCommands: Commands {
    let app: AppModel
    @FocusedValue(\.searchActions) private var searchActions
    @FocusedValue(\.pageNavigation) private var pageNavigation
    @FocusedValue(\.gridModel) private var grid
    @FocusedValue(\.lockedFolderAction) private var lockFolder
    @FocusedValue(\.gridColumnZoom) private var gridColumnZoom
    @FocusedValue(\.libraryMode) private var libraryMode
    @FocusedValue(\.faceNamesAvailable) private var faceNamesAvailable
    @FocusedValue(\.photoZoom) private var photoZoom
    @AppStorage(PhotoFaces.shownKey) private var faceNamesShown = false
    @FocusedValue(\.librarySession) private var session
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @AppStorage(GridMetrics.aspectRatioKey) private var aspectRatio = false
    @State private var viewerContext = ViewerCommandContext.shared
    private var infoGrid: AssetGridModel? { viewerContext.presentation?.model ?? grid }

    /// Timeline grouping, with Photos' ⌘1, ⌘2 and ⌘3.
    private func libraryModeItem(_ mode: LibraryMode, key: KeyEquivalent) -> some View {
        Toggle(isOn: Binding(get: { libraryMode?.wrappedValue == mode }, set: { _ in libraryMode?.wrappedValue = mode })) {
            Text(mode.title)
        }
        .keyboardShortcut(key, modifiers: .command)
        .disabled(libraryMode == nil || grid?.viewerID != nil)
    }

    var body: some Commands {
        CommandMenu("Go") {
            Button("Back") {
                pageNavigation?.goBack()
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(pageNavigation?.canGoBack != true || grid?.viewerID != nil)
            Divider()
            ForEach(MimichTab.allCases) { tab in
                Button {
                    pageNavigation?.select(tab.destination)
                } label: {
                    Label { Text(tab.title) } icon: { Image(systemName: tab.symbol) }
                }
                .disabled(pageNavigation == nil)
            }
            Menu("Utilities") {
                Button("Tags") { pageNavigation?.select(.explore(.tags)) }
                Button("Folders") { pageNavigation?.select(.explore(.folders)) }
                Button("Duplicates") { pageNavigation?.select(.duplicates) }
                Button("Large Files") { pageNavigation?.select(.largeFiles) }
                Button("Assign Location") { pageNavigation?.select(.geolocation) }
                Button("Locked Folder") { pageNavigation?.select(.explore(.locked)) }
                Button("Lock Folder") { lockFolder?.lock() }
                    .keyboardShortcut("l", modifiers: [.command, .control])
                    .disabled(lockFolder == nil)
            }
            .disabled(pageNavigation == nil)
        }

        CommandGroup(after: .appSettings) {
            if session != nil {
                if app.entries.count > 1 { // Account: reachable while the sidebar is hidden.
                    Menu("Switch Account") {
                        ForEach(app.entries) { entry in
                            Button("\(entry.email) · \(entry.account.serverURL.host() ?? "")") {
                                Task {
                                    do { try await app.switchAccount(entry) }
                                    catch { app.accountError = error.localizedDescription }
                                }
                            }.disabled(app.currentAccountID == entry.id || app.switching)
                        }
                    }
                }
                Button("Sign Out…") { Task { await app.signOut() } }
            }
        }

        CommandGroup(replacing: .newItem) {
            Button("New Album…") { session?.albumActions.newAlbum() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(session == nil)
        } // Albums

        CommandGroup(after: .importExport) {
            let hasDownloadTarget = grid.map { $0.viewerID != nil || !$0.selection.isEmpty } ?? false
            Button("Download", systemImage: "arrow.down.to.line") {
                if let grid { DownloadOptions.download(grid.downloadItems, from: grid, session: grid.session ?? session) }
            }
            .disabled(!hasDownloadTarget || grid?.session?.services.catalog != nil || grid?.source == .locked || grid?.source == .trash)
            Button("Download with Options…", systemImage: "arrow.down.circle") {
                if let grid { DownloadOptions.download(grid.downloadItems, from: grid, session: grid.session ?? session, withOptions: true) }
            }
            .disabled(!hasDownloadTarget || grid?.session?.services.catalog != nil || grid?.source == .locked || grid?.source == .trash)
            Button("Export Unmodified Original…") {
                if let grid { Exporter.exportOriginals(grid.downloadItems.map(\.id), from: grid, session: grid.session ?? session) }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!hasDownloadTarget || grid?.session?.services.catalog != nil)
        }

        CommandGroup(after: .textEditing) {
            Button("Find") {
                searchActions?.find()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(searchActions == nil)
            Button("Search Filters…") { searchActions?.filters() }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(searchActions == nil)
        }

        CommandGroup(after: .pasteboard) {
            Button("Select All Photos") { grid?.selectAll() }
                .keyboardShortcut("a", modifiers: .command)
                .disabled(grid == nil || grid?.viewerID != nil)
            Button("Deselect All") { grid?.endSelection() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(grid.map { $0.selection.isEmpty || $0.viewerID != nil } ?? true)
        }

        CommandGroup(before: .sidebar) {
            libraryModeItem(.years, key: "1")
            libraryModeItem(.months, key: "2")
            libraryModeItem(.days, key: "3")
            Button("Weeks") { libraryMode?.wrappedValue = .weeks }
                .disabled(libraryMode == nil || grid?.viewerID != nil)
            Divider()
            // The grid's size, so not while a photo hides the grid; the photo has its own buttons.
            // With a photo open, the photo zooms, as in Photos; the grid behind it doesn't. Not with a video open.
            Button("Zoom In") {
                if let photoZoom { photoZoom.zoom(.zoomIn) }
                else if let gridColumnZoom { thumbnailSize = gridColumnZoom.steppedSize(.zoomIn, from: thumbnailSize) }
            }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(photoZoom == nil && (grid?.viewerID != nil || gridColumnZoom == nil))
            Button("Zoom Out") {
                if let photoZoom { photoZoom.zoom(.zoomOut) }
                else if let gridColumnZoom { thumbnailSize = gridColumnZoom.steppedSize(.zoomOut, from: thumbnailSize) }
            }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(photoZoom == nil && (grid?.viewerID != nil || gridColumnZoom == nil))
            Button(aspectRatio ? "Show Square Photos" : "Show Aspect Ratio") { aspectRatio.toggle() }
            Divider()
            Button("Refresh") {
                if let session = session {
                    session.metadata.revision += 1
                    session.invalidateGrids()
                }
                if let grid { Task { await grid.reload() } }
            }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(grid == nil)
            Divider()
            Button(faceNamesShown ? "Hide Face Names" : "Show Face Names") { faceNamesShown.toggle() } // Photos' View menu
                .disabled(faceNamesAvailable != true)
            Button(infoGrid?.infoAnchor != nil ? "Hide Info" : "Show Info") {
                guard let infoGrid else { return }
                let anchor: AssetGridModel.InfoAnchor = infoGrid.viewerID == nil ? .grid : .viewer
                infoGrid.toggleInfo(at: viewerContext.presentation != nil ? .fullScreen : anchor)
            }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(infoGrid?.currentAssetID == nil)
            Divider()
        }

        CommandMenu("Image") {
            // A Locked Folder grid has its own session, with its own client.
            if let session = grid?.session ?? session {
                let metadataIDs = grid?.viewerID.map { [$0] } ?? Array(grid?.selection ?? [])
                MetadataActions(ids: metadataIDs, canEditImage: true, placement: .menuBar)
                    .environment(session)
                    .disabled(grid?.canMutate(metadataIDs) != true || session.metadata.busy)
                if let grid { PlaceNameAction(model: grid, ids: metadataIDs) }
                Divider()
            }
            let ids = grid?.viewerID.map { [$0] } ?? grid?.selectedItems.map(\.id) ?? []
            if grid?.source == .locked {
                Button("Remove from Locked Folder") { if let grid { Task { await grid.removeFromLockedFolder(ids) } } }
                    .disabled(grid?.canMutate(ids) != true) // Explore
            } else {
                if let session = session { AlbumSelectionMenu(session: session, model: grid, ids: ids, menuBarShortcuts: true) } // Albums
                if session != nil, grid?.source != .trash { WidgetChosenMenuItem(ids: ids) } // Widget
                Button("Move to Locked Folder") { if let grid { Task { await grid.moveToLockedFolder(ids) } } }
                    .disabled(ids.isEmpty || grid?.canMutate(ids) != true) // Explore
            }
            // "." and ⌘⌫ are handled by the grid/viewer so they don't steal keys from text fields.
            Button("Favorite (.)") { if let grid { Task { await grid.toggleFavorite(ids) } } }
                .disabled(grid?.canMutate(ids) != true)
            if grid?.source == .archive {
                Button("Unarchive") { if let grid { Task { await grid.setArchived(ids, false) } } }
                    .keyboardShortcut("l", modifiers: .command)
                    .disabled(grid?.canMutate(ids) != true)
            } else if grid?.source != .locked {
                Button(String(localized: "Archive Selected Photos")) { if let grid { Task { await grid.setArchived(ids, true) } } }
                    .keyboardShortcut("l", modifiers: .command) // Photos' Hide
                    .disabled(ids.isEmpty || grid?.canMutate(ids) != true)
            }
        }
    }
}
