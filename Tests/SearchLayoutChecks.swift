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
        MimichWindowSurface(sharesNativeTitlebar: sharesNativeTitlebar) { controlsTop in
            Color.clear
                .modifier(MimichNavigationInset {
                    Color.gray.frame(height: MimichChromeMetrics.secondaryRowHeight)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.secondary = $0 }
                })
                .padding(.top, controlsTop + MimichChromeMetrics.primaryRowHeight)
        } controls: {
            Color.white.frame(height: MimichChromeMetrics.primaryRowHeight)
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
        MimichWindowSurface(sharesNativeTitlebar: true) { chromeTop in
            NavigationStack { timeline(controlsTop: chromeTop + MimichChromeMetrics.primaryRowHeight) }
        } controls: {
            Color.clear.frame(height: MimichChromeMetrics.primaryRowHeight)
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
            .contentMargins(.top, controlsTop + MimichChromeMetrics.secondaryRowHeight, for: .scrollContent)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.viewport = $0 }
            .onChange(of: frames.jump) { _, jump in
                if jump { proxy.scrollTo(4, anchor: .top) }
            }
        }
        .modifier(MimichNavigationInset(overlayTop: controlsTop) {
            Color.clear.frame(height: MimichChromeMetrics.secondaryRowHeight)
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

private struct ToolbarResizeProbe: View {
    weak var window: NSWindow?
    @State private var width: CGFloat = 780

    init(window: NSWindow) { self.window = window }

    var body: some View {
        let layout = MimichChromeMetrics.ToolbarLayout(windowWidth: width, preferredTabWidth: 64, count: 6,
                                                       gaps: 23, hasIndex: true, needsBackAndTools: false)
        Color.clear.frame(minWidth: 780, minHeight: 500)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .toolbar(removing: .title)
            .toolbar(id: mimichWindowToolbarID) {
                mimichWindowToolbarItem(id: "windowTabs", placement: .principal) {
                    Color.clear.frame(width: layout.slotWidth, height: 47)
                }
                mimichWindowToolbarItem(id: "pageLeading", placement: .navigation) {
                    Color.clear.frame(width: layout.leadingExtra, height: MimichChromeMetrics.primaryPillHeight)
                }
                mimichWindowToolbarItem(id: "pageActions", placement: .primaryAction) {
                    Color.clear.frame(width: layout.trailingWidth, height: MimichChromeMetrics.primaryPillHeight)
                        .padding(.trailing, MimichChromeMetrics.toolbarTrailingPadding)
                }
            }
            .mimichToolbarSizing(width: width) { window }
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
        checkPhotosScopeSizing()
        checkCatalogSearchSizing()
        checkCatalogTitle()
        checkWindowChrome()
        checkToolbarResize()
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

    @MainActor private static func checkToolbarResize() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.toolbarStyle = .unified
        window.contentViewController = NSHostingController(rootView: ToolbarResizeProbe(window: window))
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        // Snap between wide and centered frames with no intermediate live-resize events.
        for width: CGFloat in [1486, 1859, 1728, 1280, 1859] {
            window.setContentSize(CGSize(width: width, height: 700))
            settle(window.contentView!)
            for id in ["windowTabs", "pageLeading", "pageActions"] {
                guard let view = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == id })?.view,
                      view.window === window, let container = view.superview else {
                    preconditionFailure("\(id) overflowed after resizing to \(width)")
                }
                precondition(abs(container.frame.width - view.intrinsicContentSize.width) < 1,
                             "\(id) retained a stale width after resizing to \(width)")
            }
        }
        print("Toolbar resize checks passed")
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
                let expectedY = shared && titlebarHeight <= MimichChromeMetrics.titlebarHeight
                    ? 0 : max(MimichChromeMetrics.titlebarHeight, titlebarHeight)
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
        let days = MimichSecondaryOptions(width: 330, selection: "days")
        for progress: CGFloat in [0, 0.25, 0.5, 0.85, 1, 0.65, 0] {
            let back = MimichSecondaryHandoff(source: days, target: days, progress: progress, incoming: false)
            let front = MimichSecondaryHandoff(source: days, target: days, progress: progress, incoming: true)
            precondition(!back.drawsCapsule && back.controlsOpacity == 0)
            precondition(front.drawsCapsule && front.capsuleOpacity == 1 && front.controlsOpacity == 1,
                         "Photos and Videos must draw one complete grouping bar above both sliding grids")
            let entering = MimichSecondaryHandoff(source: nil, target: days, progress: progress, incoming: true)
            let leaving = MimichSecondaryHandoff(source: days, target: nil, progress: progress, incoming: false)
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
        let chromeBottom = MimichChromeMetrics.primaryRowHeight + MimichChromeMetrics.secondaryRowHeight
        precondition(abs(frames.viewport.minY) < 1 && abs(frames.viewport.height - host.bounds.height) < 1,
                     "The timeline viewport must fill the window")
        precondition(abs(frames.date.minY - chromeBottom) < 1 && frames.tile.minY > chromeBottom,
                     "The initial timeline content must start below the control rows")
        frames.jump = true
        settle(host)
        precondition(frames.tile.maxY > 0 && frames.tile.minY < MimichChromeMetrics.titlebarHeight,
                     "A scrolled tile must reach the window's titlebar region")
        precondition(abs(frames.date.minY - chromeBottom) < 1,
                     "The date chip must stay pinned below the control rows")
        window.orderOut(nil)
        print("Timeline viewport checks passed: scrolled tiles extend behind the chrome and the date stays pinned")
    }

    @MainActor private static func checkPhotosScopeSizing() {
        let group = MimichChromeMetrics.ToolbarLayout(windowWidth: 1280, preferredTabWidth: 64, count: 6, gaps: 23,
                                                      hasIndex: true, needsBackAndTools: false)
        let root = MimichChromeMetrics.ToolbarLayout(windowWidth: 900, preferredTabWidth: 64, count: 6, gaps: 23,
                                                    hasIndex: true, needsBackAndTools: false)
        let choices = PhotosScopeLabel.choices
        precondition(Set(choices.map(\.id)).count == GridShow.allCases.count * 2,
                     "Each scope must animate between distinct capture and upload labels")
        for choice in choices {
            let scope = String(localized: choice.scope.title)
            let expected = choice.dateAdded ? "\(scope) · \(String(localized: "Date Added"))" : scope
            precondition(String(localized: choice.title) == expected)
            let label = MimichToolbarPickerLabel(choices: choices, selection: choice, height: 38,
                                                 symbol: \.scope.symbol, title: \.title)
            let host = NSHostingController(rootView: Button {} label: { label }.buttonStyle(MimichControlStyle()))
            func width(_ proposal: CGFloat) -> CGFloat {
                host.sizeThatFits(in: CGSize(width: proposal, height: 38)).width
            }
            let full = width(1000)
            let compact = width(60)
            precondition(compact < full && full <= group.leadingExtra)
            precondition(width(group.leadingExtra) == full, "Keep the title when there is room before the tabs")
            precondition(width(full - 1) == compact, "Only reserve the icon and chevron when the title cannot fit")
            precondition(width(full) == full, "Restore the label as soon as it fits")

            // The native toolbar offers the button its current width during a scope change.
            // Reproduce that proposal directly so the check doesn't depend on frame timing.
            func toolbarWidth(_ slot: CGFloat, proposal: CGFloat) -> CGFloat {
                let item = label.environment(\.mimichLeadingToolWidth, slot)
                return NSHostingController(rootView: item).sizeThatFits(in: CGSize(width: proposal, height: 38)).width
            }
            precondition(toolbarWidth(group.leadingExtra, proposal: full - 1) == full,
                         "A growing pill must include the incoming title before the last frame")
            precondition(toolbarWidth(full - 1, proposal: 1000) == compact,
                         "A shrinking pill must respect the actual space before the tabs")
            precondition(toolbarWidth(root.leadingExtra, proposal: compact) == width(root.leadingExtra),
                         "At the root the label can use the whole leading item, including Back's space")
        }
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
                let width = MimichChromeMetrics.searchTextWidth(prompt)
                let pill = MimichChromeMetrics.primaryPillHeight + MimichChromeMetrics.catalogSearchInsets + width
                precondition(width >= field.cell!.cellSize.width, "The complete placeholder must fit in the editor")
                precondition(pill <= MimichChromeMetrics.pageLeadingWidth(windowWidth: window), "Search must fit before the tabs")
            }
        }
    }

    private static func checkCatalogTitle() {
        let height = MimichChromeMetrics.primaryPillHeight
        let gap = MimichChromeMetrics.pillClusterInset
        let afterBack: CGFloat = 134
        func slot(_ width: CGFloat, tabs: CGFloat) -> CGRect {
            let tools = CGRect(x: afterBack, y: 7, width: width, height: height)
            return MimichChromeMetrics.titleSlot(after: tools, before: tabs)
        }
        func opacity(_ width: CGFloat, tabs: CGFloat) -> CGFloat {
            MimichChromeMetrics.catalogTitleOpacity(available: slot(width, tabs: tabs).width, titleWidth: 67,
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
        for preferred: CGFloat in [48, 64] {
            for hasIndex in [false, true] {
                var previousOrigin: CGFloat?
                for window in stride(from: CGFloat(780), through: 1440, by: 1) {
                    let group = MimichChromeMetrics.ToolbarLayout(windowWidth: window, preferredTabWidth: preferred,
                                                                 count: 6, gaps: 23, hasIndex: hasIndex, needsBackAndTools: false)
                    let button = MimichChromeMetrics.primaryPillHeight + MimichChromeMetrics.pillClusterInset
                    precondition(group.inset == (hasIndex ? 2 : 1) * button, "Search must preserve the index and account buttons")
                    let actions = 4 * MimichChromeMetrics.primaryControlHeight + 3 * MimichChromeMetrics.viewerToolSpacing(windowWidth: window)
                    precondition(actions + 2 * MimichChromeMetrics.pillVerticalInset <= group.trailingWidth + 0.001,
                                 "All four viewer controls must fit when the account button disappears")
                    let right = group.trailingWidth + MimichChromeMetrics.toolbarTrailingPadding + 14
                    let left = 92 + group.leadingExtra
                    precondition(left + group.slotWidth + right <= window + 0.001, "Prevent native toolbar overflow")
                    let compact = group.placement(expanded: false)
                    let expanded = group.placement(expanded: true)
                    precondition(compact.leading == expanded.leading && compact.searchWidth == 0)
                    precondition(group.tabWidth >= 40 && group.tabWidth <= preferred)
                    precondition(group.tabWidth + expanded.searchWidth >= 136 - 0.001, "Leave room for expanded Search")
                    precondition(expanded.leading + expanded.width <= group.slotWidth + 0.001)
                    let origin = min(max(left, (window - group.slotWidth) / 2), window - right - group.slotWidth) + compact.leading
                    if let previousOrigin {
                        precondition(abs(origin - previousOrigin) <= 1.001, "One point of resizing must not jump the tabs")
                    }
                    previousOrigin = origin
                    let detail = MimichChromeMetrics.ToolbarLayout(windowWidth: window, preferredTabWidth: preferred,
                                                                  count: 6, gaps: 23, hasIndex: hasIndex, needsBackAndTools: true)
                    precondition(detail.leadingExtra >= MimichChromeMetrics.pageLeadingWidth(windowWidth: window) + button)
                    precondition(92 + detail.leadingExtra + detail.slotWidth + right <= window + 0.001)
                }
            }
        }

        for window: CGFloat in [780, 1024, 1264] {
            for tab: CGFloat in [48, 64] {
                let collapsed = 6 * tab + 23
                let requestedSearchWidth = 178 - tab
                let slot = MimichPrimaryPlacement.nativeSlotWidth(windowWidth: window, collapsed: collapsed)
                let compact = MimichPrimaryPlacement(nativeWindowWidth: window, collapsed: collapsed, requestedSearchWidth: 0)
                let expanded = MimichPrimaryPlacement(nativeWindowWidth: window, collapsed: collapsed, requestedSearchWidth: requestedSearchWidth)
                precondition(expanded.leading == compact.leading && expanded.searchWidth == requestedSearchWidth)
                precondition(expanded.leading + expanded.width <= slot)
                let floating = MimichPrimaryPlacement(available: window, collapsed: collapsed, requestedSearchWidth: 0)
                let floatingExpanded = MimichPrimaryPlacement(available: window, collapsed: collapsed, requestedSearchWidth: requestedSearchWidth)
                precondition(floating.leading == floatingExpanded.leading && floatingExpanded.searchWidth > 0)
                precondition(floatingExpanded.searchWidth <= requestedSearchWidth)
                if window > 780 { precondition(floatingExpanded.searchWidth == requestedSearchWidth) }
                precondition(floatingExpanded.leading + floatingExpanded.width <= window - 80)
            }
        }
        print("Principal placement checks passed: Search expands with the other tabs anchored")
    }
}
