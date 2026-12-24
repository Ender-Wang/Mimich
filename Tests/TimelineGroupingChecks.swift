import CoreGraphics
import Foundation

@main struct TimelineGroupingChecks {
    static func main() {
        checkSharedDays()
        checkJustifiedRows()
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

    private static func checkJustifiedRows() {
        let gallery = JustifiedGallery(width: 418, target: 100, spacing: 6)
        let dates = ["2026-12-23", "2026-12-20", "2026-12-19", "2026-12-18"].map(ImmichDate.parse)
        let assets = zip(dates, [1, 1, 4, 9]).flatMap { Array(repeating: $0, count: $1) }
        let ratios = [0.2, 0.75, 0.75, 0.5, 0.5, 0.75, 2, 2, 1.5, 1, 0.6, 1, 0.7, 1.2, 0.5]
        func ratio(_: Int, _ item: Int) -> Double? { ratios[item] }
        var grouping = TimelineGrouping(mode: .days)
        grouping.append(section: 0, id: "dec", runs: grouping.runs(count: assets.count) { assets[$0] })
        let groups = grouping.layout(columns: 4, gallery: gallery, ratio: ratio)
        precondition(groups.count == 2 && groups[0].days.map(\.columns) == [0..<1, 1..<2, 2..<6])
        let square = grouping.layout(columns: 4)
        precondition(groups[0].days.map(\.id) == square[0].days.map(\.id) + [square[1].id],
                     "Date pills must keep their identities as a separate day joins a shared row")
        precondition(groups[0].rows.count == 1 && groups[1].rows.first?.indices == 6..<8)
        let shared = gallery.tiles(in: groups[0].rows[0], days: groups[0].days, ratio: ratio)
        precondition(shared[1].frame.minX >= 34 + 12)
        precondition(abs(shared[2].frame.minX - shared[1].frame.maxX - 12) < 0.001)
        precondition(abs(shared[3].frame.minX - shared[2].frame.maxX - 6) < 0.001)
        precondition(groups.flatMap(\.rows).flatMap(\.indices) == Array(assets.indices))

        for width: CGFloat in [168, 412, 890, 1430] {
            let layout = JustifiedGallery(width: width, target: 100, spacing: 6)
            for group in grouping.layout(columns: 4, gallery: layout, ratio: ratio) {
                for row in group.rows {
                    let tiles = layout.tiles(in: row, days: group.days, ratio: ratio)
                    precondition(tiles.first?.frame.minX == 0 && tiles.last!.frame.maxX <= width + 0.001)
                    if row.id != group.rows.last?.id {
                        precondition(abs(tiles.last!.frame.maxX - width) < 0.001)
                    } else {
                        precondition(row.height <= layout.target)
                    }
                    for tile in tiles {
                        precondition(abs(tile.frame.width / tile.frame.height - ratios[tile.index]) < 0.001)
                    }
                    for (left, right) in zip(tiles, tiles.dropFirst()) {
                        precondition(abs(right.frame.minX - left.frame.maxX - right.leading - layout.spacing) < 0.001)
                    }
                }
            }
        }
        var loading = TimelineGrouping(mode: .months)
        loading.appendBucket(section: 0, id: "jan", title: nil, count: 9)
        let placeholders = loading.layout(columns: 4, gallery: gallery)[0].rows
        precondition(placeholders.map(\.indices) == [0..<4, 4..<8, 8..<9])
        let loaded = loading.layout(columns: 4, gallery: gallery) { _, _ in 2 }[0].rows
        precondition(loaded.last?.indices == 8..<9 && loaded.last?.height == 100)
        precondition(loaded[0].indices == 0..<2 && loaded[0].id.start == placeholders[0].id.start)
        precondition(Set(loaded.map(\.id)).isDisjoint(with: placeholders.map(\.id)))

        // The second placeholder and the first row of a new day both start at item five.
        // That row must be rebuilt with seven portraits, then reflow to five on resize.
        let wide = JustifiedGallery(width: 1266, target: 248.4, spacing: 6)
        let narrow = JustifiedGallery(width: 977, target: 239.75, spacing: 6)
        var month = TimelineGrouping(mode: .days)
        month.appendBucket(section: 0, id: "dec", title: nil, count: 15)
        let placeholder = month.layout(columns: 5, gallery: wide)[0].rows[1]
        month = TimelineGrouping(mode: .days)
        month.append(section: 0, id: "dec", runs: month.runs(count: 15) { dates[$0 < 5 ? 0 : 1] })
        let seven = month.layout(columns: 5, gallery: wide) { _, _ in 0.75 }[1].rows[0]
        let five = month.layout(columns: 4, gallery: narrow) { _, _ in 0.75 }[1].rows[0]
        precondition(placeholder.indices == 5..<10 && seven.indices == 5..<12 && five.indices == 5..<10)
        precondition(placeholder.id != seven.id && seven.id == five.id)
        precondition([0.0, -1, .nan, .infinity].allSatisfy { JustifiedGallery.aspect($0) == 1 })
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
