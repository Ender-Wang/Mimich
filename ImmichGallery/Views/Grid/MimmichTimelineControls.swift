import AppKit
import SwiftUI

private let timelinePopoverInset: CGFloat = 14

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
        case .recentlyAdded: "arrow.down.to.line"
        case .recentlyTaken: "clock"
        }
    }
}

struct MimmichPhotosScope: View {
    @Environment(\.mimmichNavigationScroll) private var navigationScroll
    let supportsDateAdded: Bool
    let height: CGFloat
    var labelWidth: CGFloat?
    @AppStorage(GridPage.library.key("show")) private var show = GridShow.all
    @AppStorage(GridPage.library.key("mediaType")) private var mediaType = GridMediaType.all
    @AppStorage(GridPage.library.key("sortBy")) private var sortBy = GridSortBy.dateTaken
    @AppStorage(GridPage.library.key("order")) private var order = GridOrder.newestFirst
    @AppStorage(GridPage.libraryCameraFilterKey) private var cameraMetadataOnly = false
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
        .buttonStyle(.plain)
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
        VStack(alignment: .leading, spacing: 12) {
            Text("Photos Scope").font(.headline)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(PhotosScope.allCases) { choice in
                    let selected = activeScope == choice
                    Button { selectScope(choice) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: choice.symbol).frame(width: 16)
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
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(choice.title))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .disabled(choice == .recentlyAdded && !dateAddedAvailable)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(timelinePopoverInset)
    }

    private func selectScope(_ choice: PhotosScope) {
        showingScopes = false
        guard activeScope != choice else { return }
        MimmichUITrace.action(.photosScope, "change")
        cameraMetadataOnly = choice == .recentlyTaken
        show = choice == .favorites ? .favorites : .all
        sortBy = choice == .recentlyAdded ? .dateAdded : .dateTaken
        order = .newestFirst
    }

    private func scopeLabel(withTitle: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: activeScope.symbol)
            if withTitle { Text(activeScope.title) }
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
        }
        .font(.callout)
        .padding(.horizontal, MimmichChromeMetrics.pillLabelInset)
        .frame(height: height)
        .contentShape(Capsule())
    }

    private var dateAddedAvailable: Bool { supportsDateAdded && mediaType == .all }

    private var activeScope: PhotosScope {
        if show == .favorites { return .favorites }
        if sortBy == .dateAdded && dateAddedAvailable { return .recentlyAdded }
        return cameraMetadataOnly ? .recentlyTaken : .all
    }
}

struct MimmichTimelineViewOptions: View {
    @Environment(\.mimmichNavigationScroll) private var navigationScroll
    @Environment(\.mimmichBackdropRoute) private var route
    let model: AssetGridModel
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
                Button { showingOptions = true } label: { Label("View Options", systemImage: "line.3.horizontal.decrease") }
            } label: { controlIcon("ellipsis") }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .frame(width: width ?? height, height: height)
            .mimmichPageToolGlass(interactive: true).accessibilityLabel("More Actions")
            .traceMimmichElement(.timelineOptions)
        } else {
            Button { showingOptions.toggle() } label: { controlIcon("line.3.horizontal.decrease") }
                .buttonStyle(.plain)
                .mimmichPageToolGlass(interactive: true).accessibilityLabel("View Options")
                .traceMimmichElement(.timelineOptions)
        }
    }

    private func controlIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .medium))
            .frame(width: width ?? height, height: height)
            .contentShape(Circle())
    }

    private var viewOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("View Options").font(.headline)
            TimelineThumbnailSizeControl(thumbnailSize: $thumbnailSize, columnZoom: columnZoom)
            Picker("Crop", selection: $aspect) {
                Label("Square", systemImage: "square").tag(false)
                Label("Natural Aspect", systemImage: "rectangle.ratio.3.to.2").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .traceMimmichElement(.thumbnailCrop)
            if let page = model.source.gridPage {
                GridViewOptions(page: page, dateAddedAvailable: supportsDateAdded)
            }
            if showsUtilities, AssetsUtilitiesMenu.hasItems(for: model.source) {
                Divider()
                AssetsUtilitiesMenu(model: model, utilities: utilities, inline: true) { showingOptions = false }
            }
        }
        .frame(minWidth: 244, alignment: .leading)
        .padding(timelinePopoverInset)
    }
}

