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
        MacIntegrationRouter.shared.destination?.page ?? services.openingPage?.liveDestination ?? .library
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

/// The same titlebar spans cold launch, the local catalog and verification.
struct LibraryLaunchView: View {
    var launch: AppModel.CatalogLaunch? = nil
    @AppStorage(MimichTabStyle.key) private var style = MimichTabStyle.iconAndText
    @State private var width: CGFloat = 780
    @State private var savedOnly = false
    @State private var search = SearchFieldModel()
    @State private var navigationScroll = MimichNavigationScroll()
    @State private var secondaryBarOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var destination: MimichTab {
        MimichTab(item: launch?.browser.root.liveDestination ?? MacIntegrationRouter.shared.destination?.page ?? .library)
    }

    private var backStep: PageNavigation.BackStep? {
        guard let browser = launch?.browser else { return nil }
        if browser.path.count > 1 { return .path(destination.destination, depth: browser.path.count) }
        return browser.page == .search && !search.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .search : nil
    }

    private func goBack() {
        if savedOnly { savedOnly = false }
        else if backStep == .search { search.dismissResults() }
        else { launch?.browser.back() }
    }

    private func chooseTab(_ tab: MimichTab) {
        guard let browser = launch?.browser else { return }
        MimichUITrace.action(tab.traceElement)
        savedOnly = false
        browser.select(tab.localRoot)
        if browser.page == .search { search.focus() }
    }

    private func find() {
        chooseTab(.search)
        guard let browser = launch?.browser else { return }
        while browser.path.count > 1 { browser.back() }
        search.focus()
    }

    private var windowActions: CatalogNavigationActions? {
        guard launch != nil else { return nil }
        return CatalogNavigationActions(canGoBack: savedOnly || backStep != nil, back: goBack, choose: chooseTab, find: find)
    }

    private var grouping: Binding<LibraryMode>? {
        guard !savedOnly, let browser = launch?.browser, let source = browser.page.optionsSource,
              source.supportsDateGrouping else { return nil }
        return Binding(get: { browser.options.timelineModes[source] ?? .days },
                       set: { browser.options.timelineModes[source] = $0 })
    }

