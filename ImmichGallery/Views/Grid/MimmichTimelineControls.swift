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
        case .recentlyAdded: "arrow.down.to.line"
        case .recentlyTaken: "clock"
        }
    }
}

struct MimmichTimelineControls: View {
    @Environment(\.mimmichNavigationScroll) private var navigationScroll
    @Environment(\.mimmichBackdropRoute) private var route
    @Environment(\.mimmichNativePrimaryToolbar) private var usesNativeToolbar
    let model: AssetGridModel
    let supportsDateAdded: Bool
    let utilities: AssetsUtilities
    let onDelete: ([String]) -> Void
    let onTags: ([String], Bool) -> Void
    let selectMode: (LibraryMode) -> Void
    @AppStorage("gridThumbnailSize") private var thumbnailSize = GridMetrics.defaultSize
    @AppStorage(GridMetrics.aspectRatioKey) private var aspect = false
    @AppStorage(GridPage.library.key("show")) private var show = GridShow.all
    @AppStorage(GridPage.library.key("sortBy")) private var sortBy = GridSortBy.dateTaken
    @AppStorage(GridPage.library.key("order")) private var order = GridOrder.newestFirst
    @State private var scope = PhotosScope.all
    @State private var showingOptions = false

    private var nativeDocked: Bool {
        usesNativeToolbar && model.source == .library && navigationScroll?.docked(for: route) == true
    }