private struct TimelineThumbnailSizeControl: View {
    @Binding var thumbnailSize: Double
    let columnZoom: GridMetrics.ColumnZoom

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
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Thumbnail Size").font(.callout.weight(.medium))
                Spacer()
                rowCount.font(.caption.monospacedDigit()).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            HStack(spacing: 4) {
                stepButton(.zoomOut, title: "Zoom Out", symbol: "minus.magnifyingglass")
                Slider(value: sliderValue, in: Double(-columns.upperBound)...Double(max(1 - columns.upperBound, -columns.lowerBound)), step: 1) {
                    Text("Thumbnail Size")
                }
                .labelsHidden()
                .disabled(columns.lowerBound == columns.upperBound)
                .accessibilityValue(rowCount)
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
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
        HStack(spacing: 2) {
            ForEach(LibraryMode.allCases) { mode in
                Button { select(mode) } label: {
                    Label { Text(mode.title) } icon: { Image(systemName: mode.symbol) }
                        .labelStyle(.titleAndIcon)
                        .font(.callout)
                        .padding(.horizontal, MimmichChromeMetrics.pillLabelInset)
                        .frame(height: MimmichChromeMetrics.compactControlHeight)
                        .background {
                            if current == mode { Capsule().fill(.primary.opacity(0.12)) }
                        }
                        .opacity(showsContent ? 1 : 0)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(mode.title))
                .traceMimmichElement(.timelineGrouping)
                .accessibilityAddTraits(current == mode ? .isSelected : [])
            }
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
    var pointerMoved: ((CGFloat?) -> Void)?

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
        var pointerMoved: ((CGFloat?) -> Void)?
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
            let point = convert(event.locationInWindow, from: nil)
            pointerMoved?(point.x >= bounds.maxX - 84 ? point.y : nil)
        }

        override func mouseExited(with event: NSEvent) { pointerMoved?(nil) }
    }
}

struct TimelineDatePill: View {
    static let pillHeight: CGFloat = 24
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
            .frame(height: Self.pillHeight)
            .background {
                if isCurrent && interactive { Self.shape.fill(.primary.opacity(0.14)) }
            }
            .adaptiveGlass(in: Self.shape, interactive: interactive)
    }
}

struct MimmichDateRail: View {
    static let minimumStopGap: CGFloat = 8

    struct Stop: Identifiable {
        let id: String
        let section: String
        let title: String
        let count: Int

        var isStart: Bool { id == "start" }
    }

    let sections: [GridSection]
    let current: String?
    let layout: MimmichTimelineRailLayout
    let dateControlMargin: CGFloat
    let jump: (Stop) -> Void

    var body: some View {
        GeometryReader { geometry in
            let inset = MimmichChromeMetrics.dateRowInset
            let top = layout.slot?.lowerBound ?? dateControlMargin + inset
            let bottom = layout.slot?.upperBound ?? geometry.size.height - inset
            let height = max(0, bottom - top)
            let all = stops
            let first = all.first
            let active = current == first?.section || current == nil ? first?.id : current.map { String($0.prefix(4)) }
            let labels = Self.visibleStops(all, active: active, height: height)
            let positions = Self.positions(labels.map(\.count), height: height).map { $0 + top }
            RailPills(labels: labels, positions: positions, active: active, layout: layout, jump: jump)
        }
        .frame(width: 110)
        .traceMimmichFrame("dateRail", duringPush: true)
        .padding(.trailing, MimmichChromeMetrics.windowSideInset)
    }

    private var stops: [Stop] {
        let dated = sections.filter { $0.count > 0 && ImmichDate.parse(String($0.id.prefix(10))) != nil }
        guard let first = dated.first, let date = ImmichDate.parse(String(first.id.prefix(10))) else { return [] }
        let month = date.formatted(Date.FormatStyle(timeZone: TimeZone(secondsFromGMT: 0)!).month(.abbreviated).year())
        let start = Stop(id: "start", section: first.id, title: month, count: 0)
        let years = Dictionary(grouping: dated) { String($0.id.prefix(4)) }
        var seenYears: Set<String> = []
        // Sections already follow the applied timeline order. Each year jumps to its first month in the grid.
        return [start] + dated.compactMap { section in
            let year = String(section.id.prefix(4))
            guard seenYears.insert(year).inserted, let months = years[year] else { return nil }
            return Stop(id: year, section: section.id, title: year, count: months.reduce(0) { $0 + $1.count })
        }
    }

    private static func visibleStops(_ all: [Stop], active: String?, height: CGFloat) -> [Stop] {
        let pillHeight = TimelineDatePill.pillHeight
        guard height >= 2 * pillHeight + 10 else { return Array(all.prefix(1)) }
        let limit = Int((height + minimumStopGap) / (pillHeight + minimumStopGap))
        guard all.count > limit else { return all }
        let last = all.count - 1
        var indices = (0..<limit).map { $0 * last / (limit - 1) }
        if limit > 2, let activeIndex = all.firstIndex(where: { $0.id == active }), !indices.contains(activeIndex),
           let closest = (1..<(limit - 1)).min(by: { abs(indices[$0] - activeIndex) < abs(indices[$1] - activeIndex) }) {
            indices[closest] = activeIndex
            indices.sort()
        }
        // Carry the volume of omitted years into the next visible interval.
        return zip(indices, [0] + indices).map { index, previous in
            let stop = all[index]
            guard index > previous else { return stop }
            let count = all[(previous + 1)...index].reduce(0) { $0 + $1.count }
            return Stop(id: stop.id, section: stop.section, title: stop.title, count: count)
        }
    }

