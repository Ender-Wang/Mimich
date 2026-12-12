// Offline, hidden-window layout regression. No app, credentials or server access.
// The search-layout case in scripts/check-integration.py lists the source files for this fixture.
import AppKit
import SwiftUI

@MainActor @Observable private final class LayoutState {
    var headerHeight: CGFloat = 52
    var inspector = false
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
    @Bindable var state: LayoutState
    let reproduceOldLayout: Bool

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
        NavigationSplitView { Text("Sidebar") } detail: {
            NavigationStack {
                Group {
                    if reproduceOldLayout {
                        grid.inspector(isPresented: $state.inspector) { Text("Inspector") }
                            .safeAreaInset(edge: .top, spacing: 0) { header }
                    } else {
                        grid.gridHeader(header)
                            .inspector(isPresented: $state.inspector) { Text("Inspector") }
                    }
                }
                .navigationTitle("Search")
            }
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
        checkWindowChrome()
        checkTimelineViewport()
        for oldLayout in [true, false] {
            let state = LayoutState()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                                  styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: SearchLayoutProbe(state: state, reproduceOldLayout: oldLayout))
            window.contentView = host
            settle(host)
            if oldLayout {
                if #available(macOS 26, *) {
                    precondition(state.firstCellFrame.minY < state.headerFrame.maxY,
                                 "Regression fixture must reproduce the first row behind the controls")
                }
            } else {
                for inspector in [false, true, false] {
                    state.inspector = inspector
                    for height: CGFloat in [52, 96, 132, 52] {
                        state.headerHeight = height
                        settle(host)
                        precondition(state.firstCellFrame.width > 0)
                        precondition(abs(state.firstCellFrame.minY - state.headerFrame.maxY) < 1,
                                     "First row must start below controls, including chips and inspector")
                        precondition(abs(state.firstCellFrame.minX - state.headerFrame.minX) < 1,
                                     "First column must remain visible beside the sidebar")
                    }
                }
            }
            window.orderOut(nil)
        }
        print("Search layout checks passed: old overlap reproduced; fixed first row, changing header heights and inspector")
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

    private static func checkPrincipalPlacement() {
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
