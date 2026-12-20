// Offline, hidden-window layout regression. No app, credentials or server access.
// The search-layout case in scripts/check-integration.py lists the source files for this fixture.
import AppKit
import SwiftUI

@MainActor @Observable private final class LayoutState {
    var headerHeight: CGFloat = 52
    var headerFrame: CGRect = .zero
    var firstCellFrame: CGRect = .zero
}

@MainActor private final class ChromeFrames {
    var primary = CGRect.zero
    var secondary = CGRect.zero
}

private struct WindowChromeProbe: View {
    let frames: ChromeFrames
    let sharesNativeTitlebar: Bool

    var body: some View {
        MimmichWindowSurface(sharesNativeTitlebar: sharesNativeTitlebar) { controlsTop in
            Color.clear
                .modifier(MimmichNavigationInset {
                    Color.gray.frame(height: MimmichChromeMetrics.secondaryRowHeight)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.secondary = $0 }
                })
                .padding(.top, controlsTop + MimmichChromeMetrics.primaryRowHeight)
        } controls: {
            Color.white.frame(height: MimmichChromeMetrics.primaryRowHeight)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.primary = $0 }
        }
    }
}

@MainActor @Observable private final class TimelineFrames {
    var jump = false
    var viewport = CGRect.zero
    var date = CGRect.zero
    var tile = CGRect.zero
}

private struct TimelineChromeProbe: View {
    let frames: TimelineFrames

    var body: some View {
        MimmichWindowSurface(sharesNativeTitlebar: true) { chromeTop in
            NavigationStack { timeline(controlsTop: chromeTop + MimmichChromeMetrics.primaryRowHeight) }
        } controls: {
            Color.clear.frame(height: MimmichChromeMetrics.primaryRowHeight)
        }
    }

    private func timeline(controlsTop: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible())], spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(0..<24) { row in
                            Color.blue.frame(height: 68)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                    if row == 2 { frames.tile = $0 }
                                }
                                .id(row)
                        }
                    } header: {
                        Color.orange.frame(height: 30)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.date = $0 }
                    }
                }
            }
            .contentMargins(.top, controlsTop + MimmichChromeMetrics.secondaryRowHeight, for: .scrollContent)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.viewport = $0 }
            .onChange(of: frames.jump) { _, jump in
                if jump { proxy.scrollTo(4, anchor: .top) }
            }
        }
        .modifier(MimmichNavigationInset(overlayTop: controlsTop) {
            Color.clear.frame(height: MimmichChromeMetrics.secondaryRowHeight)
        })
    }
}

private struct SearchLayoutProbe: View {
    let state: LayoutState

    private var header: some View {
        Text("Search controls")
            .frame(maxWidth: .infinity).frame(height: state.headerHeight)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.headerFrame = $0 }
    }

    private var grid: some View {
        ZStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))]) {
                    ForEach(0..<100) { i in
                        Color.blue.frame(height: 170)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                if i == 0 { state.firstCellFrame = $0 }
                            }
                    }
                }
            }
        }
        .toolbar { Button("Grid tools") {} }
    }

    var body: some View {
        NavigationStack {
            grid.gridHeader(header)
                .navigationTitle("Search")
        }
    }
}

