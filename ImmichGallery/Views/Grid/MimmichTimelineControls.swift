import AppKit
import SwiftUI

private enum PhotosScope: String, CaseIterable, Identifiable {
    case all, favorites, recentlyAdded, recentlyTaken

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .all: "All"
        case .favorites: "Favorites"
        case .recentlyAdded: "Recently Added"
        case .recentlyTaken: "Recently Taken"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .favorites: "heart"
        case .recentlyAdded: MimmichSymbol.recentlyAdded
        case .recentlyTaken: MimmichSymbol.recentlyTaken
        }
    }
}

struct MimmichPhotosScope: View {
    @Environment(\.mimmichNavigationScroll) private var navigationScroll
    let supportsDateAdded: Bool
    let height: CGFloat
    var labelWidth: CGFloat?
    @WindowValue(\.[GridSource.library]) private var options
    @State private var showingScopes = false

    var body: some View {
        Button { showingScopes.toggle() } label: {
            if let labelWidth {
                ViewThatFits(in: .horizontal) {
                    scopeLabel(withTitle: true).fixedSize()
                    scopeLabel(withTitle: false)
                }
                .frame(maxWidth: labelWidth)
            } else {
                scopeLabel(withTitle: true)
            }
        }
        .buttonStyle(MimmichControlStyle())
        .fixedSize()
        .frame(height: height)
        .mimmichPageToolGlass(interactive: true)
        .accessibilityLabel(Text(activeScope.title))
        .traceMimmichFrame("photosScope", duringPush: true)
        .traceMimmichElement(.photosScope)
        .popover(isPresented: $showingScopes, arrowEdge: .top) { scopeOptions }
        .onChange(of: showingScopes) { _, showing in
            navigationScroll?.hold(showing, for: .library)
            MimmichUITrace.state(.photosScope, "presented", showing)
        }
        .onDisappear { if showingScopes { navigationScroll?.hold(false, for: .library) } }
    }

