import SwiftUI

struct MacWindowRoot: View {
    let app: AppModel
    @AppStorage(MimichAppearance.key) private var appearance = MimichAppearance.system
    var body: some View {
        Group {
            if let services = app.services {
                MacSignedInWindow(services: services)
                    .id(ObjectIdentifier(services))
            } else {
                RootView().background(LibraryWindowReader())
            }
        }
        .preferredColorScheme(appearance.scheme)
        .containerBackground(.regularMaterial, for: .window)
        .modifier(AccountChrome())
    }
}

struct MacSignedInWindow: View {
    let services: AccountServices
    @State private var session: LibrarySession?
    private var destination: SidebarItem {
        MacIntegrationRouter.shared.destination?.page ?? services.openingPage ?? .library
    }
    var body: some View {
        Group {
            if let session {
                MainView(initialPage: destination)
                    .environment(session)
                    .background(LibraryWindowReader { [weak session] in session?.macWindow = $0 })
            } else { LibraryLaunchView() }
        }
        .task {
            guard session == nil else { return }
            let window = LibrarySession(services: services)
            session = window
            // Give the opening Photos grid first use of the connection before indexing.
            if destination == .library {
                await window.gridModel(for: .library).loadIfNeeded()
            }
            if let index = services.libraryIndex {
                index.background.start(services: services, lease: index.lease)
            }
        }
    }
}

/// Verification changes the data provider, never the navigation or page hierarchy.
struct LibraryLaunchView: View {
    @Environment(AppModel.self) private var app
    var launch: AppModel.CatalogLaunch? = nil
    @State private var session: LibrarySession?

    var body: some View {
        Group {
            if let session, let catalog = session.services.catalog {
                MainView()
                    .environment(session)
                    .background(LibraryWindowReader { [weak session] in session?.macWindow = $0 })
                    .task(id: app.offlineLaunch?.snapshot.directory) {
                        if !catalog.savedOnly { await catalog.attach(app.offlineLaunch) }
                    }
                    .onDisappear { session.endSession() }
            } else {
                LibraryLoadingSurface()
            }
        }
        .task(id: launch?.lease.id) {
            guard let launch, launch.lease.valid, session == nil else { return }
            let services = AccountServices(catalog: launch)
            if launch.snapshotOnly { await services.catalog?.attach(app.offlineLaunch) }
            guard launch.lease.valid, !Task.isCancelled else { return }
            session = LibrarySession(services: services)
        }
    }
}

/// Reserve the same native toolbar slots while neither data source is ready.
private struct LibraryLoadingSurface: View {
    @AppStorage(MimichTabStyle.key) private var style = MimichTabStyle.iconAndText
    @State private var width: CGFloat = 780
    @State private var search = SearchFieldModel()

    var body: some View {
        let destination = MimichTab(item: MacIntegrationRouter.shared.destination?.page ?? .library)
        let layout = MimichChromeMetrics.ToolbarLayout(windowWidth: width, preferredTabWidth: style.tabWidth,
                                                       count: CGFloat(MimichTab.allCases.count), gaps: MimichTabStyle.gaps,
                                                       hasIndex: true, needsBackAndTools: false)
        let placement = layout.placement(expanded: false)
        MimichWindowSurface(sharesNativeTitlebar: true) { top in
            TimelineLoadingView()
                .padding(.top, top + style.rowHeight + MimichChromeMetrics.secondaryRowHeight)
        } controls: {
            EmptyView()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar(id: mimichWindowToolbarID) {
            mimichWindowToolbarItem(id: "windowTabs", placement: .principal) {
                MimichPrimaryTabs(style: style, activeTab: destination, tabWidth: layout.tabWidth,
                                  searchWidth: placement.searchWidth, search: search, expanded: false, choose: { _ in })
                    .frame(width: placement.width, alignment: .leading)
                    .padding(.leading, placement.leading)
                    .frame(width: layout.slotWidth, height: 47, alignment: .leading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .clipped()
            }
            mimichWindowToolbarItem(id: "pageLeading", placement: .navigation) {
                Color.clear.frame(width: layout.leadingExtra, height: MimichChromeMetrics.primaryPillHeight)
            }
            mimichWindowToolbarItem(id: "pageActions", placement: .primaryAction) {
                Color.clear.frame(width: layout.trailingWidth, height: MimichChromeMetrics.primaryPillHeight)
                    .padding(.trailing, MimichChromeMetrics.toolbarTrailingPadding)
            }
        }
    }
}

private extension MacIntegrationRouter.Destination {
    var page: SidebarItem {
        switch self {
        case .album(let id): .album(id)
        case .search: .search
        case .widget: .library
        }
    }
}

private struct LibraryWindowReader: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void = { _ in }
    func makeNSView(context: Context) -> ReaderView { ReaderView(onWindow: onWindow) }
    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        let onWindow: (NSWindow?) -> Void
        init(onWindow: @escaping (NSWindow?) -> Void) { self.onWindow = onWindow; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.tabbingMode = .disallowed
            onWindow(window)
        }
    }
}

final class MacIntegrationLifecycle: NSObject, NSApplicationDelegate {
    private var cleanupTimer: Timer?

    /// Clicks on the desktop widget arrive as `mimich://` URLs. Handling the Apple event
    /// directly stops SwiftUI from opening an extra library window for every click.
    func applicationWillFinishLaunching(_ notification: Notification) {
        installDockIcon()
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @MainActor private func installDockIcon() {
        // Set the bundled artwork directly so the Dock displays its transparent silhouette.
        guard let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let url = Bundle.main.url(forResource: name, withExtension: name.hasSuffix(".icns") ? nil : "icns"),
              let image = NSImage(contentsOf: url) else { return }
        NSApp.applicationIconImage = image
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue else { return }
        // Crosslink: links from other Immich apps, read and checked when the app shows them.
        if text.lowercased().hasPrefix(Crosslink.scheme + ":") {
            MainActor.assumeIsolated { MacIntegrationRouter.shared.crosslinks.append(text) }
            return
        }
        guard let url = URL(string: text), let link = WidgetFeed.Link(url) else { return }
        MainActor.assumeIsolated { MacIntegrationRouter.shared.showLibrary(.widget(link)) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MimichUITrace.install()
        MacSelectAll.install()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MacTransferCache.prune() }
        // A widget click can launch the app without a library window, whose view would restore the account.
        Task { await MacIntegrationRouter.shared.app?.restore() } // Widget
        AppUpdater.shared.checkAtLaunch() // Updates
    }
    func applicationWillTerminate(_ notification: Notification) {
        MimichUITrace.uninstall()
        MacTransferCache.prune()
        LockedFolderMedia.sweep()
    }
}