@main private struct SearchLayoutChecks {
    @MainActor static func settle(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
    }

    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        checkPrincipalPlacement()
        checkCatalogSearchSizing()
        checkCatalogTitle()
        checkWindowChrome()
        checkTimelineHandoff()
        checkTimelineViewport()
        let state = LayoutState()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: SearchLayoutProbe(state: state))
        window.contentView = host
        for width: CGFloat in [1100, 780, 1100] {
            window.setContentSize(CGSize(width: width, height: 700))
            for height: CGFloat in [52, 96, 132, 52] {
                state.headerHeight = height
                settle(host)
                precondition(state.firstCellFrame.width > 0)
                precondition(abs(state.firstCellFrame.minY - state.headerFrame.maxY) < 1,
                             "First row must start below the search controls and chips")
                precondition(abs(state.firstCellFrame.minX - state.headerFrame.minX) < 1,
                             "First column must stay aligned with the header")
            }
        }
        window.orderOut(nil)
        print("Search layout checks passed for changing header heights and window widths")
    }

    @MainActor private static func checkWindowChrome() {
        let frames = ChromeFrames()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 600),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.toolbarStyle = .unified
        let toolbar = NSToolbar(identifier: "WindowChromeProbe")
        for shared in [true, false] {
            let host = NSHostingView(rootView: WindowChromeProbe(frames: frames, sharesNativeTitlebar: shared))
            window.contentView = host
            for showsToolbar in [false, true, false] {
                window.toolbar = showsToolbar ? toolbar : nil
                settle(host)
                let titlebarHeight = window.frame.height - window.contentLayoutRect.maxY
                let expectedY = shared && titlebarHeight <= MimmichChromeMetrics.titlebarHeight
                    ? 0 : max(MimmichChromeMetrics.titlebarHeight, titlebarHeight)
                precondition(abs(frames.primary.minY - expectedY) < 1,
                             "The primary row must stay anchored when the window toolbar changes")
                precondition(abs(frames.secondary.minY - frames.primary.maxY) < 1,
                             "The secondary row must stay immediately below the primary row")
            }
        }
        window.orderOut(nil)
        print("Window chrome checks passed: primary and secondary rows stay aligned with and without a native toolbar")
    }

    private static func checkTimelineHandoff() {
        let days = MimmichSecondaryOptions(width: 330, selection: "days")
        for progress: CGFloat in [0, 0.25, 0.5, 0.85, 1, 0.65, 0] {
            let back = MimmichSecondaryHandoff(source: days, target: days, progress: progress, incoming: false)
            let front = MimmichSecondaryHandoff(source: days, target: days, progress: progress, incoming: true)
            precondition(!back.drawsCapsule && back.controlsOpacity == 0)
            precondition(front.drawsCapsule && front.capsuleOpacity == 1 && front.controlsOpacity == 1,
                         "Photos and Videos must draw one complete grouping bar above both sliding grids")
            let entering = MimmichSecondaryHandoff(source: nil, target: days, progress: progress, incoming: true)
            let leaving = MimmichSecondaryHandoff(source: days, target: nil, progress: progress, incoming: false)
            precondition(entering.drawsCapsule && entering.capsuleOpacity == progress)
            precondition(leaving.drawsCapsule && leaving.capsuleOpacity == 1 - progress)
        }
    }

    @MainActor private static func checkTimelineViewport() {
        let frames = TimelineFrames()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 600),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.toolbarStyle = .unifiedCompact
        let host = NSHostingView(rootView: TimelineChromeProbe(frames: frames))
        window.contentView = host
        settle(host)
        let chromeBottom = MimmichChromeMetrics.primaryRowHeight + MimmichChromeMetrics.secondaryRowHeight
        precondition(abs(frames.viewport.minY) < 1 && abs(frames.viewport.height - host.bounds.height) < 1,
                     "The timeline viewport must fill the window")
        precondition(abs(frames.date.minY - chromeBottom) < 1 && frames.tile.minY > chromeBottom,
                     "The initial timeline content must start below the control rows")
        frames.jump = true
        settle(host)
        precondition(frames.tile.maxY > 0 && frames.tile.minY < MimmichChromeMetrics.titlebarHeight,
                     "A scrolled tile must reach the window's titlebar region")
        precondition(abs(frames.date.minY - chromeBottom) < 1,
                     "The date chip must stay pinned below the control rows")
        window.orderOut(nil)
        print("Timeline viewport checks passed: scrolled tiles extend behind the chrome and the date stays pinned")
    }

    @MainActor private static func checkCatalogSearchSizing() {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.font = .preferredFont(forTextStyle: .body)
        field.cell?.usesSingleLineMode = true
        let labels: [(LocalizedStringResource, LocalizedStringResource)] = [
            ("Search Albums", "Albums"), ("Search People", "People"), ("Search Places", "Places"),
            ("Search Tags", "Tags"), ("Search Folders", "Folders"),
        ]
        for (full, compact) in labels {
            for (window, prompt) in [(1180.0, full), (780.0, compact)] {
                field.placeholderString = String(localized: prompt)
                let width = MimmichChromeMetrics.searchTextWidth(prompt)
                let pill = MimmichChromeMetrics.primaryPillHeight + MimmichChromeMetrics.catalogSearchInsets + width
                precondition(width >= field.cell!.cellSize.width, "The complete placeholder must fit in the editor")
                precondition(pill <= MimmichChromeMetrics.pageLeadingWidth(windowWidth: window), "Search must fit before the tabs")
            }
        }
    }

    private static func checkCatalogTitle() {
        let height = MimmichChromeMetrics.primaryPillHeight
        let gap = MimmichChromeMetrics.pillClusterInset
        let afterBack: CGFloat = 134
        func slot(_ width: CGFloat, tabs: CGFloat) -> CGRect {
            let tools = CGRect(x: afterBack, y: 7, width: width, height: height)
            return MimmichChromeMetrics.titleSlot(after: tools, before: tabs)
        }
        func opacity(_ width: CGFloat, tabs: CGFloat) -> CGFloat {
            MimmichChromeMetrics.catalogTitleOpacity(available: slot(width, tabs: tabs).width, titleWidth: 67,
                                                     toolsWidth: width, expandedSearchWidth: 144)
        }
        precondition(slot(0, tabs: 400).minX == afterBack, "Memories must not reserve a search button")
        for width in stride(from: height, through: 144, by: 2) {
            let title = slot(width, tabs: 400)
            precondition(title.minX == afterBack + width + gap && title.maxX == 400 - gap)
            precondition(title.minY == 7 && title.height == height)
            precondition(opacity(width, tabs: 400) == 1)
        }
        let widths: [CGFloat] = [height, 46, 60, 96, 144, 96, 60, 46, height]
        let fade = widths.map { opacity($0, tabs: 265) }
        precondition(fade.first == 1 && fade[1] > 0 && fade[1] < 1 && fade[4] == 0)
        precondition(fade.elementsEqual(fade.reversed()), "Closing search must retrace the same fade")
        for tabs in stride(from: CGFloat(240), through: 400, by: 1) {
            precondition(opacity(height, tabs: tabs) == 1)
            precondition(opacity(144, tabs: tabs) == (slot(144, tabs: tabs).width >= 67 ? 1 : 0),
                         "A settled title must be fully legible or hidden")
        }
    }

    private static func checkPrincipalPlacement() {
        for window: CGFloat in [780, 800, 849, 850, 1024] {
            let leading = MimmichChromeMetrics.pageLeadingWidth(windowWidth: window) + MimmichChromeMetrics.backControlInset
            let trailing = MimmichChromeMetrics.pageActionWidth(windowWidth: window) + MimmichChromeMetrics.pillClusterInset
            let actions = 4 * MimmichChromeMetrics.primaryControlHeight + 3 * MimmichChromeMetrics.viewerToolSpacing(windowWidth: window)
            precondition(actions + 2 * MimmichChromeMetrics.pillVerticalInset <= trailing + MimmichChromeMetrics.primaryPillHeight,
                         "All four viewer controls must fit when the account button disappears")

            let limit = MimmichPrimaryPlacement.nativeTabWidthLimit(windowWidth: window, count: 6, gaps: 23,
                                                                   minimumSearchWidth: 136, leadingExtra: leading, trailingExtra: trailing)
            let tab = min(64, limit)
            let expanded = MimmichPrimaryPlacement(nativeWindowWidth: window, collapsed: 6 * tab + 23,
                                                    requestedSearchWidth: 178 - tab, leadingExtra: leading, trailingExtra: trailing)
            precondition(tab + expanded.searchWidth >= 136 - 0.001, "Toolbar actions must leave room for expanded Search")
        }

        for window: CGFloat in [780, 1024, 1264] {
            for tab: CGFloat in [48, 64] {
                let collapsed = 6 * tab + 23
                let requestedSearchWidth = 178 - tab
                let slot = MimmichPrimaryPlacement.nativeSlotWidth(windowWidth: window, collapsed: collapsed)
                let compact = MimmichPrimaryPlacement(nativeWindowWidth: window, collapsed: collapsed, requestedSearchWidth: 0)
                let expanded = MimmichPrimaryPlacement(nativeWindowWidth: window, collapsed: collapsed, requestedSearchWidth: requestedSearchWidth)
                precondition(expanded.leading == compact.leading && expanded.searchWidth == requestedSearchWidth)
                precondition(expanded.leading + expanded.width <= slot)
                let floating = MimmichPrimaryPlacement(available: window, collapsed: collapsed, requestedSearchWidth: 0)
                let floatingExpanded = MimmichPrimaryPlacement(available: window, collapsed: collapsed, requestedSearchWidth: requestedSearchWidth)
                precondition(floating.leading == floatingExpanded.leading && floatingExpanded.searchWidth > 0)
                precondition(floatingExpanded.searchWidth <= requestedSearchWidth)
                if window > 780 { precondition(floatingExpanded.searchWidth == requestedSearchWidth) }
                precondition(floatingExpanded.leading + floatingExpanded.width <= window - 80)
            }
        }
        print("Principal placement checks passed: Search expands with the other tabs anchored")
    }
}