    private var scopeOptions: some View {
        ViewOptionsPanel(title: "Photos Scope") {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(PhotosScope.allCases) { choice in
                    let selected = activeScope == choice
                    Button { selectScope(choice) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: choice.symbol).mimmichIcon(.inline)
                            Text(choice.title)
                            Spacer(minLength: 12)
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .opacity(selected ? 1 : 0)
                        }
                        .font(.callout)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 27)
                        .background(.primary.opacity(selected ? 0.10 : 0), in: .rect(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(MimmichControlStyle(selected: selected, row: true, padding: .fitted))
                    .accessibilityLabel(Text(choice.title))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .disabled(choice == .recentlyAdded && !dateAddedAvailable)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func selectScope(_ choice: PhotosScope) {
        showingScopes = false
        guard activeScope != choice else { return }
        MimmichUITrace.action(.photosScope, "change")
        options.cameraMetadataOnly = choice == .recentlyTaken
        options.show = choice == .favorites ? .favorites : .all
        options.sortBy = choice == .recentlyAdded ? .dateAdded : .dateTaken
        options.order = .newestFirst
    }

    private func scopeLabel(withTitle: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: activeScope.symbol).mimmichIcon(.compact)
            if withTitle { Text(activeScope.title) }
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
        }
        .font(.callout)
        .padding(.horizontal, MimmichChromeMetrics.pillLabelInset)
        .frame(height: height)
        .contentShape(Capsule())
    }

    private var dateAddedAvailable: Bool { supportsDateAdded && options.mediaType == .all }

    private var activeScope: PhotosScope {
        if options.show == .favorites { return .favorites }
        if options.sortBy == .dateAdded && dateAddedAvailable { return .recentlyAdded }
        return options.cameraMetadataOnly ? .recentlyTaken : .all
    }
}

struct MimmichTimelineViewOptions: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.mimmichNavigationScroll) private var navigationScroll
    @Environment(\.mimmichBackdropRoute) private var route
    let model: AssetGridModel
    let scope: ViewOptionsScope
    let supportsDateAdded: Bool
    let showsUtilities: Bool
    let utilities: AssetsUtilities
    let onDelete: ([String]) -> Void
    let onTags: ([String], Bool) -> Void
    let height: CGFloat
    var width: CGFloat? = nil
    let columnZoom: GridMetrics.ColumnZoom
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @AppStorage(GridMetrics.aspectRatioKey) private var aspect = false
    @State private var showingOptions = false

    var body: some View {
        trailingControl
            .traceMimmichFrame("timelineOptions", duringPush: true)
            .popover(isPresented: $showingOptions, arrowEdge: .top) { viewOptions }
            .onChange(of: showingOptions) { _, showing in
                navigationScroll?.hold(showing, for: route)
                MimmichUITrace.state(.timelineOptions, "presented", showing)
            }
            .onChange(of: thumbnailSize) { MimmichUITrace.action(.thumbnailSize, "change") }
            .onChange(of: aspect) { _, fit in MimmichUITrace.state(.thumbnailCrop, "fit", fit) }
            .onDisappear { if showingOptions { navigationScroll?.hold(false, for: route) } }
    }

    @ViewBuilder private var trailingControl: some View {
        if model.source.supportsDateGrouping, let first = model.selectedItems.first {
            Menu {
                AssetActionsMenu(model: model, asset: first, ids: model.selection.sorted(),
                                 onDelete: onDelete, onTags: onTags, includesQuickActions: false)
                Divider()
                Button { showingOptions = true } label: { Label("View Options", systemImage: scope.symbol) }
            } label: {
                ViewOptionsIcon(scope: scope, fixedSymbol: "ellipsis", width: width ?? height, height: height)
                    .contentShape(Circle())
            }
            .menuStyle(.button).buttonStyle(MimmichControlStyle()).menuIndicator(.hidden).fixedSize()
            .frame(width: width ?? height, height: height)
            .mimmichPageToolGlass(interactive: true)
            .viewOptionsHelp(scope, title: "More Actions")
            .traceMimmichElement(.timelineOptions)
        } else {
            Button { showingOptions.toggle() } label: {
                ViewOptionsIcon(scope: scope, width: width ?? height, height: height)
            }
            .buttonStyle(MimmichControlStyle())
            .mimmichPageToolGlass(interactive: true)
            .viewOptionsHelp(scope)
            .traceMimmichElement(.timelineOptions)
        }
    }

    private var viewOptions: some View {
        ViewOptionsPanel(scope: scope) {
            if model.source.gridPage == nil && scope.isFiltered {
                Text(verbatim: scope.value).font(.callout).foregroundStyle(.secondary)
            }
            TimelineThumbnailSizeControl(thumbnailSize: $thumbnailSize, columnZoom: columnZoom, naturalAspect: aspect)
            Picker("Crop", selection: $aspect) {
                Label("Square", systemImage: "square").tag(false)
                Label("Natural Aspect", systemImage: "rectangle").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .mimmichPickerHover()
            .traceMimmichElement(.thumbnailCrop)
            if let page = model.source.gridPage {
                @Bindable var browsing = session.browsing
                GridViewOptions(page: page, dateAddedAvailable: supportsDateAdded, options: $browsing[model.source])
            }
            if showsUtilities, AssetsUtilitiesMenu.hasItems(for: model.source) {
                Divider()
                AssetsUtilitiesMenu(model: model, utilities: utilities, inline: true) { showingOptions = false }
            }
        }
    }
}

private struct TimelineThumbnailSizeControl: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var thumbnailSize: Double
    let columnZoom: GridMetrics.ColumnZoom
    let naturalAspect: Bool

    private var count: Int { columnZoom.columns(at: thumbnailSize) }

    // More columns mean smaller thumbnails, so the count falls as the slider moves right.
    private var sliderValue: Binding<Double> {
        Binding(get: { Double(-count) }, set: { value in
            let target = -Int(value.rounded())
            guard columnZoom.columnRange.contains(target), count != target else { return }
            thumbnailSize = columnZoom.size(forColumns: target)
        })
    }

    var body: some View {
        let columns = columnZoom.columnRange
        let rowCount = Text("\(count) per row")
        let approximate = Text(verbatim: "≈ ")
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Thumbnail Size").font(.callout.weight(.medium))
                Spacer()
                HStack(spacing: 0) {
                    approximate
                        .opacity(naturalAspect ? 1 : 0)
                        .animation(.easeInOut(duration: reduceMotion ? 0.12 : 0.2), value: naturalAspect)
                    rowCount
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
            HStack(spacing: 4) {
                stepButton(.zoomOut, title: "Zoom Out", symbol: "minus.magnifyingglass")
                Slider(value: sliderValue, in: Double(-columns.upperBound)...Double(max(1 - columns.upperBound, -columns.lowerBound)), step: 1) {
                    Text("Thumbnail Size")
                }
                .labelsHidden()
                .disabled(columns.lowerBound == columns.upperBound)
                .accessibilityValue(naturalAspect ? approximate + rowCount : rowCount)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: thumbnailSize = columnZoom.steppedSize(.zoomIn, from: thumbnailSize)
                    case .decrement: thumbnailSize = columnZoom.steppedSize(.zoomOut, from: thumbnailSize)
                    @unknown default: break
                    }
                }
                .traceMimmichElement(.thumbnailSize)
                stepButton(.zoomIn, title: "Zoom In", symbol: "plus.magnifyingglass")
            }
        }
    }

    private func stepButton(_ step: GridMetrics.ColumnZoom.Step, title: LocalizedStringKey, symbol: String) -> some View {
        Button { thumbnailSize = columnZoom.steppedSize(step, from: thumbnailSize) } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .mimmichIcon(.compact)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(MimmichControlStyle())
        .help(Text(title))
        .disabled(columnZoom.steppedSize(step, from: thumbnailSize) == thumbnailSize)
    }
}

