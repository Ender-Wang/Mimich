import SwiftUI

/// Date covers and grouped thumbnails use the grid's existing timeline source.
struct LibraryOverviewView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @AppStorage("gridThumbnailSize") private var thumbnailSize = GridMetrics.defaultSize
    @AppStorage(GridMetrics.aspectRatioKey) private var aspectRatio = false
    let model: AssetGridModel
    let mode: LibraryMode
    /// Where Months starts: the month a year card opened.
    let startMonth: String?
    let openYear: (LibraryOverviewArrangement.Year) -> Void
    let openPeriod: (LibraryMode, String, Date?) -> Void
    let onDelete: ([String]) -> Void
    let onTags: ([String], Bool) -> Void
    let viewportWidth: CGFloat
    let topContentMargin: CGFloat
    let dateControlMargin: CGFloat
    var timelineRail: MimmichTimelineRailLayout?
    @State private var pendingDate: Date?
    @State private var loadingMore = false

    private var gridColumns: GridColumns {
        GridColumns(width: max(0, viewportWidth - 2 * GridMetrics.tileInset), size: thumbnailSize, spacing: GridMetrics.tileSpacing)
    }

    private var weekPreviewLimit: Int { max(12, gridColumns.count) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                AssetSelectionCanvas(model: model) {
                    VStack {
                        Group {
                            switch mode {
                            case .years: years
                            case .months: months
                            case .weeks: periods
                            case .days: EmptyView()
                            }
                        }
                        .readTimelineScroller(timelineRail)
                        if model.hasMoreTimelinePages, model.state == .loaded {
                            Button("Load More") {
                                loadingMore = true
                                Task {
                                    await model.loadMoreTimelinePages()
                                    loadingMore = false
                                }
                            }
                            .disabled(loadingMore)
                            .padding(.bottom, 24)
                        }
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: gridColumns.count)
                .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: aspectRatio)
            }
            .macOriginalDragContainer(model: model, client: session.client)
            .contentMargins(.top, topContentMargin, for: .scrollContent)
            .insetTimelineScrollbar(below: dateControlMargin, rail: timelineRail)
            .traceMimmichFrame("timelineViewport")
            .trackMimmichNavigationScroll(model.viewerID == nil)
            .onAppear {
                pendingDate = model.timelineDate
                if let start = startMonth ?? model.visibleSectionID {
                    scroll(to: start, using: proxy, animate: false)
                    restoreDate(in: start, proxy: proxy)
                }
            }
            .onChange(of: model.timelineJump) { _, jump in
                guard let jump else { return }
                model.timelineDate = ImmichDate.parse(String(jump.section.prefix(10)))
                pendingDate = nil
                scroll(to: jump.section, using: proxy, animate: jump.animated)
                model.timelineJump = nil
            }
            .onChange(of: startMonth.flatMap { month in model.sections.first { $0.id == month }?.assets != nil }) {
                if let startMonth { restoreDate(in: startMonth, proxy: proxy) }
            }
            .onChange(of: model.viewerID) { old, current in
                if current == nil, let old, let position = model.position(of: old) {
                    scroll(to: position.section, using: proxy, animate: true)
                }
            }
            .simultaneousGesture(MagnifyGesture().onEnded { changeDetail($0.magnification) })
        }
    }

    private func changeDetail(_ magnification: CGFloat) {
        guard magnification > 1.24 || magnification < 0.78,
              let index = LibraryMode.allCases.firstIndex(of: mode),
              let section = model.visibleSectionID ?? startMonth else { return }
        let next = index + (magnification > 1 ? -1 : 1)
        guard LibraryMode.allCases.indices.contains(next) else { return }
        openPeriod(LibraryMode.allCases[next], section, model.timelineDate)
    }

    private func scroll(to section: String, using proxy: ScrollViewProxy, animate: Bool) {
        let id = mode == .years ? String(section.prefix(4)) : section
        withAnimation(animate && !reduceMotion ? .smooth(duration: 0.28) : nil) {
            proxy.scrollTo(id, anchor: .top)
        }
    }

    private func restoreDate(in section: String, proxy: ScrollViewProxy) {
        guard mode == .weeks, let pendingDate,
              let index = model.sections.firstIndex(where: { $0.id == section }),
              let periods = sectionPeriods(index), !periods.isEmpty else { return }
        let target = LibraryOverviewArrangement.periodStart(pendingDate, mode: mode)
        if let nearest = periods.min(by: { abs($0.id.timeIntervalSince(target)) < abs($1.id.timeIntervalSince(target)) }) {
            proxy.scrollTo(nearest.id, anchor: .top)
            self.pendingDate = nil
        }
    }

    private var years: some View {
        let years = LibraryOverviewArrangement.years(model.sections.map { ($0.id, $0.count) })
        return LazyVGrid(columns: [GridMetrics.tileColumn(size: thumbnailSize)], alignment: .leading, spacing: 16) {
            ForEach(years) { year in
                yearTile(year)
            }
        }
        .padding(.horizontal, GridMetrics.tileInset)
        .padding(.vertical, 32)
        .scrollTargetLayout()
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.3) { ids in
            let shown = Set(ids)
            model.showing(sections: years.filter { shown.contains($0.id) }.flatMap(\.months))
        }
    }

    private func yearTile(_ year: LibraryOverviewArrangement.Year) -> some View {
        let index = model.sections.firstIndex { $0.id == year.keyMonth }
        let cover = index.flatMap { model.sections[$0].assets }
            .flatMap { LibraryOverviewArrangement.picks($0.map(photo), limit: 1).first?.id }
        return VStack(alignment: .leading, spacing: 8) {
            Button { openYear(year) } label: {
                Label { Text(verbatim: year.id) } icon: { Image(systemName: "chevron.right") }
                    .font(.headline)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            assetTile(cover)
        }
        .onAppear { if let index { model.ensureLoaded(index) } }
    }

    private var months: some View {
        LazyVStack(alignment: .leading, spacing: 36) {
            ForEach(Array(model.sections.enumerated()), id: \.element.id) { index, section in
                VStack(alignment: .leading, spacing: 12) {
                    Button { openPeriod(.weeks, section.id, ImmichDate.parse(String(section.id.prefix(10)))) } label: {
                        Label(section.title ?? "", systemImage: "chevron.right")
                            .font(.title.bold())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(.isHeader)
                    let picks = section.assets.map { LibraryOverviewArrangement.picks($0.map(photo), limit: max(4, gridColumns.count)) }
                    periodTiles(picks?.map(\.id) ?? [])
                }
                .id(section.id)
                .onAppear { model.ensureLoaded(index) }
            }
        }
        .padding(.horizontal, GridMetrics.tileInset)
        .padding(.vertical, 24)
        .scrollTargetLayout()
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.3) { ids in
            model.showing(sections: ids)
        }
    }

    private var periods: some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            ForEach(Array(model.sections.enumerated()), id: \.element.id) { index, section in
                VStack(alignment: .leading, spacing: 18) {
                    if let groups = sectionPeriods(index) {
                        ForEach(groups) { period in
                            periodRow(period, section: section.id)
                                .id(period.id)
                                .onScrollVisibilityChange(threshold: 0.5) { visible in
                                    if visible, pendingDate == nil { model.timelineDate = period.id }
                                }
                        }
                        if let assets = section.assets {
                            let undated = assets.filter { model.groupingDate(for: $0) == nil }
                            if !undated.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Button(section.title ?? String(localized: "Undated")) {
                                        openPeriod(.days, section.id, nil)
                                    }
                                    .font(.headline)
                                    .buttonStyle(.plain)
                                    periodTiles(undated.prefix(weekPreviewLimit).map(\.id))
                                }
                            }
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                    }
                }
                .id(section.id)
                .onAppear { model.ensureLoaded(index) }
            }
        }
        .scrollTargetLayout()
        .padding(.horizontal, GridMetrics.tileInset)
        .padding(.vertical, 16)
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.1) { ids in
            model.showing(sections: ids)
        }
    }

    private func sectionPeriods(_ index: Int) -> [LibraryOverviewArrangement.Period]? {
        guard let assets = model.sections[index].assets else { return nil }
        var result = LibraryOverviewArrangement.periods(assets.map(photo), mode: mode)
        guard mode == .weeks else { return result }
        if index > 0, let first = result.first,
           let previous = model.sections[index - 1].assets?.last.flatMap(model.groupingDate),
           LibraryOverviewArrangement.periodStart(previous, mode: .weeks) == first.id {
            result.removeFirst()
        }
        if let last = result.last, model.sections.indices.contains(index + 1),
           let next = model.sections[index + 1].assets?.prefix(while: {
               model.groupingDate(for: $0).map { LibraryOverviewArrangement.periodStart($0, mode: .weeks) == last.id } ?? false
           }) {
            result[result.count - 1].photos.append(contentsOf: next.map(photo))
        }
        return result
    }

    private func photo(_ asset: AssetItem) -> LibraryOverviewArrangement.Photo {
        .init(id: asset.id, date: model.groupingDate(for: asset), isVideo: asset.isVideo)
    }

    private func periodRow(_ period: LibraryOverviewArrangement.Period, section: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                openPeriod(.days, section, period.id)
            } label: {
                HStack {
                    Text(periodTitle(period)).font(.headline)
                    Image(systemName: "chevron.right").font(.caption)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            periodTiles(period.photos.prefix(weekPreviewLimit).map(\.id))
        }
    }

    private func periodTiles(_ ids: [String]) -> some View {
        LazyVGrid(columns: [GridMetrics.tileColumn(size: thumbnailSize)], spacing: GridMetrics.tileSpacing) {
            if ids.isEmpty {
                assetTile(nil)
            } else {
                ForEach(ids, id: \.self) { id in assetTile(id) }
            }
        }
    }

    private func assetTile(_ id: String?) -> some View {
        let asset = id.flatMap(model.item)
        let rendition = gridColumns.thumbnailRendition(for: asset, size: thumbnailSize, fit: aspectRatio, scale: displayScale,
                                                      surface: .timeline)
        return gridCell {
            AssetGridTile(model: model, asset: asset, rendition: rendition, fit: aspectRatio, onDelete: onDelete, onTags: onTags)
        }
    }

    private func periodTitle(_ period: LibraryOverviewArrangement.Period) -> String {
        guard mode == .weeks, let end = Calendar.current.date(byAdding: .day, value: 6, to: period.id) else {
            return ImmichDate.day(period.id)
        }
        return (period.id..<end).formatted(Date.IntervalFormatStyle(timeZone: TimeZone(secondsFromGMT: 0)!).month(.abbreviated).day())
    }
}
