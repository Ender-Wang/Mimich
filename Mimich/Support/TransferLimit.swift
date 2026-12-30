/// File jobs per account and direction. URLSession manages connections separately.
enum TransferLimit {
    static let range = 1...50
    static let defaultValue = 2

    static func clamped(_ value: Int) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }
}
