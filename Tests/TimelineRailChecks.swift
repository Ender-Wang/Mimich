import Foundation

@main struct TimelineRailChecks {
    static func main() {
        checkGridWidths()
        checkSingleYear()
        let bounds: ClosedRange<CGFloat> = 60...660
        let first = "2026-11-01T00:00:00.000Z"
        let sections = [(first, 7), ("2026-08-01", 0), ("2026-05-01", 3), ("unknown", 5), ("2024-01-01", 10)]
        let rail = TimelineRailStops(sections: sections, current: "2026-05-01", bounds: bounds)
        precondition(rail.active == "2026")
        precondition(rail.labels.map(\.id) == ["start", "2026", "2024"])
        precondition(rail.labels.map(\.y) == [72, 360, 648])
        let firstYear = rail.expansion(at: rail.labels[1])!
        precondition(firstYear.anchor.id == "2026-05" && firstYear.arrivals.map(\.id) == ["2026-11"])
        let openFirst = rail.layout(firstYear, count: 12)
        precondition(openFirst.filter(\.isMonth).map(\.section) == [first, "2026-05-01"])
        precondition(openFirst.first { $0.pinned }?.y == rail.labels[1].y)
        precondition(rail.year(near: 72, in: rail.labels) == nil)
        precondition(rail.layout(nil, count: 0) == rail.labels)
        precondition(rail.destination(nil)?.id == "2026")
        precondition(rail.destination("2026-05")?.section == "2026-05-01")
        precondition(rail.destination("2026-08")?.id == "2026") // filtered month
        precondition(rail.destination("2023-01")?.id == "2026") // removed year
        precondition(rail.destination("start")?.isStart == true)
        let only = rail.expansion(at: rail.labels[2])!
        precondition(only.anchor.id == "2024-01" && only.arrivals.isEmpty)
        precondition(rail.adjacent(to: only.anchor, by: -1)?.id == "2026")
        precondition(rail.adjacent(to: only.anchor, by: 1) == nil)
        precondition(TimelineRailStops(sections: [("unknown", 1)], current: nil, bounds: bounds).labels.isEmpty)

        let dense = (1980...2025).flatMap { year in
            (1...12).map { month in (String(format: "%04d-%02d-01", year, month), month) }
        }
        for ascending in [true, false] {
            let ordered = ascending ? dense : dense.reversed()
            let short = TimelineRailStops(sections: Array(ordered.suffix(60)), current: nil, bounds: bounds)
            for marker in short.labels.dropFirst() {
                let expansion = short.expansion(at: marker)!
                precondition(expansion.upward != ascending)
                precondition(expansion.anchor.id == marker.id + "-01")
                let fixed = short.labels.filter { expansion.upward ? $0.y > marker.y : $0.y < marker.y }
                let expected = ordered.map { String($0.0.prefix(7)) }.filter { $0.hasPrefix(marker.id) }
                var previous = short.labels
                for count in 0...11 {
                    let stops = short.layout(expansion, count: count)
                    let months = stops.filter(\.isMonth)
                    precondition(months.map(\.id).sorted() == Array(expected.sorted().prefix(count + 1)))
                    let room = ascending ? bounds.upperBound - marker.y : marker.y - bounds.lowerBound
                    if room >= 12 + CGFloat(count) * expansion.pitch {
                        precondition(stops.first { $0.slotID == marker.id } == expansion.anchor)
                        precondition(fixed.allSatisfy { stops.contains($0) })
                        for month in months {
                            if let old = previous.first(where: { $0.id == month.id }) {
                                precondition(abs(month.y - old.y) < 0.01)
                            }
                        }
                    }
                    checkSpacing(stops, bounds: bounds)
                    previous = stops
                }
                precondition(previous.filter(\.isMonth).map(\.id) == expected)
                checkCollapse(short, expansion)
                for displaced in previous where !displaced.isMonth && !displaced.isStart && short.visibility(of: displaced) == 1 {
                    let moved = short.expansion(at: displaced, in: previous)!
                    let next = short.layout(moved, count: moved.arrivals.count)
                    checkSpacing(next, bounds: bounds)
                    let room = ascending ? bounds.upperBound - displaced.y : displaced.y - bounds.lowerBound
                    guard room >= 12 + 11 * moved.pitch else { continue }
                    precondition(next.first(where: \.pinned)?.y == displaced.y)
                    for neighbor in previous where !neighbor.isMonth {
                        if moved.upward ? neighbor.y > displaced.y : neighbor.y < displaced.y {
                            precondition(next.first { $0.id == neighbor.id }?.y == neighbor.y)
                        }
                    }
                }
            }
            for height: CGFloat in [310, 376, 600, 900] {
                let compact = TimelineRailStops(sections: ordered, current: "2001-06-01", bounds: 60...(60 + height))
                precondition(compact.labels.contains { $0.id == "2001" })
                precondition(compact.anchors.count == 47)
                checkNavigation(compact, ascending: ascending)
                for anchor in compact.anchors.dropFirst() {
                    precondition(compact.year(near: anchor.y, in: compact.labels) == anchor)
                    let expansion = compact.expansion(at: anchor)!
                    for exit in [expansion.anchor, expansion.arrivals[4], expansion.arrivals[10]] {
                        let wave = expansion.collapse(from: exit.id, count: 11)
                        for frame in 0...14 {
                            let stops = compact.layout(expansion, count: 11, collapse: wave, progress: Double(frame) / 14)
                            checkSpacing(stops, bounds: compact.bounds)
                        }
                    }
                    for count in 0...11 {
                        let stops = compact.layout(expansion, count: count)
                        // Crowded years slide off the edge without disappearing from the layout.
                        let years = stops.filter { !$0.isMonth }
                        precondition(years.map(\.id) == compact.labels.filter { $0.id != anchor.id }.map(\.id))
                        for year in years where !compact.bounds.contains(year.y) {
                            precondition(compact.visibility(of: year) == 0)
                        }
                        let steps = stops.filter(\.isMonth)
                        precondition(steps.count == count + 1 && steps.allSatisfy { $0.year == anchor.id })
                        precondition(Set(stops.map(\.slotID)).count == stops.count)
                        let room = ascending ? compact.bounds.upperBound - anchor.y : anchor.y - compact.bounds.lowerBound
                        if room >= 12 + CGFloat(count) * expansion.pitch {
                            precondition(stops.first { $0.pinned }?.y == anchor.y)
                            for marker in compact.labels where compact.labels.contains(anchor) && (expansion.upward ? marker.y > anchor.y : marker.y < anchor.y) {
                                precondition(stops.first { $0.id == marker.id }?.y == marker.y)
                            }
                        }
                        checkSpacing(stops, bounds: compact.bounds)
                    }
                }
            }
        }
        print("Timeline rail checks passed")
    }

