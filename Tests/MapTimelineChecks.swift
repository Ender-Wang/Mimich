import Foundation

@main struct MapTimelineChecks {
    static func main() {
        let buckets = ["2024-04-01", "2024-02-01T00:00:00.000Z", "invalid", "2024-01-01"]
            .map { TimeBucket(timeBucket: $0, count: 3) }
        precondition(MapTimeline().selection(after: nil, before: nil) == nil)
        let single = MapTimeline([buckets[0]])
        precondition(single.selection(after: nil, before: nil) == 0...0)
        precondition(single.position(0, order: .newestFirst) == 0.5)

        // A busy month must not flatten the rest of the histogram. Keep bars in calendar order.
        let skewed = MapTimeline([TimeBucket(timeBucket: "2024-04-01", count: 9999),
                                  TimeBucket(timeBucket: "2024-01-01", count: 0),
                                  TimeBucket(timeBucket: "2024-03-01", count: 99),
                                  TimeBucket(timeBucket: "2024-02-01", count: 9)])
        let expected: [CGFloat] = [0, 0.25, 0.5, 1]
        precondition(skewed.histogram.elementsEqual(expected) { abs($0 - $1) < 0.000001 })
        precondition(MapTimeline([TimeBucket(timeBucket: "2024-01-01", count: 0)]).histogram == [0])

        for zone in ["America/Los_Angeles", "Asia/Shanghai"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            let timeline = MapTimeline(buckets, timeZone: calendar.timeZone)
            precondition(timeline.months.count == 3 && timeline.histogram == [1, 1, 1])
            let february = timeline.months[1]
            precondition(calendar.component(.month, from: february.start) == 2)
            precondition(calendar.component(.day, from: february.start) == 1)
            precondition(calendar.component(.day, from: february.lastDay) == 29)
            let march = calendar.date(byAdding: .day, value: 1, to: february.lastDay)!
            precondition(timeline.selection(after: february.start, before: march) == 1...1)
            precondition(timeline.selection(after: nil, before: february.start) == 0...0)
            precondition(timeline.selection(after: nil, before: nil) == 0...2)

            for order in GridOrder.allCases {
                let early = timeline.position(0, order: order)
                let late = timeline.position(2, order: order)
                precondition(early == (order == .newestFirst ? 1 : 0) && early + late == 1)
                precondition(timeline.dragging(0...2, from: early, to: 0.5, order: order) == 1...2)
                precondition(timeline.dragging(0...2, from: late, to: 0.5, order: order) == 0...1)
                precondition(timeline.dragging(0...1, from: early, to: late, order: order) == 1...1)
                precondition(timeline.dragging(1...1, from: 0.5, to: early, order: order) == 0...1)
                precondition(timeline.dragging(1...1, from: 0.5, to: late, order: order) == 1...2)
            }
        }
        print("Map timeline checks passed")
    }
}