struct MimmichTimelineGrouping: View {
    let current: LibraryMode
    var showsContent = true
    var usesPageCapsule = false
    let select: (LibraryMode) -> Void

    @ViewBuilder
    var body: some View {
        if showsContent { buttons.mimmichSecondaryCapsule(inPageToolbar: usesPageCapsule, selection: current) }
        else { buttons }
    }

    private var buttons: some View {
        MimmichTabStrip(options: LibraryMode.allCases, selection: showsContent ? current : nil) { mode in
            Button { select(mode) } label: {
                Label { Text(mode.title) } icon: { Image(systemName: mode.symbol) }
                    .labelStyle(MimmichIconLabelStyle(size: .compact))
                    .font(.callout)
                    .padding(.horizontal, MimmichChromeMetrics.pillLabelInset)
                    .frame(height: MimmichChromeMetrics.compactControlHeight)
                    .opacity(showsContent ? 1 : 0)
                    .contentShape(Capsule())
            }
            .buttonStyle(MimmichControlStyle(selected: current == mode))
            .accessibilityLabel(Text(mode.title))
            .traceMimmichElement(.timelineGrouping)
            .accessibilityAddTraits(current == mode ? .isSelected : [])
        }
        .padding(.horizontal, MimmichChromeMetrics.pillClusterInset)
        .frame(height: MimmichChromeMetrics.compactPillHeight)
        .fixedSize(horizontal: true, vertical: false)
    }
}

extension View {
    @MainActor func insetTimelineScrollbar(below top: CGFloat, rail: MimmichTimelineRailLayout?) -> some View {
        let inset = MimmichChromeMetrics.dateRowInset
        let bottomInset: CGFloat
        if #available(macOS 27, *), rail?.scrollerStyle == .overlay {
            // The overlay already clears the rounded window corner.
            bottomInset = 0
        } else {
            bottomInset = inset
        }
        return contentMargins(.top, rail.map { _ in top + inset }, for: .scrollIndicators)
            .contentMargins(.bottom, rail.map { _ in bottomInset }, for: .scrollIndicators)
    }

    func readTimelineScroller(_ layout: MimmichTimelineRailLayout?) -> some View {
        background(alignment: .topLeading) {
            if let layout {
                TimelineRailProbe(layout: layout, region: .scrollContent)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Measures the system scrollbar slot in the same coordinates used to place the date pills.
@MainActor @Observable final class MimmichTimelineRailLayout: NSObject {
    private(set) var slot: ClosedRange<CGFloat>?
    private(set) var scrollerStyle = NSScroller.preferredScrollerStyle
    @ObservationIgnored private weak var scrollContent: NSView?
    @ObservationIgnored private weak var rail: NSView?
    @ObservationIgnored private weak var scroller: NSScroller?
    @ObservationIgnored private var measurementPending = false

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(scrollerStyleChanged(_:)),
                                               name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }

    fileprivate func attach(_ view: NSView, region: TimelineRailProbe.Region) {
        switch region {
        case .scrollContent: scrollContent = view
        case .rail: rail = view
        }
        scheduleMeasurement()
    }

    fileprivate func detach(_ view: NSView, region: TimelineRailProbe.Region) {
        switch region {
        case .scrollContent: if scrollContent === view { scrollContent = nil }
        case .rail: if rail === view { rail = nil }
        }
        scheduleMeasurement()
    }

    fileprivate func scheduleMeasurement() {
        guard !measurementPending else { return }
        measurementPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.measurementPending = false
            self.measure()
        }
    }

    private func measure() {
        let scrollbar = scrollContent?.enclosingScrollView?.verticalScroller
        if scroller !== scrollbar {
            if let scroller {
                NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: scroller)
            }
            scroller = scrollbar
            if let scrollbar {
                scrollbar.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(scrollerFrameChanged(_:)),
                                                       name: NSView.frameDidChangeNotification, object: scrollbar)
            }
        }
        var measured: ClosedRange<CGFloat>?
        // A timeline that fits in the viewport can still have an unloaded, zero-width scroller.
        if let rail, rail.bounds.height > 0, let scrollbar, scrollbar.isEnabled, scrollbar.bounds.width > 0,
           let window = rail.window, scrollbar.window === window {
            let slotRect = scrollbar.rect(for: .knobSlot)
            if slotRect.height > 0 {
                let rect = rail.convert(slotRect, from: scrollbar)
                measured = rect.minY...rect.maxY
            }
        }
        guard slot != measured else { return }
        slot = measured
        if let measured {
            MimmichLayoutLog.event("timelineScrollSlot top=\(measured.lowerBound) bottom=\(measured.upperBound)")
        }
    }

    @objc private func scrollerFrameChanged(_ notification: Notification) {
        scheduleMeasurement()
    }

    @objc private func scrollerStyleChanged(_ notification: Notification) {
        scrollerStyle = NSScroller.preferredScrollerStyle
        scheduleMeasurement()
    }
}