    static func checkSingleYear() {
        let months = (4...12).map { (String(format: "2026-%02d-01", $0), $0 * 100) }
        for order in [months, Array(months.reversed())] {
            for height: CGFloat in [140, 740] {
                let rail = TimelineRailStops(sections: order, current: "2026-07-01", bounds: 0...height)
                precondition(rail.showsMonthsDirectly && rail.anchors.map(\.section) == order.map(\.0))
                precondition(rail.active == "2026-07" && rail.destination(nil)?.section == "2026-07-01")
                precondition(rail.labels.first?.isStart == true && rail.labels.last?.section == order.last?.0)
                if height == 740 { precondition(rail.labels.count == 9) }
                checkSpacing(rail.labels, bounds: rail.bounds)
                for (i, stop) in rail.anchors.enumerated() {
                    precondition(rail.destination(stop.id) == stop && rail.expansion(at: stop) == nil)
                    precondition(rail.year(near: stop.y, in: rail.labels) == nil)
                    precondition(rail.labels(including: stop).contains { $0.id == stop.id })
                    if i > 0 {
                        precondition(rail.adjacent(to: stop, by: -1) == rail.anchors[i - 1])
                        precondition(rail.adjacent(to: rail.anchors[i - 1], by: 1) == stop)
                    }
                }
            }
        }
        let one = TimelineRailStops(sections: [months[0]], current: nil, bounds: 0...700)
        precondition(one.labels.count == 1 && one.labels.first?.isStart == true)
    }

