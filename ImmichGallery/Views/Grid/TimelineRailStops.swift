import Foundation

/// One chronological rail. Expanding a year makes room for its months on the same axis.
struct TimelineRailStops {
    static let pillHeight: CGFloat = 24
    private static let minimumStopGap: CGFloat = 8
    static let hitHeight: CGFloat = 28
    private static let pitch = pillHeight + minimumStopGap
    private static let compactPitch: CGFloat = 20

    struct Stop: Identifiable, Equatable {
        let id: String
        let section: String
        let date: Date?
        var count: Int
        var y: CGFloat = 0
        var fit: CGFloat = 1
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
    private let months: [String: [Stop]]
    let bounds: ClosedRange<CGFloat>

    init(sections: [(id: String, count: Int)], current: String?, bounds: ClosedRange<CGFloat>) {
        self.bounds = bounds
        var years: [Stop] = []
        var months: [String: [Stop]] = [:]
        var yearIndices: [String: Int] = [:]
        // Follow the grid order, retaining the exact bucket ID used by the scroll view.
        for (section, count) in sections where count > 0 {
            guard let date = ImmichDate.parse(String(section.prefix(10))) else { continue }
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
        self.months = months
        active = current == nil || current == years.first?.section ? years.first?.id : current.map { String($0.prefix(4)) }
        let height = bounds.upperBound - bounds.lowerBound
        let limit = Int((height + Self.minimumStopGap) / Self.pitch)
        let indices = Self.visibleIndices(years, limit: max(1, limit), active: active)
        // Carry the volume of omitted years into the next visible interval.
        let weights = zip(indices, [0] + indices).map { index, previous in
            years[(previous + 1)..<(index + 1)].reduce(0) { $0 + $1.count }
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
        anchors = indices.count < 2 ? labels : years
    }

    func year(near y: CGFloat, in stops: [Stop]) -> Stop? {
        guard bounds.contains(y), let closest = stops.min(by: { abs($0.y - y) < abs($1.y - y) }) else { return nil }
        // Between compressed year labels a short pause can reveal an omitted year.
        // Once expanded, track the displayed positions so months never trigger another expansion.
        if abs(closest.y - y) > Self.hitHeight / 2, !stops.contains(where: \.isMonth),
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

        // Decide spacing once. A newly inserted month never rescales the
        // previous months. At an edge, allow just enough overflow to keep
        // the entire year readable, even when the hovered year is last.
        let space = (upward ? anchor.y - bounds.lowerBound : bounds.upperBound - anchor.y) - Self.pillHeight / 2
        let intervals = CGFloat(max(1, steps.count))
        let minimum = min(Self.compactPitch, max(1, bounds.upperBound - bounds.lowerBound - Self.pillHeight) / intervals)
        // Reserve room for a neighboring year when possible.
        var pitch = steps.isEmpty ? Self.pitch : min(Self.pitch, max(minimum, space / (intervals + 1)))

        // Keep the actual positions when the pointer enters a displaced year.
        var stationary = (visible ?? labels).compactMap { stop -> Stop? in
            guard upward ? stop.y > anchor.y : stop.y < anchor.y else { return nil }
            guard stop.isMonth else { return stop }
            guard stop.pinned, var marker = anchors.first(where: { $0.id == stop.year }) else { return nil }
            marker.y = stop.y
            return marker
        }
        // When hovering an omitted year in a narrow gap, use that same
        // spacing throughout the stack, including as the first month closes.
        if !stationary.isEmpty {
            let i = upward ? 0 : stationary.count - 1
            let gap = abs(stationary[i].y - anchor.y)
            pitch = min(pitch, gap)
            stationary[i].fit = min(stationary[i].fit, gap / Self.pitch)
        }
        anchor.fit = pitch / Self.pitch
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
            rows[i].fit = anchor.fit
            position += rows[i].weight
        }

        let markers = labels.filter { upward ? $0.y < original.y : $0.y > original.y }
        let beyond = side(upward ? markers.reversed() : markers, anchor: anchor.y, pitch: pitch,
                          push: movement + span, upward: upward)
        var opposite = expansion.stationary
        if movement < -0.01 {
            opposite = side(upward ? opposite : opposite.reversed(), anchor: anchor.y, pitch: pitch,
                            push: -movement, upward: !upward)
            if !upward { opposite.reverse() }
        } else if movement > 0 {
            for i in opposite.indices { opposite[i].y += direction * movement }
        }
        return upward ? beyond.reversed() + rows.reversed() + opposite : opposite + rows + beyond
    }

    /// Pack the remaining year markers outward from the moving end of the month list.
    private func side(_ markers: [Stop], anchor: CGFloat, pitch: CGFloat, push: CGFloat, upward: Bool) -> [Stop] {
        let direction: CGFloat = upward ? -1 : 1
        let edge = upward ? bounds.lowerBound + Self.pillHeight / 2 : bounds.upperBound - Self.pillHeight / 2
        let origin = anchor + direction * push
        let space = (edge - origin) * direction
        let inset = pitch / 2
        let capacity = max(0, Int((space - inset) / Self.compactPitch + 0.5))
        var stops = Array(markers.prefix(capacity))
        guard !stops.isEmpty else { return [] }
        let step = min(Self.pitch, (space - inset) / (CGFloat(stops.count) - 0.5))
        var nearest = inset + step / 2
        for i in stops.indices {
            let farthest = space - CGFloat(stops.count - 1 - i) * step
            let pushed = (stops[i].y - anchor) * direction
            let distance = min(farthest, max(nearest, pushed))
            stops[i].y = origin + direction * distance
            stops[i].fit = step / Self.pitch
            nearest = distance + step
        }
        return stops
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
