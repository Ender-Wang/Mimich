import SwiftUI

/// Date covers and grouped thumbnails use the grid's existing timeline source.
struct LibraryOverviewView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    let model: AssetGridModel
    let mode: LibraryMode
    /// Where Months starts: the month a year card opened.
    let startMonth: String?
    let openYear: (LibraryOverviewArrangement.Year) -> Void
    let openPeriod: (LibraryMode, String, Date?) -> Void
    let openPhoto: (String) -> Void
    let topContentMargin: CGFloat
    let dateControlMargin: CGFloat
    var timelineRail: MimmichTimelineRailLayout?
    @State private var pendingDate: Date?
    @State private var loadingMore = false
    private let maximumPeriodTileWidth: CGFloat = 150

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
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
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 420), spacing: 28)], spacing: 28) {
            ForEach(years) { year in
                Button { openYear(year) } label: { LibraryYearCard(model: model, year: year) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: year.id))
            }
        }
        .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)
        .padding(.vertical, 32)
        .scrollTargetLayout()
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.3) { ids in
            let shown = Set(ids)
            model.showing(sections: years.filter { shown.contains($0.id) }.flatMap(\.months))
        }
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
                    LibraryMonthMosaic(model: model, index: index, openPhoto: openPhoto)
                }
                .id(section.id)
            }
        }
        .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)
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
                            let undated = assets.filter { model.groupingDate(for: $0) == nil }.map(photo)
                            if !undated.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Button(section.title ?? String(localized: "Undated")) {
                                        openPeriod(.days, section.id, nil)
                                    }
                                    .font(.headline)
                                    .buttonStyle(.plain)
                                    periodTiles(undated)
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
        .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)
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
            periodTiles(period.photos)
        }
    }

    private func periodTiles(_ photos: [LibraryOverviewArrangement.Photo]) -> some View {
        let edge = maximumPeriodTileWidth * displayScale
        let rendition = DisplayThumbnail(size: .thumbnail, pixelWidth: edge, pixelHeight: edge, surface: .timeline)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: maximumPeriodTileWidth), spacing: 5)], spacing: 5) {
            ForEach(photos.prefix(12), id: \.id) { asset in
                Button { openPhoto(asset.id) } label: {
                    ThumbnailCell(asset: model.item(asset.id), isSelected: model.selection.contains(asset.id), size: .thumbnail,
                                  rendition: rendition)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(asset.date.map(ImmichDate.long) ?? String(localized: "Asset"))
            }
        }
    }

    private func periodTitle(_ period: LibraryOverviewArrangement.Period) -> String {
        guard mode == .weeks, let end = Calendar.current.date(byAdding: .day, value: 6, to: period.id) else {
            return ImmichDate.day(period.id)
        }
        return (period.id..<end).formatted(Date.IntervalFormatStyle(timeZone: TimeZone(secondsFromGMT: 0)!).month(.abbreviated).day())
    }
}

extension LibraryOverviewArrangement.Photo {
    init(_ item: AssetItem) { self.init(id: item.id, date: item.date, isVideo: item.isVideo) }
}

private struct LibraryYearCard: View {
    @Environment(LibrarySession.self) private var session
    let model: AssetGridModel
    let year: LibraryOverviewArrangement.Year

    var body: some View {
        let index = model.sections.firstIndex { $0.id == year.keyMonth }
        let photo = index.flatMap { model.sections[$0].assets }
            .flatMap { LibraryOverviewArrangement.picks($0.map(LibraryOverviewArrangement.Photo.init), limit: 1).first }
        RemoteThumbnail(pipeline: session.pipeline, assetID: photo?.id, size: .preview, sizedSurface: .timeline)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 12))
            .overlay(alignment: .topLeading) {
                Text(verbatim: year.id)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 6)
                    .padding(20)
            }
            .contentShape(.rect(cornerRadius: 12))
            .onAppear { if let index { model.ensureLoaded(index) } }
    }
}

private struct LibraryMonthMosaic: View {
    @Environment(LibrarySession.self) private var session
    let model: AssetGridModel
    let index: Int
    let openPhoto: (String) -> Void
    private let spacing = 12.0

    var body: some View {
        let assets = model.sections.indices.contains(index) ? model.sections[index].assets : nil
        let picks = assets.map { LibraryOverviewArrangement.picks($0.map(LibraryOverviewArrangement.Photo.init)) } ?? []
        Color.clear
            .aspectRatio(2.2, contentMode: .fit)
            .overlay {
                if picks.isEmpty {
                    RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5))
                } else {
                    GeometryReader { geometry in
                        // One large photo and the others beside it, as Photos' Months.
                        HStack(spacing: spacing) {
                            tile(picks[0])
                                .frame(width: picks.count > 1 ? (geometry.size.width - spacing) * (picks.count > 2 ? 2 / 3 : 1 / 2) : geometry.size.width)
                            if picks.count > 1 {
                                VStack(spacing: spacing) {
                                    ForEach(picks.dropFirst(), id: \.id) { tile($0) }
                                }
                            }
                        }
                    }
                }
            }
            .onAppear { model.ensureLoaded(index) }
    }

    private func tile(_ pick: LibraryOverviewArrangement.Pick) -> some View {
        Button { openPhoto(pick.id) } label: {
            RemoteThumbnail(pipeline: session.pipeline, assetID: pick.id, size: .preview, sizedSurface: .timeline)
                .clipShape(.rect(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    if let day = pick.day {
                        Text(verbatim: String(day))
                            .font(.title2.bold())
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.45), radius: 4)
                            .padding(12)
                    }
                }
                .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}