    var body: some View {
        let expanded = !savedOnly && launch?.browser.page == .search && search.expanded
        let docked = !savedOnly && launch?.browser.page == .search && !expanded && navigationScroll.docked(for: .search)
        let layout = MimichChromeMetrics.ToolbarLayout(windowWidth: width, preferredTabWidth: style.tabWidth,
                                                       count: CGFloat(MimichTab.allCases.count), gaps: MimichTabStyle.gaps,
                                                       hasIndex: true, needsBackAndTools: false)
        let placement = layout.placement(expanded: expanded)
        MimichWindowSurface(sharesNativeTitlebar: true) { top in
            if let launch {
                OfflineCatalogView(launch: launch, controlsTop: top + style.rowHeight, width: width,
                                   tab: destination, search: search, savedOnly: $savedOnly)
                    .environment(\.mimichNavigationScroll, navigationScroll)
                    .environment(\.mimichSecondaryBarOffset, secondaryBarOffset)
                    .modifier(PageSwipeNavigation(resolveTargets: { direction in
                        PageNavigation.swipeTargets(tab: destination, backStep: backStep, direction: direction) { $0.destination }
                    }, goBack: goBack, viewerPresented: savedOnly, chooseTab: chooseTab))
                    .id(ObjectIdentifier(launch.browser))
            } else {
                TimelineLoadingView()
                    .padding(.top, top + style.rowHeight + MimichChromeMetrics.secondaryRowHeight)
            }
        } controls: {
            EmptyView()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .focusedSceneValue(\.catalogNavigation, windowActions)
        .focusedSceneValue(\.libraryMode, grouping)
        .onChange(of: launch?.browser.page, initial: true) {
            if launch?.browser.page != .search { search.filterPopover.category = nil }
            navigationScroll.changeRoute(destination.destination)
        }
        .onChange(of: expanded) { if expanded { navigationScroll.reveal() } }
        .onChange(of: savedOnly) { navigationScroll.reveal() }
        .onChange(of: search.filterPopover.category) {
            navigationScroll.hold(search.filterPopover.category != nil, for: .search)
        }
        .onChange(of: launch.map { ObjectIdentifier($0.browser) }) {
            search = SearchFieldModel()
            savedOnly = false
        }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar(id: mimichWindowToolbarID) {
            mimichWindowToolbarItem(id: "windowTabs", placement: .principal) {
                MimichPrimaryTabs(style: style, activeTab: destination, tabWidth: layout.tabWidth,
                                  searchWidth: placement.searchWidth, search: search, expanded: expanded, choose: chooseTab)
                    .frame(width: placement.width, alignment: .leading)
                    .offset(y: docked ? -MimichChromeMetrics.dockTravel : 0)
                    .animation(reduceMotion ? nil : MimichChromeMetrics.dockAnimation, value: docked)
                    .allowsHitTesting(!docked)
                    .accessibilityHidden(docked)
                    .overlay(alignment: .leading) {
                        Color.clear.frame(width: layout.collapsedWidth, height: 1)
                            .onGeometryChange(for: CGFloat.self) { [width] proxy in
                                proxy.frame(in: .global).midX - width / 2
                            } action: { secondaryBarOffset = $0 }
                            .allowsHitTesting(false)
                        if docked, navigationScroll.toolbarDocked(for: .search) {
                            SearchFilterControls(query: $search.query, popover: search.filterPopover, showsContent: false)
                                .frame(width: layout.collapsedWidth)
                                .transition(.identity)
                        }
                    }
                    .padding(.leading, placement.leading)
                    .frame(width: layout.slotWidth, height: 47, alignment: .leading)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: expanded)
                    .allowsHitTesting(launch != nil)
                    .accessibilityHidden(launch == nil)
                    .clipped()
            }
            mimichWindowToolbarItem(id: "pageLeading", placement: .navigation) {
                ZStack(alignment: .leading) {
                    MimichBackControl(isAvailable: savedOnly || backStep != nil, action: goBack)
                        .keyboardShortcut("[", modifiers: .command)
                    if !savedOnly, let browser = launch?.browser, browser.page == .photos {
                        MimichPhotosScope(height: MimichChromeMetrics.primaryPillHeight, supportsDateAdded: true,
                                          browsing: browser.options)
                            .environment(\.mimichLeadingToolWidth, layout.leadingExtra)
                    }
                }
                .frame(width: layout.leadingExtra, height: MimichChromeMetrics.primaryPillHeight, alignment: .leading)
                .animation(reduceMotion ? nil : MimichChromeMetrics.backAnimation, value: launch?.browser.page)
                .animation(reduceMotion ? nil : MimichChromeMetrics.backAnimation, value: savedOnly)
            }
            mimichWindowToolbarItem(id: "pageActions", placement: .primaryAction) {
                HStack(spacing: MimichChromeMetrics.pillClusterInset) {
                    if let launch {
                        CatalogToolbarActions(launch: launch, width: width, savedOnly: $savedOnly)
                    }
                }
                .frame(width: layout.trailingWidth, height: MimichChromeMetrics.primaryPillHeight, alignment: .trailing)
                .padding(.trailing, MimichChromeMetrics.toolbarTrailingPadding)
            }
        }
    }
}

extension MimichTab {
    var localRoot: CatalogBrowser.Page {
        switch self {
        case .photos: .photos
        case .videos: .videos
        case .albums: .card(.albums)
        case .map: .map
        case .library: .library
        case .search: .search
        }
    }
}

private extension CatalogBrowser.Page {
    var liveDestination: SidebarItem {
        switch self {
        case .photos: .library
        case .videos: .videos
        case .map, .mapSelection: .explore(.map)
        case .library: .discovery
        case .search: .search
        case .card(let card):
            switch card {
            case .albums: .albums
            case .favorites: .favorites
            case .people: .people
            case .places: .explore(.places)
            case .tags: .explore(.tags)
            case .folders: .explore(.folders)
            case .memories: .explore(.memories)
            case .recentlyAdded, .recentlyTaken:
                .scopedTimeline(.library, GridRoute(source: card == .recentlyAdded ? .recentlyAdded : .recentlyTaken,
                                                   title: String(localized: card.title)))
            default: .discovery
            }
        case .detail(let entry):
            switch entry.source {
            case .album(let id): .album(id)
            case .person, .explore(.tag), .explore(.folder):
                .scopedTimeline(.library, GridRoute(source: entry.source, title: entry.title))
            default: Self.card(entry.card).liveDestination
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
