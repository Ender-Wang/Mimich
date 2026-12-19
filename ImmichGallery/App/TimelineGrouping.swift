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

    struct Group: Identifiable {
        let id: String
        let title: String?
        var slices: [Slice]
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
                groups.append(Group(id: "\(id)/\(run.indices.lowerBound)", title: title(for: run.start), slices: [slice]))
            }
            previousStart = run.start
        }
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
