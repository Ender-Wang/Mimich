import CoreGraphics
import Foundation

/// The calendar unit that starts a new section in the Photos and Videos grids.
enum LibraryMode: String, CaseIterable, Identifiable {
    case days, weeks, months, years
    var id: Self { self }
    var title: LocalizedStringResource {
        switch self {
        case .years: "Years"
        case .months: "Months"
        case .days: "Days"
        case .weeks: "Weeks"
        }
    }

    var symbol: String {
        switch self {
        case .days: "sun.max"
        case .weeks: "7.circle"
        case .months: "calendar"
        case .years: "square.grid.4x3.fill"
        }
    }
}

/// Calendar sections are independent of the month buckets used for loading and scrolling.
struct TimelineGrouping {
    struct Run {
        let start: Date?
        let indices: Range<Int>
    }

    struct Slice {
        let section: Int
        let indices: Range<Int>
    }

    struct Day: Identifiable {
        // Keep the original header identity when a day joins or leaves a shared row.
        let id: String
        let date: Date
        let title: String
        let columns: Range<Int>
        static let extraSpacing: CGFloat = 6
        var trailing: CGFloat = 0
    }

    struct Group: Identifiable {
        let id: String
        let title: String?
        var slices: [Slice]
        var date: Date?
        var days: [Day] = []
        var rows: [JustifiedGallery.Row] = []

        // Keep one contiguous slice so the lazy grid retains one stable ID per asset.
        mutating func pack(_ next: Group, columns: Int, gallery: JustifiedGallery?, ratio: (Int, Int) -> Double?) -> Bool {
            guard let date, let title, let nextDate = next.date, let nextTitle = next.title,
                  slices.count == 1, next.slices.count == 1 else { return false }
            let first = slices[0], second = next.slices[0]
            guard first.section == second.section, first.indices.upperBound == second.indices.lowerBound else { return false }
            let combined = first.indices.lowerBound..<second.indices.upperBound
            if gallery == nil, combined.count > columns { return false }
            var candidate = days
            if candidate.isEmpty { candidate.append(Day(id: id, date: date, title: title, columns: 0..<first.indices.count)) }
            candidate.append(Day(id: next.id, date: nextDate, title: nextTitle, columns: first.indices.count..<combined.count))
            if let gallery {
                guard let row = gallery.sharedRow(section: first.section, indices: combined, days: &candidate, ratio: ratio) else { return false }
                rows = [row]
            }
            days = candidate
            slices[0] = Slice(section: first.section, indices: combined)
            return true
        }
    }

    let mode: LibraryMode
    private let calendar: Calendar
    private(set) var groups: [Group] = []
    private var previousStart: Date?

    init(mode: LibraryMode, firstWeekday: Int = Calendar.autoupdatingCurrent.firstWeekday) {
        self.mode = mode
        // Immich stores local wall-clock timestamps as UTC. Respect the user's week boundary.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.firstWeekday = firstWeekday
        self.calendar = calendar
    }

    /// Keep the original order and indices. A half-open interval works in either sort direction.
    func runs(count: Int, dateAt: (Int) -> Date?) -> [Run] {
        let unit: Calendar.Component = switch mode {
        case .days: .day
        case .weeks: .weekOfYear
        case .months: .month
        case .years: .year
        }
        var result: [Run] = []
        var lower = 0
        while lower < count {
            let interval = dateAt(lower).flatMap { calendar.dateInterval(of: unit, for: $0) }
            var upper = lower + 1
            while upper < count {
                if let date = dateAt(upper) {
                    guard let interval, date >= interval.start, date < interval.end else { break }
                } else if interval != nil { break }
                upper += 1
            }
            result.append(Run(start: interval?.start, indices: lower..<upper))
            lower = upper
        }
        return result
    }

    /// Adjacent months can share a week or year. Keep their cells in one grid section.
    mutating func append(section: Int, id: String, runs: [Run]) {
        for run in runs {
            let slice = Slice(section: section, indices: run.indices)
            if let start = run.start, start == previousStart {
                groups[groups.count - 1].slices.append(slice)
            } else {
                groups.append(Group(id: "\(id)/\(run.indices.lowerBound)", title: title(for: run.start), slices: [slice], date: run.start))
            }
            previousStart = run.start
        }
    }

    /// Finish joining dates across loading boundaries before deciding which days fit together.
    /// Separate month buckets keep independent rail targets as neighboring months load.
    func layout(columns: Int, gallery: JustifiedGallery? = nil, ratio: (Int, Int) -> Double? = { _, _ in nil }) -> [Group] {
        guard gallery != nil || (mode == .days && columns > 1) else { return groups }
        var result: [Group] = []
        for group in groups {
            if mode == .days, !result.isEmpty,
               result[result.count - 1].pack(group, columns: columns, gallery: gallery, ratio: ratio) { continue }
            result.append(group)
        }
        if let gallery {
            for index in result.indices where result[index].rows.isEmpty {
                let rows = gallery.rows(for: result[index], ratio: ratio)
                result[index].rows = rows
            }
        }
        return result
    }