private struct TimelineRailProbe: NSViewRepresentable {
    enum Region { case scrollContent, rail }

    let layout: MimmichTimelineRailLayout
    let region: Region
    var pointerMoved: ((CGPoint?, Bool) -> Void)?

    func makeNSView(context: Context) -> Probe {
        Probe(layout: layout, region: region)
    }

    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.pointerMoved = pointerMoved
        if region == .scrollContent { layout.scheduleMeasurement() }
    }

    static func dismantleNSView(_ nsView: Probe, coordinator: ()) {
        nsView.layoutModel.detach(nsView, region: nsView.region)
    }

    final class Probe: NSView {
        let layoutModel: MimmichTimelineRailLayout
        let region: Region
        var pointerMoved: ((CGPoint?, Bool) -> Void)?
        override var isFlipped: Bool { true }

        init(layout: MimmichTimelineRailLayout, region: Region) {
            layoutModel = layout
            self.region = region
            super.init(frame: .zero)
            if region == .rail {
                addTrackingArea(NSTrackingArea(rect: .zero,
                                               options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                                               owner: self))
            }
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { layoutModel.detach(self, region: region) }
            else { layoutModel.attach(self, region: region) }
        }

        override func layout() {
            super.layout()
            layoutModel.scheduleMeasurement()
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

        override func mouseMoved(with event: NSEvent) {
            pointerMoved?(convert(event.locationInWindow, from: nil), false)
        }

        override func mouseExited(with event: NSEvent) {
            let point = event.window === window ? convert(event.locationInWindow, from: nil) : nil
            pointerMoved?(point, true)
        }
    }
}

struct TimelineDatePill: View {
    static let highlightedScale: CGFloat = 1.06
    private static let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)

    let title: String
    let isCurrent: Bool
    var interactive = false

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: isCurrent ? .semibold : .medium).monospacedDigit())
            .lineLimit(1)
            .padding(.horizontal, 7)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 5)
            .background {
                if isCurrent && interactive { Self.shape.fill(.primary.opacity(0.14)) }
            }
            .adaptiveGlass(in: Self.shape, interactive: interactive)
    }
}

struct MimmichDateRail: View {
    let sections: [(id: String, count: Int)]
    let current: String?
    let layout: MimmichTimelineRailLayout
    let dateControlMargin: CGFloat
    let jump: (TimelineRailStops.Stop) -> Void

    var body: some View {
        GeometryReader { geometry in
            let inset = MimmichChromeMetrics.dateRowInset
            let top = layout.slot?.lowerBound ?? dateControlMargin + inset
            let bottom = layout.slot?.upperBound ?? geometry.size.height - inset
            let rail = TimelineRailStops(sections: sections, current: current, bounds: top...max(top, bottom))
            RailPills(rail: rail, height: geometry.size.height, current: current, layout: layout, jump: jump)
        }
        .frame(width: TimelineRailStops.width)
        .traceMimmichFrame("dateRail", duringPush: true)
    }
}