    var body: some View {
        Group {
            if #available(macOS 26, *) {
                GlassEffectContainer(spacing: 12) { controls }
            } else {
                controls
            }
        }
        .padding(.horizontal, MimmichChromeMetrics.windowSideInset)
        .frame(height: MimmichChromeMetrics.secondaryRowHeight)
        .onChange(of: showingOptions) { _, showing in
            navigationScroll?.hold(showing, for: route)
            MimmichUITrace.state(.timelineOptions, "presented", showing)
        }
        .onChange(of: thumbnailSize) { MimmichUITrace.action(.thumbnailSize, "change") }
        .onChange(of: aspect) { _, fit in MimmichUITrace.state(.thumbnailCrop, "fit", fit) }
        .onDisappear { if showingOptions { navigationScroll?.hold(false, for: route) } }
    }

    private var controls: some View {
        ZStack {
            if model.source == .library && !nativeDocked {
                MimmichTimelineGrouping(current: model.timelineMode, select: selectMode)
                    .traceMimmichFrame("grouping.page")
                    .dockMimmichSecondaryBar(!usesNativeToolbar)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: MimmichChromeMetrics.compactPillHeight)
        .overlay(alignment: .leading) {
            if model.source == .library { photosScope }
        }
        .overlay(alignment: .trailing) {
            trailingControl
                .traceMimmichFrame("timelineOptions")
                .popover(isPresented: $showingOptions, arrowEdge: .top) { viewOptions }
        }
    }

    @ViewBuilder private var trailingControl: some View {
        if (model.source == .library || model.source == .videos),
           (model.source != .library || model.timelineMode == .all || model.timelineMode == .days),
           let first = model.selectedItems.first {
            Menu {
                AssetActionsMenu(model: model, asset: first, ids: model.selection.sorted(),
                                 onDelete: onDelete, onTags: onTags, includesQuickActions: false)
                Divider()
                Button { showingOptions = true } label: { Label("View Options", systemImage: "line.3.horizontal.decrease") }
            } label: { controlIcon("ellipsis") }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .frame(width: MimmichChromeMetrics.compactPillHeight, height: MimmichChromeMetrics.compactPillHeight)
            .adaptiveGlass(in: Circle(), interactive: true).accessibilityLabel("More Actions")
            .traceMimmichElement(.timelineOptions)
        } else {
            Button { showingOptions.toggle() } label: { controlIcon("line.3.horizontal.decrease") }
                .buttonStyle(.plain)
                .adaptiveGlass(in: Circle(), interactive: true).accessibilityLabel("View Options")
                .traceMimmichElement(.timelineOptions)
        }
    }

    private func controlIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .medium))
            .frame(width: MimmichChromeMetrics.compactPillHeight, height: MimmichChromeMetrics.compactPillHeight)
            .contentShape(Circle())
    }

    private var photosScope: some View {
        Menu {
            ForEach(PhotosScope.allCases) { choice in
                Button {
                    MimmichUITrace.action(.photosScope, "change")
                    scope = choice
                    show = choice == .favorites ? .favorites : .all
                    sortBy = choice == .recentlyAdded ? .dateAdded : .dateTaken
                    order = .newestFirst
                } label: {
                    Label { Text(choice.title) } icon: {
                        Image(systemName: choice == activeScope ? "checkmark" : choice.symbol)
                    }
                }
                .disabled(choice == .recentlyAdded && !supportsDateAdded)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: activeScope.symbol)
                Text(activeScope.title)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.callout)
            .padding(.horizontal, MimmichChromeMetrics.pillLabelInset)
            .frame(height: MimmichChromeMetrics.compactPillHeight)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(height: MimmichChromeMetrics.compactPillHeight)
        .adaptiveGlass(in: Capsule())
        .accessibilityLabel(Text(activeScope.title))
        .traceMimmichFrame("photosScope")
        .traceMimmichElement(.photosScope)
    }

    private var activeScope: PhotosScope {
        if show == .favorites { return .favorites }
        if sortBy == .dateAdded && supportsDateAdded { return .recentlyAdded }
        return scope == .recentlyTaken ? .recentlyTaken : .all
    }

    private var viewOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("View Options").font(.headline)
            VStack(alignment: .leading, spacing: 5) {
                Text("Thumbnail Size").font(.callout.weight(.medium))
                Slider(value: Binding(get: {
                    Double(GridMetrics.steps.firstIndex(of: GridMetrics.nearest(thumbnailSize)) ?? 4)
                }, set: { thumbnailSize = GridMetrics.steps[Int($0)] }),
                       in: 0...Double(GridMetrics.steps.count - 1), step: 1) {
                    Text("Thumbnail Size")
                } minimumValueLabel: {
                    Image(systemName: "minus.magnifyingglass")
                } maximumValueLabel: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .labelsHidden()
                .traceMimmichElement(.thumbnailSize)
            }
            Picker("Crop", selection: $aspect) {
                Label("Square", systemImage: "square").tag(false)
                Label("Natural Aspect", systemImage: "rectangle.ratio.3.to.2").tag(true)
            }
            .pickerStyle(.segmented)
            .traceMimmichElement(.thumbnailCrop)
            if let page = model.source.gridPage {
                GridViewOptions(page: page, dateAddedAvailable: supportsDateAdded)
            }
            if model.source == .library || model.source == .videos, AssetsUtilitiesMenu.hasItems(for: model.source) {
                Divider()
                AssetsUtilitiesMenu(model: model, utilities: utilities)
            }
        }
        .frame(width: 244)
        .padding(14)
    }
}

struct MimmichTimelineGrouping: View {
    let current: LibraryMode
    let select: (LibraryMode) -> Void

