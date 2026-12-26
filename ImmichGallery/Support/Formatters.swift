import Foundation

/// Immich timestamps in timelines are "local wall-clock time". We parse and format them in UTC
/// so the displayed time matches when the photo was taken, wherever the viewer is.
enum ImmichDate {
    private static let utc = TimeZone(identifier: "UTC")!

    // A timeline month can contain tens of thousands of timestamps. Use the value-type
    // parsers so concurrent months don't contend on shared ISO8601DateFormatter instances.
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()

    static func parse(_ string: String) -> Date? {
        var s = string
        if s.count == 10 { s += "T00:00:00Z" }
        if !s.hasSuffix("Z") && !s.dropFirst(10).contains(where: { $0 == "+" || $0 == "-" }) { s += "Z" }
        return try? (s.contains(".") ? fractional : plain).parse(s)
    }

    static func monthTitle(_ bucket: String) -> String {
        guard let date = parse(String(bucket.prefix(10))) else { return bucket }
        return date.formatted(Date.FormatStyle(timeZone: utc).month(.wide).year())
    }

    /// The months that timeline buckets span, as "March 2024" or "March – May 2024".
    static func monthRange(_ buckets: some Sequence<String>) -> String? {
        let months = Set(buckets.map { String($0.prefix(7)) }).compactMap { parse($0 + "-01") }
        guard let first = months.min(), let last = months.max() else { return nil }
        guard first != last else { return first.formatted(Date.FormatStyle(timeZone: utc).month(.wide).year()) }
        return (first..<last).formatted(Date.IntervalFormatStyle(timeZone: utc).month(.wide).year())
    }

    static func long(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .long, time: .shortened, timeZone: utc))
    }

    static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(timeZone: utc).weekday(.wide).day().month(.wide).year())
    }

    static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: utc))
    }
}

extension Duration {
    static func formatMilliseconds(_ ms: Int) -> String {
        Duration.milliseconds(ms).formatted(.time(pattern: ms >= 3_600_000 ? .hourMinuteSecond : .minuteSecond))
    }
}