/// Animate a single value so neighboring pills share the same frame of the collapse.
private struct RailFold<Content: View>: View, Animatable {
    var animatableData: Double
    let content: (Double) -> Content

    var body: some View { content(animatableData) }
}

private struct RailPills: View {
    typealias Stop = TimelineRailStops.Stop
    private static let width = TimelineRailStops.width

    let rail: TimelineRailStops
    let height: CGFloat
    let current: String?
    let layout: MimmichTimelineRailLayout
    let jump: (Stop) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var request: (year: Stop, stops: [Stop])?
    @State private var presented: TimelineRailStops.Expansion?
    @State private var inserted = 0
    @State private var exitMonth: String?
    @State private var collapse: TimelineRailStops.Collapse?
    @State private var progress = 0.0
    @State private var hoveredYear: Stop?
    @State private var pointerY: CGFloat?
    @GestureState private var dragLocation: CGPoint?
    @FocusState private var keyboardFocus: Bool
    @AccessibilityFocusState private var accessibilityFocus: Bool
    @State private var cursorID: String?

    private var navigating: Bool { keyboardFocus || accessibilityFocus }

    private struct Motion: Equatable {
        let target: TimelineRailStops.Expansion?
        let dragging: Bool
        let reduced: Bool
    }

    var body: some View {
        if let date = rail.destination(cursorID) {
            let currentID = date.isMonth ? current.map { String($0.prefix(7)) } : rail.active
            content(focused: navigating ? date : nil)
                .background {
                    // Keep a mouse click on a pill from taking keyboard focus and disabling hover.
                    Color.clear
                        .allowsHitTesting(false)
                        .focusable()
                        .focused($keyboardFocus)
                        .focusEffectDisabled()
                        .onKeyPress { handleKey($0, at: date) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityFocused($accessibilityFocus)
                .accessibilityLabel("Timeline date navigator")
                .accessibilityValue(value(for: date))
                .accessibilityAddTraits(date.id == currentID ? .isSelected : [])
                .accessibilityHint(hint(for: date))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: move(from: date, by: 1)
                    case .decrement: move(from: date, by: -1)
                    @unknown default: break
                    }
                }
                .accessibilityAction { activate(date) }
                .accessibilityActions {
                    if date.isMonth {
                        Button("Collapse year") { focus(date.year) }
                    } else if !date.isStart {
                        Button("Jump to this year") { jump(date) }
                    }
                }
                .onChange(of: navigating) {
                    cursorID = navigating ? date.id : nil
                    pointerY = nil
                    hoveredYear = nil
                    request = nil
                    exitMonth = nil
                }
        }
    }

    private func content(focused: Stop?) -> some View {
        let target = focused == nil && exitMonth == nil ? request.flatMap { rail.expansion(at: $0.year, in: $0.stops) } : nil
        let displayed = reduceMotion ? target : presented
        return RailFold(animatableData: reduceMotion ? 0 : progress) { phase in
            // Resolve keyboard targets immediately, even halfway through a hover animation.
            if let focused {
                let expansion = focused.isMonth ? rail.destination(focused.year).flatMap { rail.expansion(at: $0) } : nil
                let rows = expansion.map { rail.layout($0, count: $0.arrivals.count) } ?? rail.labels(including: focused)
                return pills(rows, displayed: expansion, focused: focused)
            }
            let rows = rail.layout(displayed, count: reduceMotion ? displayed?.arrivals.count ?? 0 : inserted,
                                   collapse: collapse, progress: phase)
            return pills(rows, displayed: displayed, focused: nil)
        }
        // Keep the scrub target under the pointer while a reveal is in progress.
        .task(id: Motion(target: target, dragging: dragLocation != nil, reduced: reduceMotion || navigating)) {
            if dragLocation == nil { await animateMonths(target) }
        }
    }

