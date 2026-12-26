import Foundation

/// One chronological rail. Expanding a year makes room for its months on the same axis.
struct TimelineRailStops {
    // A four-digit year occupies about 44 pt. Months can grow into the two 16 pt margins.
    static let width: CGFloat = 76
    static let maximumScale: CGFloat = 1.24
    static let labelWidth = width - 4

    // Limit hover zoom to the available space while keeping the resting type at full size.
    static func boundedScale(_ scale: CGFloat, pillWidth: CGFloat) -> CGFloat {
        min(scale, max(1, labelWidth / max(1, pillWidth)))
    }

    static func extraWidth(beyond trailingInset: CGFloat) -> CGFloat {
        max(0, width - trailingInset)
    }

    static let pillHeight: CGFloat = 24
    private static let minimumStopGap: CGFloat = 8
    static let hitHeight: CGFloat = 28
    private static let pitch = pillHeight + minimumStopGap

    struct Stop: Identifiable, Equatable {
        let id: String
        let section: String
        let date: Date?
        var count: Int
        var y: CGFloat = 0
        var pinned = false
        var weight: CGFloat = 1

        var isStart: Bool { id == "start" }
        var isMonth: Bool { date != nil && !isStart }
        var year: String { String(section.prefix(4)) }
        var slotID: String { pinned ? year : id }
        var title: String {
            guard let date else { return id }
            return date.formatted(Date.FormatStyle(timeZone: .gmt).month(.abbreviated).year())
        }
    }

    let labels: [Stop]
    let anchors: [Stop]
    let active: String?
    let showsMonthsDirectly: Bool
    private let months: [String: [Stop]]
    let bounds: ClosedRange<CGFloat>

    static func sectionDate(_ id: String, count: Int) -> Date? {
        count > 0 ? ImmichDate.parse(String(id.prefix(10))) : nil
    }

    init(sections: [(id: String, count: Int)], current: String?, bounds: ClosedRange<CGFloat>) {
        self.bounds = bounds
        var years: [Stop] = []
        var months: [String: [Stop]] = [:]
        var yearIndices: [String: Int] = [:]
        // Follow the grid order, retaining the exact bucket ID used by the scroll view.
        for (section, count) in sections {
            guard let date = Self.sectionDate(section, count: count) else { continue }
            let year = String(section.prefix(4))
            let month = String(section.prefix(7))
            if years.isEmpty {
                years.append(Stop(id: "start", section: section, date: date, count: 0))
            }
            if let index = yearIndices[year] {
                years[index].count += count
            } else {
                yearIndices[year] = years.count
                years.append(Stop(id: year, section: section, date: nil, count: count))
            }
            if months[year]?.contains(where: { $0.id == month }) != true {
                months[year, default: []].append(Stop(id: month, section: section, date: date, count: count))
            }
        }
        // A single year has no other years to navigate between. The start
        // pill already represents the first month, so offer it only once.
        showsMonthsDirectly = months.count == 1
        if showsMonthsDirectly, let dates = months.values.first {
            years = Array(years.prefix(1)) + dates.dropFirst()
        }
        self.months = showsMonthsDirectly ? [:] : months
        let length = showsMonthsDirectly ? 7 : 4
        active = current == nil || current == years.first?.section ? years.first?.id : current.map { String($0.prefix(length)) }
        let height = bounds.upperBound - bounds.lowerBound
        let limit = Int((height + Self.minimumStopGap) / Self.pitch)
        let indices = Self.visibleIndices(years, limit: max(1, limit), active: active)
        // Single-year months keep stable spacing as counts refresh. On a
        // year rail, carry omitted years' volume into the next interval.
        let weights = zip(indices, [0] + indices).map { index, previous in
            if months.count == 1 { return index - previous }
            return years[(previous + 1)..<(index + 1)].reduce(0) { $0 + $1.count }
        }
        let centers = Self.positions(weights, height: height)
        for (index, center) in zip(indices, centers) { years[index].y = bounds.lowerBound + center }
        labels = indices.map { years[$0] }
        // On compact rails, keep the intervening years reachable in the gaps between labels.
        for (a, b) in zip(indices, indices.dropFirst()) where b > a + 1 {
            let gap = years[b].y - years[a].y - Self.hitHeight
            let start = years[a].y + Self.hitHeight / 2
            for i in (a + 1)..<b {
                years[i].y = start + gap * (CGFloat(i - a) - 0.5) / CGFloat(b - a - 1)
            }
        }
        anchors = years
    }