    var body: some View {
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
        .adaptiveGlass(in: Capsule())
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
        if let rail, rail.bounds.height > 0, let scrollbar, let window = rail.window, scrollbar.window === window {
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

    func makeNSView(context: Context) -> Probe {
        Probe(layout: layout, region: region)
    }

    func updateNSView(_ nsView: Probe, context: Context) {
        layout.scheduleMeasurement()
    }

    static func dismantleNSView(_ nsView: Probe, coordinator: ()) {
        nsView.layoutModel.detach(nsView, region: nsView.region)
    }

    final class Probe: NSView {
        let layoutModel: MimmichTimelineRailLayout
        let region: Region
        override var isFlipped: Bool { true }

        init(layout: MimmichTimelineRailLayout, region: Region) {
            layoutModel = layout
            self.region = region
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { layoutModel.detach(self, region: region) }
            else { layoutModel.attach(self, region: region) }
        }

        override func layout() {
            super.layout()
            layoutModel.scheduleMeasurement()
        }
    }
}

struct MimmichDateRail: View {
    private static let minimumStopGap: CGFloat = 4
    // The last pill grows inward so its bottom edge stays aligned with the scrollbar.
    private static let oldestStopGap: CGFloat = 6

    struct Stop: Identifiable {
        let id: String
        let section: String
        let title: String
        let count: Int
    }

    let sections: [GridSection]
    let current: String?
    let layout: MimmichTimelineRailLayout
    let topContentMargin: CGFloat
    let jump: (Stop) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: String?
    @State private var scrubbed: String?
    @FocusState private var focus: String?

    var body: some View {
        GeometryReader { geometry in
            let inset = MimmichChromeMetrics.dateRowInset
            let top = layout.slot?.lowerBound ?? topContentMargin + inset
            let bottom = layout.slot?.upperBound ?? geometry.size.height - inset
            let height = max(0, bottom - top)
            let all = stops
            let labels = visibleStops(all, height: height)
            let positions = Self.positions(labels.map(\.count), height: height).map { $0 + top }
            let active = scrubbed ?? activeStop(in: labels)
            let entries = labels.enumerated().map { index, label in
                // The endpoint keeps its layout identity when a compact rail swaps the date it displays.
                let id = index > 0 && index == labels.count - 1 ? "oldest" : label.id
                return (index: index, label: label, id: id)
            }
            ForEach(entries, id: \.id) { entry in
                let index = entry.index
                let label = entry.label
                let isOldest = index > 0 && index == labels.count - 1
                Button {
                    MimmichUITrace.action(.dateStop, "jump")
                    jump(label)
                } label: {
                    Text(label.title)
                        .font(.caption.weight(label.id == active ? .semibold : .medium))
                        .lineLimit(1)
                        .padding(.horizontal, MimmichChromeMetrics.pillLabelInset)
                        .frame(minWidth: 42)
                        .frame(height: MimmichChromeMetrics.compactPillHeight)
                        .background {
                            if label.id == active { Capsule().fill(.primary.opacity(0.14)) }
                        }
                        .adaptiveGlass(in: Capsule(), interactive: true)
                        .traceMimmichFrame(index == 0 ? "dateRail.latest" : isOldest ? "dateRail.oldest" : nil)
                        .scaleEffect(reduceMotion ? 1 : scale(for: index, in: labels, active: active),
                                     anchor: index == 0 ? .topTrailing : isOldest ? .bottomTrailing : .trailing)
                        .contentShape(Capsule())
                        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: hovered)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: active)
                }
                .buttonStyle(.plain)
                .traceMimmichElement(.dateStop)
                .focused($focus, equals: label.id)
                .accessibilityAddTraits(label.id == active ? .isSelected : [])
                .onHover { inside in
                    if inside { hovered = label.id }
                    else if hovered == label.id { hovered = nil }
                }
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
            .onKeyPress(.upArrow) { shiftFocus(in: labels, by: -1) }
            .onKeyPress(.downArrow) { shiftFocus(in: labels, by: 1) }
        }
        .frame(width: 110)
        .background {
            TimelineRailProbe(layout: layout, region: .rail)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .traceMimmichFrame("dateRail")
        .coordinateSpace(name: "timeline-rail")
        .padding(.trailing, MimmichChromeMetrics.windowSideInset)
        .accessibilityLabel("Timeline date navigator")
        .onExitCommand { scrubbed = nil; focus = nil }
    }

    private var stops: [Stop] {
        let dated = sections.filter { $0.count > 0 && ImmichDate.parse(String($0.id.prefix(10))) != nil }.sorted { $0.id > $1.id }
        guard let first = dated.first else { return [] }
        let recent = dated.prefix(2)
        var stops = [Stop(id: "latest", section: first.id, title: String(localized: "Latest"), count: 1)]
        stops += recent.map { section in
            let month = ImmichDate.parse(String(section.id.prefix(10)))
            let title = month?.formatted(Date.FormatStyle(timeZone: TimeZone(secondsFromGMT: 0)!).month(.abbreviated).year())
                ?? section.title ?? section.id
            return Stop(id: section.id, section: section.id, title: title, count: section.count)
        }
        let later = Array(dated.dropFirst(recent.count))
        for year in LibraryOverviewArrangement.years(later.map { ($0.id, $0.count) }) {
            guard let first = year.months.first else { continue }
            let count = later.lazy.filter { $0.id.hasPrefix(year.id) }.reduce(0) { $0 + $1.count }
            stops.append(Stop(id: year.id, section: first, title: year.id, count: count))
        }
        return stops
    }

    private func shiftFocus(in labels: [Stop], by delta: Int) -> KeyPress.Result {
        guard let current = labels.firstIndex(where: { $0.id == focus }) else { return .ignored }
        let target = current + delta
        if labels.indices.contains(target) { focus = labels[target].id }
        return .handled
    }

    private func activeStop(in labels: [Stop]) -> String? {
        guard let current else { return labels.first?.id }
        return labels.first { $0.id != "latest" && $0.section == current }?.id
            ?? labels.first { $0.id.count == 4 && current.hasPrefix($0.id) }?.id
    }

    private func visibleStops(_ all: [Stop], height: CGFloat) -> [Stop] {
        let pill = MimmichChromeMetrics.compactPillHeight
        guard height >= 2 * pill + MimmichChromeMetrics.latestPillGap else { return Array(all.prefix(1)) }
        let extraEndGaps = MimmichChromeMetrics.latestPillGap + Self.oldestStopGap - 2 * Self.minimumStopGap
        let limit = max(2, Int((height + Self.minimumStopGap - extraEndGaps) / (pill + Self.minimumStopGap)))
        guard all.count > limit else { return all }
        let focus = activeStop(in: all).flatMap { id in all.firstIndex { $0.id == id } } ?? 0
        let start = min(max(1, focus - (limit - 1) / 2), all.count - limit + 1)
        return [all[0]] + Array(all[start..<(start + limit - 1)])
    }

    private static func positions(_ weights: [Int], height: CGFloat) -> [CGFloat] {
        let pill = MimmichChromeMetrics.compactPillHeight
        let firstCenter = pill / 2
        guard weights.count > 1 else { return weights.isEmpty ? [] : [firstCenter] }
        let gaps = Array(weights.dropFirst()).map { CGFloat(max($0, 1)) }
        let minimumGaps = gaps.indices.map { index in
            if index == 0 { return MimmichChromeMetrics.latestPillGap }
            return index == gaps.count - 1 ? oldestStopGap : minimumStopGap
        }
        let extra = max(0, height - pill * CGFloat(weights.count) - minimumGaps.reduce(0, +))
        let sum = gaps.reduce(0, +)
        var output = [firstCenter]
        var center = firstCenter
        for (index, weight) in gaps.enumerated() {
            center += pill + minimumGaps[index] + extra * weight / sum
            output.append(index == gaps.count - 1 ? height - firstCenter : center)
        }
        return output
    }

    private func scale(for index: Int, in labels: [Stop], active: String?) -> CGFloat {
        if index == 0, scrubbed == nil, hovered == nil { return 1 }
        let focus = scrubbed ?? hovered ?? active
        guard let focus, let center = labels.firstIndex(where: { $0.id == focus }) else { return 1 }
        switch abs(index - center) {
        case 0: return 1.15
        case 1: return 1.05
        default: return 1
        }
    }
}