    private func pills(_ rows: [Stop], displayed: TimelineRailStops.Expansion?, focused: Stop?) -> some View {
        let stops = rows.filter { $0.weight > 0.5 && rail.visibility(of: $0) > 0.5 }
        let scrubbed = dragLocation.flatMap { target(at: $0, in: stops) }
        let center = dragLocation == nil ? pointerY : scrubbed?.y
        let month = current.map { String($0.prefix(7)) }
        let selected = scrubbed?.id ?? (stops.contains { $0.id == month } ? month : rail.active)
        return ZStack(alignment: .topLeading) {
            ForEach(rows, id: \.slotID) { stop in
                let visibility = rail.visibility(of: stop)
                let interactive = stop.weight > 0.5 && visibility > 0.5
                let first = stop.id == stops.first?.id
                let last = stop.id == stops.last?.id
                let isSelected = stop.id == selected
                let showsMonth = stop.isMonth || (stop.isStart && stop.year != displayed?.anchor.year)
                let title = showsMonth ? stop.title : stop.year
                let scale = reduceMotion ? 1 : magnification(at: stop.y, center: center, selected: isSelected)
                Button {
                    keyboardFocus = false
                    MimmichUITrace.action(.dateStop, "jump")
                    jump(stop)
                } label: {
                    ViewThatFits(in: .horizontal) {
                        TimelineDatePill(title: title, isCurrent: isSelected, interactive: true)
                            .fixedSize()
                        if showsMonth {
                            TimelineDatePill(title: String(stop.section.prefix(7)), isCurrent: isSelected, interactive: true)
                                .fixedSize()
                        }
                    }
                    .overlay {
                        if focused?.id == stop.id {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                                .allowsHitTesting(false)
                        }
                    }
                    .visualEffect { content, geometry in
                        content.scaleEffect(TimelineRailStops.boundedScale(scale, pillWidth: geometry.size.width),
                                            anchor: first ? .top : last ? .bottom : .center)
                    }
                    .traceMimmichFrame(first ? "dateRail.start" : last ? "dateRail.end" : nil, duringPush: true)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: scale)
                    .frame(height: min(displayed?.pitch ?? TimelineRailStops.hitHeight, TimelineRailStops.hitHeight))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .traceMimmichElement(.dateStop)
                .focusable(false)
                .simultaneousGesture(scrub(stops))
                .frame(width: TimelineRailStops.labelWidth)
                .frame(width: Self.width, height: TimelineRailStops.hitHeight)
                .allowsHitTesting(interactive)
                .disabled(!interactive)
                .scaleEffect(max(0.01, stop.weight))
                .blur(radius: reduceMotion ? 0 : (1 - visibility) * 4)
                .opacity(stop.weight * visibility)
                .transition(zoom(for: stop, expansion: displayed))
                .position(x: Self.width / 2, y: stop.y)
            }
        }
        // Let quick passes and clicks use the year scale. A pause opens the month steps.
        .task(id: hoveredYear) {
            guard let hoveredYear, hoveredYear.id != request?.year.id else { return }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            if !navigating, dragLocation == nil { request = (hoveredYear, stops) }
        }
        .background {
            TimelineRailProbe(layout: layout, region: .rail) { point, exited in
                if dragLocation == nil { track(point, in: stops, exited: exited) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .coordinateSpace(name: "timeline-rail")
        .onChange(of: rail.bounds) { track(nil, in: stops) }
    }

    private func zoom(for stop: Stop, expansion: TimelineRailStops.Expansion?) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        func zoom(at y: CGFloat) -> AnyTransition {
            let origin = UnitPoint(x: 0.5, y: y / max(1, height))
            return .scale(scale: 0.08, anchor: origin).combined(with: .opacity)
        }
        guard stop.isMonth, !stop.pinned, let expansion else { return zoom(at: stop.y) }
        // The next pill grows from the edge of the last one, wherever it is now.
        let seam = stop.y + (expansion.upward ? 1 : -1) * expansion.pitch / 2
        return .asymmetric(insertion: zoom(at: seam), removal: zoom(at: stop.y))
    }

    private func animateMonths(_ target: TimelineRailStops.Expansion?) async {
        guard !reduceMotion, !navigating else {
            presented = target
            inserted = target?.arrivals.count ?? 0
            collapse = nil
            progress = 0
            if target == nil { request = nil; exitMonth = nil }
            return
        }
        do {
            if let target {
                if presented != target {
                    collapse = nil
                    progress = 0
                    withAnimation(.smooth(duration: 0.14)) {
                        presented = target
                        inserted = 0
                    }
                    try await Task.sleep(for: .milliseconds(76))
                } else if let collapse {
                    let duration = collapse.duration * 0.6
                    withAnimation(.linear(duration: duration)) { progress = 0 }
                    try await Task.sleep(for: .seconds(duration))
                    self.collapse = nil
                }
                while inserted < target.arrivals.count {
                    withAnimation(.smooth(duration: 0.16)) { inserted += 1 }
                    try await Task.sleep(for: .milliseconds(46))
                }
            } else if let presented {
                if exitMonth != nil { try await Task.sleep(for: .milliseconds(100)) }
                if inserted > 0 {
                    let wave = collapse ?? presented.collapse(from: exitMonth, count: inserted)
                    collapse = wave
                    withAnimation(.linear(duration: wave.duration)) { progress = 1 }
                    try await Task.sleep(for: .seconds(wave.duration))
                }
                withAnimation(.smooth(duration: 0.12)) {
                    self.presented = nil
                    inserted = 0
                    request = nil
                    exitMonth = nil
                }
                collapse = nil
                progress = 0
            }
        } catch {
            // A new hover or drag superseded this sequence.
        }
    }

    private func contains(_ point: CGPoint) -> Bool {
        (0...Self.width).contains(point.x) && rail.bounds.contains(point.y)
    }

    private func track(_ point: CGPoint?, in stops: [Stop], exited: Bool = false) {
        guard !navigating else { return }
        guard !exited, let point, contains(point) else {
            if pointerY != nil, let y = point?.y ?? pointerY,
               let nearest = stops.filter(\.isMonth).min(by: { abs($0.y - y) < abs($1.y - y) }) {
                exitMonth = nearest.id
            } else if exitMonth == nil {
                request = nil
            }
            pointerY = nil
            hoveredYear = nil
            return
        }
        exitMonth = nil
        // A year moving under a stationary pointer must not start another expansion.
        hoveredYear = rail.year(near: point.y, in: stops)
        pointerY = point.y
    }

    private func target(at point: CGPoint, in stops: [Stop]) -> Stop? {
        guard contains(point) else { return nil }
        return stops.min { abs($0.y - point.y) < abs($1.y - point.y) }
    }

    private func scrub(_ stops: [Stop]) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("timeline-rail"))
            .updating($dragLocation) { value, location, _ in location = value.location }
            .onEnded { value in
                keyboardFocus = false
                track(value.location, in: stops)
                if let stop = target(at: value.location, in: stops) {
                    MimmichUITrace.action(.dateStop, "scrub")
                    jump(stop)
                }
            }
    }

