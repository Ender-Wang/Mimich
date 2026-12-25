import Foundation

/// Filters always run from the earlier month to the later one. Only the display axis reverses.
struct MapTimeline {
    struct Month {
        let start: Date
        let lastDay: Date
        let count: Int

        var label: String { start.formatted(.dateTime.month(.abbreviated).year()) }
    }

    let months: [Month]
    let histogram: [CGFloat]

    init(_ buckets: [TimeBucket] = [], timeZone: TimeZone = .current) {
        // Bucket IDs encode a calendar month in UTC. The map's date pickers use local calendar days.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        months = buckets.compactMap { bucket -> Month? in
            guard let date = ImmichDate.parse(String(bucket.timeBucket.prefix(10))),
                  let start = local.date(from: utc.dateComponents([.year, .month], from: date)),
                  let next = local.date(byAdding: .month, value: 1, to: start),
                  let last = local.date(byAdding: .day, value: -1, to: next) else { return nil }
            return Month(start: start, lastDay: last, count: bucket.count)
        }.sorted { $0.start < $1.start }
        // Normalize once, so dragging the handles never rescales the quieter months.
        let peak = max(1, months.lazy.map(\.count).max() ?? 0)
        let scale = log1p(CGFloat(peak))
        histogram = months.map { log1p(CGFloat(max(0, $0.count))) / scale }
    }

    func selection(after: Date?, before: Date?) -> ClosedRange<Int>? {
        guard !months.isEmpty else { return nil }
        let first = after.flatMap { start in months.lastIndex { $0.start <= start } } ?? 0
        let last = before.map { end in months.lastIndex { $0.start < end } ?? 0 } ?? (months.count - 1)
        return min(first, last)...max(first, last)
    }

    func position(_ index: Int, order: GridOrder) -> CGFloat {
        guard months.count > 1 else { return 0.5 }
        let fraction = CGFloat(index) / CGFloat(months.count - 1)
        return order == .newestFirst ? 1 - fraction : fraction
    }

    func dragging(_ range: ClosedRange<Int>, from origin: CGFloat, to point: CGFloat, order: GridOrder) -> ClosedRange<Int> {
        let fraction = min(1, max(0, order == .newestFirst ? 1 - point : point))
        let index = Int((fraction * CGFloat(months.count - 1)).rounded())
        let start = position(range.lowerBound, order: order)
        let end = position(range.upperBound, order: order)
        // When the handles meet, the next drag can reopen the range in either direction.
        let movingStart = start == end ? index < range.lowerBound : abs(origin - start) <= abs(origin - end)
        return movingStart ? min(index, range.upperBound)...range.upperBound : range.lowerBound...max(index, range.lowerBound)
    }
}