    // Keyboard and accessibility navigation follow the dates, independent of
    // which labels fit or have finished animating under the pointer.
    func destination(_ id: String?) -> Stop? {
        if let id {
            if let direct = anchors.first(where: { $0.id == id }) { return direct }
            if showsMonthsDirectly, let first = anchors.first, first.section.prefix(7) == id { return first }
            let year = String(id.prefix(4))
            if let month = months[year]?.first(where: { $0.id == id }) { return month }
            if let parent = anchors.first(where: { $0.id == year }) { return parent }
        }
        return anchors.first { $0.id == active } ?? anchors.first
    }

    func adjacent(to stop: Stop, by step: Int) -> Stop? {
        if stop.isMonth, let dates = months[stop.year],
           let index = dates.firstIndex(where: { $0.id == stop.id }), dates.indices.contains(index + step) {
            return dates[index + step]
        }
        let id = stop.isMonth && !showsMonthsDirectly ? stop.year : stop.id
        guard let index = anchors.firstIndex(where: { $0.id == id }), anchors.indices.contains(index + step) else { return nil }
        return anchors[index + step]
    }

    // A compressed rail can omit the focused year. Borrow a neighboring
    // label's slot without changing the grid width or the pointer's anchors.
    func labels(including stop: Stop) -> [Stop] {
        guard !labels.contains(where: { $0.id == stop.id }) else { return labels }
        let candidates = labels.count > 2 ? labels.dropFirst().dropLast() : labels[...]
        let nearest = candidates.indices.min { abs(labels[$0].y - stop.y) < abs(labels[$1].y - stop.y) }
        guard let index = nearest else { return labels }
        var result = labels
        result[index] = stop
        result[index].y = labels[index].y
        return result
    }

    func year(near y: CGFloat, in stops: [Stop]) -> Stop? {
        guard !showsMonthsDirectly else { return nil }
        guard bounds.contains(y), let closest = stops.min(by: { abs($0.y - y) < abs($1.y - y) }) else { return nil }
        // Between compressed year labels a short pause can reveal an omitted year.
        // Once expanded, track the displayed positions so months never trigger another expansion.
        if labels.count > 1, abs(closest.y - y) > Self.hitHeight / 2, !stops.contains(where: \.isMonth),
           let hidden = anchors.min(by: { abs($0.y - y) < abs($1.y - y) }), abs(hidden.y - y) <= Self.hitHeight / 2 {
            return hidden.isStart ? nil : hidden
        }
        return closest.isMonth || closest.isStart || abs(closest.y - y) > Self.hitHeight / 2 ? nil : closest
    }

    struct Expansion: Equatable {
        let anchor: Stop
        let upward: Bool
        let stationary: [Stop]
        let arrivals: [Stop]
        let pitch: CGFloat

        func collapse(from month: String?, count: Int) -> Collapse {
            let shown = ([anchor] + arrivals.prefix(count)).map(\.id)
            return Collapse(months: shown, exit: month)
        }
    }

    struct Collapse {
        private let delays: [String: Double]
        private static let shrink = 0.118
        let duration: Double

        init(months: [String], exit: String?) {
            let last = months.count - 1
            let center = months.firstIndex { $0 == exit } ?? last
            // Keep the farthest pill to become the year. Tie-break toward January.
            let survivor = center < last - center ? last : 0
            let steps = abs(survivor - center)
            let interval = min(0.062, 0.31 / Double(max(1, steps - 1)))
            duration = steps == 0 ? 0 : Double(steps - 1) * interval + Self.shrink
            var delays: [String: Double] = [:]
            for i in months.indices where i != survivor {
                delays[months[i]] = Double(abs(i - center)) * interval
            }
            self.delays = delays
        }

        func weight(_ id: String, at progress: Double) -> CGFloat {
            guard let delay = delays[id] else { return 1 }
            if progress >= 1 { return 0 }
            let t = min(1, max(0, (progress * duration - delay) / Self.shrink))
            return 1 - t * t * (3 - 2 * t)
        }
    }

    func expansion(at year: Stop, in visible: [Stop]? = nil) -> Expansion? {
        guard var steps = months[year.id], let first = steps.first, let last = steps.last else { return nil }
        // Reveal the earliest available month first in either grid order.
        let upward = first.id > last.id
        if upward { steps.reverse() }
        var anchor = steps.removeFirst()
        anchor.y = year.y
        anchor.pinned = true

        // Only tighten the inter-month spacing if the months alone need the whole rail.
        let available = bounds.upperBound - bounds.lowerBound - Self.pillHeight
        let pitch = min(Self.pitch, max(1, available / CGFloat(max(1, steps.count))))

        // Keep the actual positions when the pointer enters a displaced year.
        let stationary = (visible ?? labels).compactMap { stop -> Stop? in
            guard upward ? stop.y > anchor.y : stop.y < anchor.y else { return nil }
            guard stop.isMonth else { return stop }
            guard stop.pinned, var marker = anchors.first(where: { $0.id == stop.year }) else { return nil }
            marker.y = stop.y
            return marker
        }

        return Expansion(anchor: anchor, upward: upward, stationary: stationary, arrivals: steps, pitch: pitch)
    }