    mutating func appendBucket(section: Int, id: String, title: String?, count: Int) {
        guard count > 0 else { return }
        if mode == .years, let date = ImmichDate.parse(String(id.prefix(10))),
           let start = calendar.dateInterval(of: .year, for: date)?.start {
            append(section: section, id: id, runs: [Run(start: start, indices: 0..<count)])
        } else {
            previousStart = nil
            groups.append(Group(id: "\(id)/0", title: title, slices: [Slice(section: section, indices: 0..<count)]))
        }
    }

    private func title(for start: Date?) -> String {
        guard let start else { return String(localized: "Undated") }
        switch mode {
        case .days: return ImmichDate.day(start)
        case .weeks:
            let last = calendar.date(byAdding: .day, value: 6, to: start)!
            return (start..<last).formatted(Date.IntervalFormatStyle(timeZone: .gmt).month(.abbreviated).day().year())
        case .months: return start.formatted(Date.FormatStyle(timeZone: .gmt).month(.wide).year())
        case .years: return start.formatted(Date.FormatStyle(timeZone: .gmt).year())
        }
    }
}

/// Natural Aspect uses the square grid's pitch as a target. Keep compact row ranges
/// for scrolling and compute individual frames only for rows that come into view.
struct JustifiedGallery: Equatable {
    let width: CGFloat
    let target: CGFloat
    let spacing: CGFloat

    struct Row: Identifiable {
        struct ID: Hashable {
            let section: Int
            let start: Int
            let isPlaceholder: Bool
        }
        let section: Int
        let indices: Range<Int>
        let height: CGFloat
        // A loaded date can start at the same index as a square placeholder row.
        // Reusing its lazy grid identity would retain the placeholder's cell frames.
        var isPlaceholder = false
        var id: ID { ID(section: section, start: indices.lowerBound, isPlaceholder: isPlaceholder) }
    }

    struct Tile: Identifiable {
        let index: Int
        let frame: CGRect
        let leading: CGFloat
        var id: Int { index }
    }

    static func aspect(_ value: Double?) -> CGFloat {
        guard let value, value.isFinite, value > 0 else { return 1 }
        return value
    }

    /// A shared header must fit on a single row, including the extra space between dates.
    func sharedRow(section: Int, indices: Range<Int>, days: inout [TimelineGrouping.Day],
                   ratio: (Int, Int) -> Double?) -> Row? {
        let minimumHeight = target * 0.9
        var available = width - CGFloat(indices.count - 1) * spacing - CGFloat(days.count - 1) * TimelineGrouping.Day.extraSpacing
        var sum: CGFloat = 0
        for i in days.indices {
            let columns = days[i].columns
            var dayRatio: CGFloat = 0
            for column in columns {
                dayRatio += Self.aspect(ratio(section, indices.lowerBound + column))
                if (sum + dayRatio) * minimumHeight > available { return nil }
            }
            // Leave room for a two-digit day even above a very narrow screenshot.
            let minimumWidth = dayRatio * minimumHeight + CGFloat(columns.count - 1) * spacing
            days[i].trailing = max(0, 34 - minimumWidth)
            available -= days[i].trailing
            sum += dayRatio
        }
        guard sum * minimumHeight <= available else { return nil }
        return Row(section: section, indices: indices, height: min(target, available / sum))
    }

    func rows(for group: TimelineGrouping.Group, ratio: (Int, Int) -> Double?) -> [Row] {
        var rows: [Row] = []
        for slice in group.slices {
            let section = slice.section
            // Unloaded months need scroll targets, but no per-asset measurements.
            if ratio(section, slice.indices.lowerBound) == nil {
                let count = max(1, Int(((width + spacing) / (target + spacing)).rounded()))
                for start in stride(from: slice.indices.lowerBound, to: slice.indices.upperBound, by: count) {
                    rows.append(Row(section: section, indices: start..<min(start + count, slice.indices.upperBound),
                                    height: target, isPlaceholder: true))
                }
                continue
            }
            var start = slice.indices.lowerBound
            while start < slice.indices.upperBound {
                var end = start
                var sum: CGFloat = 0
                var height = CGFloat.infinity
                while end < slice.indices.upperBound {
                    let next = sum + Self.aspect(ratio(section, end))
                    let fit = (width - CGFloat(end - start) * spacing) / next
                    // Choose the break on either side of the target that changes the height less.
                    if end > start, (fit <= 0 || height - target < target - fit) { break }
                    height = fit
                    sum = next
                    end += 1
                    if height <= target { break }
                }
                if end == slice.indices.upperBound { height = min(target, height) }
                rows.append(Row(section: section, indices: start..<end, height: height))
                start = end
            }
        }
        return rows
    }

    func tiles(in row: Row, days: [TimelineGrouping.Day], ratio: (Int, Int) -> Double?) -> [Tile] {
        var x: CGFloat = 0
        return row.indices.map { index in
            var leading: CGFloat = 0
            if let previous = days.first(where: { $0.columns.upperBound == index - row.indices.lowerBound }) {
                leading = previous.trailing + TimelineGrouping.Day.extraSpacing
                x += leading
            }
            let width = Self.aspect(ratio(row.section, index)) * row.height
            defer { x += width + spacing }
            return Tile(index: index, frame: CGRect(x: x, y: 0, width: width, height: row.height), leading: leading)
        }
    }
}