    static func checkNavigation(_ rail: TimelineRailStops, ascending: Bool) {
        let first = rail.destination("start")!
        precondition(rail.adjacent(to: first, by: -1) == nil)
        var previous = first
        for year in rail.anchors.dropFirst() {
            precondition(rail.adjacent(to: previous, by: 1) == year)
            precondition(rail.adjacent(to: year, by: -1) == previous)
            let labels = rail.labels(including: year)
            precondition(labels.count == rail.labels.count)
            precondition(labels.map(\.y) == rail.labels.map(\.y))
            precondition(labels.contains { $0.id == year.id && rail.visibility(of: $0) == 1 })
            let expansion = rail.expansion(at: year)!
            let rows = rail.layout(expansion, count: expansion.arrivals.count)
            var month: TimelineRailStops.Stop? = expansion.anchor
            let step = ascending ? 1 : -1
            for expected in [expansion.anchor] + expansion.arrivals {
                precondition(month?.id == expected.id && rail.destination(expected.year) == year)
                precondition(rows.contains { $0.id == expected.id && rail.visibility(of: $0) == 1 })
                month = rail.adjacent(to: expected, by: step)
            }
            precondition(month == rail.adjacent(to: year, by: step))
            precondition(rail.adjacent(to: expansion.anchor, by: -step) == rail.adjacent(to: year, by: -step))
            previous = year
        }
        precondition(rail.adjacent(to: previous, by: 1) == nil)
    }

    static func checkGridWidths() {
        let inset: CGFloat = 20
        let extra = TimelineRailStops.extraWidth(beyond: inset)
        let peak = TimelineRailStops.maximumScale
        precondition(TimelineRailStops.boundedScale(peak, pillWidth: 43) == peak)
        for width: CGFloat in [43, 69, TimelineRailStops.labelWidth] {
            precondition(TimelineRailStops.boundedScale(1, pillWidth: width) == 1)
            let zoom = TimelineRailStops.boundedScale(peak, pillWidth: width)
            precondition(zoom >= 1 && width * zoom <= TimelineRailStops.labelWidth + 0.01)
        }
        // At an exact column threshold, subtracting the rail before counting would lose a cell.
        for (width, size, count) in [(600.0, 420.0, 1), (1016, 200, 5), (1015, 200, 4), (1196, 56, 20)] {
            let full = GridColumns(width: width, size: size, spacing: 4)
            let timeline = GridColumns(width: width, size: size, spacing: 4, reserving: extra)
            precondition(full.count == count && full.reservedWidth == 0)
            precondition(timeline.count == full.count && timeline.items.count == count)
            let row = timeline.tileSide * CGFloat(count) + timeline.spacing * CGFloat(count - 1)
            precondition(abs(row + TimelineRailStops.width - (width + inset)) < 0.01)
        }
    }

    static func checkSpacing(_ stops: [TimelineRailStops.Stop], bounds: ClosedRange<CGFloat>) {
        let visible = stops.filter { $0.weight > 0 }
        for stop in visible where stop.isMonth {
            let radius = 12 * stop.weight
            precondition(stop.y - radius >= bounds.lowerBound - 0.01 && stop.y + radius <= bounds.upperBound + 0.01)
        }
        for (a, b) in zip(visible, visible.dropFirst()) {
            let radius: CGFloat = a.isMonth && b.isMonth ? 13 : 16
            precondition(b.y - a.y >= radius * (a.weight + b.weight) - 0.01, "\(a) overlaps \(b)")
        }
    }

    static func checkCollapse(_ rail: TimelineRailStops, _ expansion: TimelineRailStops.Expansion) {
        for count in [0, 1, 4, 11] {
            let months = ([expansion.anchor] + expansion.arrivals.prefix(count)).map(\.id)
            for (index, month) in months.enumerated() {
                let wave = expansion.collapse(from: month, count: count)
                if count > 0 {
                    precondition(months.filter { wave.weight($0, at: 0.05) < 1 } == [month])
                }
                for frame in 0...20 {
                    let t = Double(frame) / 20
                    let stops = rail.layout(expansion, count: count, collapse: wave, progress: t)
                    checkSpacing(stops, bounds: rail.bounds)
                    let rows = stops.filter { $0.isMonth && $0.weight > 0 }
                    for (a, b) in zip(rows, rows.dropFirst()) {
                        let distance = expansion.pitch * (a.weight + b.weight) / 2
                        precondition(abs(b.y - a.y - distance) < 0.01)
                    }
                    if index > 0 && index < count && count > 2 {
                        precondition(wave.weight(months[index - 1], at: t) == wave.weight(months[index + 1], at: t))
                    }
                    if frame == 20 {
                        precondition(rows.count == 1 && abs(rows[0].y - expansion.anchor.y) < 0.01)
                    }
                }
            }
        }
    }
}