    func layout(_ expansion: Expansion?, count: Int, collapse: Collapse? = nil, progress: Double = 0) -> [Stop] {
        guard let expansion, let original = anchors.first(where: { $0.id == expansion.anchor.year }) else { return labels }
        let upward = expansion.upward
        let direction: CGFloat = upward ? -1 : 1
        let anchor = expansion.anchor
        let pitch = expansion.pitch
        var rows: [Stop] = [anchor] + expansion.arrivals.prefix(count)
        for i in rows.indices { rows[i].weight = collapse?.weight(rows[i].id, at: progress) ?? 1 }
        let remaining = rows.reduce(0) { $0 + $1.weight }

        // Share the closing motion across the gap, then settle the last
        // month back into the year slot, as in the cursor-first animation.
        let span = (remaining - 1) * pitch
        let fraction = (remaining - 1) / CGFloat(max(1, rows.count - 1))
        let shift = (CGFloat(rows.count) - remaining) * pitch * 0.5 * fraction * fraction
        let edge = upward ? bounds.lowerBound + Self.pillHeight / 2 : bounds.upperBound - Self.pillHeight / 2
        let oppositeEdge = bounds.lowerBound + bounds.upperBound - edge
        // At an endpoint a shrinking row can use only the padding still inside the rail.
        let pad = max(0, (pitch - Self.pillHeight) / 2)
        let leading = rows.first { $0.weight > 0 }?.weight ?? 1
        let trailing = rows.last { $0.weight > 0 }?.weight ?? 1
        let lower = (oppositeEdge - anchor.y) * direction + pad * (1 - leading)
        let upper = (edge - anchor.y) * direction - span - pad * (1 - trailing)
        let movement = min(upper, max(lower, shift))
        // Shrinking a pill removes exactly that fraction of its slot.
        var position: CGFloat = -0.5
        for i in rows.indices {
            let center = position + rows[i].weight / 2
            rows[i].y = anchor.y + direction * (movement + center * pitch)
            position += rows[i].weight
        }

        let markers = labels.filter { upward ? $0.y < original.y : $0.y > original.y }
        let beyond = pushed(upward ? markers.reversed() : markers,
                            from: anchor.y + direction * (movement + span), direction: direction)
        let opposite = pushed(upward ? expansion.stationary : expansion.stationary.reversed(),
                              from: anchor.y + direction * movement, direction: -direction)
        return upward ? beyond.reversed() + rows.reversed() + opposite : opposite.reversed() + rows + beyond
    }

    // Keep every year in the layout so it can slide back from the same edge.
    private func pushed(_ years: [Stop], from origin: CGFloat, direction: CGFloat) -> [Stop] {
        var previous = origin
        return years.map { year in
            var marker = year
            if (marker.y - previous) * direction < Self.pitch - 0.01 {
                marker.y = previous + direction * Self.pitch
            }
            previous = marker.y
            return marker
        }
    }

    func visibility(of stop: Stop) -> CGFloat {
        guard !stop.isMonth else { return 1 }
        let distance = min(stop.y - bounds.lowerBound, bounds.upperBound - stop.y)
        return min(1, max(0, distance / (Self.pillHeight / 2)))
    }

    private static func visibleIndices(_ all: [Stop], limit: Int, active: String? = nil) -> [Int] {
        guard limit >= 2 else { return Array(all.indices.prefix(limit)) }
        guard all.count > limit else { return Array(all.indices) }
        let last = all.count - 1
        var indices = (0..<limit).map { $0 * last / (limit - 1) }
        if limit > 2, let activeIndex = all.firstIndex(where: { $0.id == active }), !indices.contains(activeIndex),
           let closest = (1..<(limit - 1)).min(by: { abs(indices[$0] - activeIndex) < abs(indices[$1] - activeIndex) }) {
            indices[closest] = activeIndex
            indices.sort()
        }
        return indices
    }

    private static func positions(_ counts: [Int], height: CGFloat) -> [CGFloat] {
        let firstCenter = pillHeight / 2
        guard counts.count > 1 else { return counts.isEmpty ? [] : [firstCenter] }
        let minimum = pitch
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