    private func value(for date: Stop) -> Text {
        if date.isStart { return Text("Start, \(ImmichDate.monthTitle(date.section))") }
        if date.isMonth { return Text("\(ImmichDate.monthTitle(date.section)), expanded") }
        let title = current.flatMap { $0.hasPrefix(date.year) ? ImmichDate.monthTitle($0) : nil }
        return Text("\(title ?? date.year), year collapsed")
    }

    private func hint(for date: Stop) -> Text {
        if date.isStart { return Text("Jump to the start of the timeline") }
        if date.isMonth { return Text("Jump to this month. Escape returns to the year.") }
        return Text("Use Up and Down to browse dates. Activate to show months.")
    }

    private func focus(_ id: String) {
        // An assistive action can arrive before a focus notification.
        if !navigating { keyboardFocus = true }
        cursorID = id
    }

    private func move(from date: Stop, by step: Int) {
        if let next = rail.adjacent(to: date, by: step) { focus(next.id) }
    }

    private func activate(_ date: Stop) {
        if let expansion = rail.expansion(at: date) {
            focus(expansion.anchor.id)
        } else {
            MimmichUITrace.action(.dateStop, "jump")
            jump(date)
        }
    }

    private func handleKey(_ press: KeyPress, at date: Stop) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        switch press.key {
        case .upArrow: move(from: date, by: -1)
        case .downArrow: move(from: date, by: 1)
        case .leftArrow where !date.isStart && !date.isMonth: activate(date)
        case .rightArrow, .escape:
            guard date.isMonth else { return .ignored }
            focus(date.year)
        case .return, .space:
            if press.phase == .down { activate(date) }
        default: return .ignored
        }
        return .handled
    }

    private func magnification(at y: CGFloat, center: CGFloat?, selected: Bool) -> CGFloat {
        guard let center else { return selected ? TimelineDatePill.highlightedScale : 1 }
        let proximity = max(0, 1 - abs(center - y) / 72)
        return 1 + (TimelineRailStops.maximumScale - 1) * proximity * proximity * (3 - 2 * proximity)
    }
}