    private static func positions(_ counts: [Int], height: CGFloat) -> [CGFloat] {
        let pillHeight = TimelineDatePill.pillHeight
        let firstCenter = pillHeight / 2
        guard counts.count > 1 else { return counts.isEmpty ? [] : [firstCenter] }
        let minimum = pillHeight + minimumStopGap
        let weights = Array(counts.dropFirst()).map { CGFloat($0) }
        var remainingSpace = height - pillHeight
        var remainingWeight = weights.reduce(0, +)
        // Reserve space only for labels that would otherwise collide, then keep the rest proportional.
        for weight in weights.sorted() {
            guard remainingWeight > 0, weight * remainingSpace / remainingWeight < minimum else { break }
            remainingSpace -= minimum
            remainingWeight -= weight
        }
        let unit = remainingWeight > 0 ? remainingSpace / remainingWeight : 0
        var center = firstCenter
        return [firstCenter] + weights.enumerated().map { index, weight in
            center += max(minimum, weight * unit)
            return index == weights.count - 1 ? height - firstCenter : center
        }
    }
}

private struct RailPills: View {
    let labels: [MimmichDateRail.Stop]
    let positions: [CGFloat]
    let active: String?
    let layout: MimmichTimelineRailLayout
    let jump: (MimmichDateRail.Stop) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pointerY: CGFloat?
    @State private var scrubbed: String?
    @FocusState private var focus: String?

    var body: some View {
        GeometryReader { geometry in
            let selected = scrubbed ?? active
            let entries = labels.enumerated().map { index, label in
                // The endpoint keeps its layout identity when a compact rail swaps the date it displays.
                let id = index > 0 && index == labels.count - 1 ? "end" : label.id
                return (index: index, label: label, id: id)
            }
            ForEach(entries, id: \.id) { entry in
                let index = entry.index
                let label = entry.label
                let isEnd = index > 0 && index == labels.count - 1
                let scale = reduceMotion ? 1 : magnification(at: index, selected: selected)
                Button {
                    MimmichUITrace.action(.dateStop, "jump")
                    jump(label)
                } label: {
                    TimelineDatePill(title: label.title, isCurrent: label.id == selected, interactive: true)
                        .scaleEffect(scale,
                                     anchor: index == 0 ? .topTrailing : isEnd ? .bottomTrailing : .trailing)
                        .traceMimmichFrame(index == 0 ? "dateRail.start" : isEnd ? "dateRail.end" : nil, duringPush: true)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: scale)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .traceMimmichElement(.dateStop)
                .focused($focus, equals: label.id)
                .accessibilityAddTraits(label.id == selected ? .isSelected : [])
                .accessibilityHint(label.isStart ? Text("Jump to the start of the timeline") : Text("Jump to this year"))
                .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .named("timeline-rail"))
                    .onChanged { value in
                        if let nearest = positions.indices.min(by: { abs(positions[$0] - value.location.y) < abs(positions[$1] - value.location.y) }) {
                            scrubbed = labels[nearest].id
                        }
                    }
                    .onEnded { _ in
                        if let selected = labels.first(where: { $0.id == scrubbed }) {
                            MimmichUITrace.action(.dateStop, "scrub")
                            jump(selected)
                        }
                        scrubbed = nil
                    })
                .frame(width: geometry.size.width, alignment: .trailing)
                .position(x: geometry.size.width / 2, y: positions[index])
            }
            .onKeyPress(.upArrow) { shiftFocus(by: -1) }
            .onKeyPress(.downArrow) { shiftFocus(by: 1) }
        }
        .background {
            TimelineRailProbe(layout: layout, region: .rail) { position in
                pointerY = position
            }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .coordinateSpace(name: "timeline-rail")
        .accessibilityLabel("Timeline date navigator")
        .onExitCommand { scrubbed = nil; focus = nil }
    }

    private func shiftFocus(by delta: Int) -> KeyPress.Result {
        guard let current = labels.firstIndex(where: { $0.id == focus }) else { return .ignored }
        let target = current + delta
        if labels.indices.contains(target) { focus = labels[target].id }
        return .handled
    }

    private func magnification(at index: Int, selected: String?) -> CGFloat {
        let scrubPosition = scrubbed.flatMap { id in labels.firstIndex(where: { $0.id == id }) }.map { positions[$0] }
        guard let center = scrubPosition ?? pointerY else {
            return labels[index].id == selected ? TimelineDatePill.highlightedScale : 1
        }
        let proximity = max(0, 1 - abs(center - positions[index]) / 72)
        return 1 + 0.24 * proximity * proximity * (3 - 2 * proximity)
    }
}
