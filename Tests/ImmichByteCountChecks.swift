import Foundation

@main
struct ImmichByteCountChecks {
    static func main() {
        let sizes: [(Int64, Double, String)] = [
            (0, 0, "B"), (1023, 1023, "B"), (1024, 1, "KiB"), (1536, 1.5, "KiB"),
            (1 << 20, 1, "MiB"), (1 << 30, 1, "GiB"), (843_650_000_000, 785.7, "GiB"),
            (1_000_000_000_000, 931.3, "GiB"), (1 << 40, 1, "TiB"),
            (1 << 50, 1, "PiB"), (1 << 60, 1, "EiB")
        ]
        for (bytes, amount, unit) in sizes {
            precondition(ImmichByteCount.format(bytes) == "\(amount.formatted()) \(unit)", "Unexpected size for \(bytes) bytes")
        }
        print("Binary storage size checks passed")
    }
}
