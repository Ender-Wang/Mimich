import Foundation

@main struct TimelineGroupingChecks {
    static func main() {
        checkSharedDays()
        let sunday = ImmichDate.parse("2026-12-13")!
        let week = (0..<35).map { sunday.addingTimeInterval(Double($0 / 5) * 86400) }
        for mode in LibraryMode.allCases {
            let groups = grouped([week], mode: mode)
            precondition(groups.count == (mode == .days ? 7 : 1))
            precondition(groups.allSatisfy { $0.title != nil })
        }

        // A week can span two month buckets and two calendar years, in either sort direction.
        let dec = ["2026-12-26", "2026-12-27", "2026-12-31"].map(ImmichDate.parse)
        let jan = ["2027-01-01", "2027-01-02", "2027-01-03"].map(ImmichDate.parse)
        for buckets in [[dec, jan], [Array(jan.reversed()), Array(dec.reversed())]] {
            let weeks = grouped(buckets, mode: .weeks)
            precondition(weeks.count == 3)
            precondition(weeks[1].slices.map(\.indices) == [1..<3, 0..<2])
            precondition(grouped(buckets, mode: .months).count == 2)
            precondition(grouped(buckets, mode: .years).count == 2)
            precondition(grouped(buckets, mode: .days).count == 6)
        }
        let mondayWeeks = grouped([dec, jan], mode: .weeks, firstWeekday: 2)
        precondition(mondayWeeks.count == 2)
        precondition(mondayWeeks.last?.slices.map(\.indices) == [2..<3, 0..<3])

        // Empty buckets don't break a year. The same year spans unloaded and loaded months.
        let feb = ImmichDate.parse("2027-02-01")!
        let months = [jan, [], [feb]]
        precondition(grouped(months, mode: .years).count == 1)
        precondition(grouped(months, mode: .months).count == 2)
        var loading = TimelineGrouping(mode: .years)
        loading.appendBucket(section: 0, id: "2027-02-01T00:00:00.000Z", title: nil, count: 300)
        loading.append(section: 1, id: "2027-01-01", runs: loading.runs(count: jan.count) { jan[$0] })
        precondition(loading.groups.count == 1 && loading.groups[0].slices.map(\.indices) == [0..<300, 0..<3])

        // Neither missing dates nor a page boundary may drop items or change their order.
        for mode in LibraryMode.allCases {
            let groups = grouped([[sunday, nil, nil, sunday]], mode: mode)
            precondition(groups.map { $0.slices[0].indices } == [0..<1, 1..<3, 3..<4])
            precondition(groups[1].title == String(localized: "Undated"))
            precondition(grouped([[], []], mode: mode).isEmpty)
            precondition(grouped([[sunday], [sunday]], mode: mode).count == 1)
        }
        print("Timeline grouping checks passed for all four modes.")
    }

    private static func checkSharedDays() {
        let dates = ["2026-12-23", "2026-12-20", "2026-12-19", "2026-12-18", "2026-12-16", "2026-12-13"]
            .map(ImmichDate.parse)
        let assets = zip(dates, [1, 1, 4, 2, 5, 8]).flatMap { Array(repeating: $0, count: $1) }
        let six = grouped([assets], mode: .days, columns: 6)
        precondition(six.map { $0.slices[0].indices } == [0..<6, 6..<8, 8..<13, 13..<21])
        precondition(six[0].days.map(\.columns) == [0..<1, 1..<2, 2..<6])
        precondition(six[0].days.map(\.date) == dates.prefix(3).compactMap { $0 })
        let narrow = grouped([assets], mode: .days, columns: 3)
        precondition(narrow.map { $0.slices[0].indices } == [0..<2, 2..<6, 6..<8, 8..<13, 13..<21])
        let ascending = grouped([Array(assets.reversed())], mode: .days, columns: 6)
        precondition(ascending.last?.days.map(\.columns) == [0..<1, 1..<2])
        let unknown = grouped([[dates[0], nil, dates[1]]], mode: .days, columns: 6)
        precondition(unknown.count == 3)
        let boundary = grouped([[dates[0]], [ImmichDate.parse("2026-11-30")]], mode: .days, columns: 6)
        precondition(boundary.count == 2)
        let split = grouped([[dates[0], dates[1]], [dates[1], dates[1], dates[2]]], mode: .days, columns: 3)
        precondition(split.count == 3 && split[1].days.isEmpty && split[1].slices.map(\.indices) == [1..<2, 0..<2])
        for mode in [LibraryMode.weeks, .months, .years] {
            let original = grouped([assets], mode: mode)
            precondition(grouped([assets], mode: mode, columns: 40).map(\.id) == original.map(\.id))
        }
    }

    /// Every input position must remain addressable exactly once by its original bucket and item index.
    private static func grouped(_ buckets: [[Date?]], mode: LibraryMode, firstWeekday: Int = 1, columns: Int = 1) -> [TimelineGrouping.Group] {
        var grouping = TimelineGrouping(mode: mode, firstWeekday: firstWeekday)
        for (index, dates) in buckets.enumerated() {
            let runs = grouping.runs(count: dates.count) { dates[$0] }
            grouping.append(section: index, id: String(index), runs: runs)
        }
        let groups = grouping.layout(columns: columns)
        let slices = groups.flatMap(\.slices)
        precondition(Set(groups.map(\.id)).count == groups.count)
        precondition(slices.map(\.section) == slices.map(\.section).sorted())
        for index in buckets.indices {
            precondition(slices.filter { $0.section == index }.flatMap(\.indices) == Array(buckets[index].indices))
        }
        return groups
    }
}
