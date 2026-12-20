import Foundation

/// Match Immich's binary units and one-decimal storage labels in the app and widget.
enum ImmichByteCount {
    private static let units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"]

    static func format(_ bytes: Int64) -> String {
        var value = Double(bytes)
        var unit = 0
        while abs(value) >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let number = value.formatted(.number.precision(.fractionLength(0...1)))
        return "\(number) \(units[unit])"
    }
}
