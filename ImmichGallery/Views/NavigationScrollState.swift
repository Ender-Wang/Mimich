import Foundation

struct NavigationScrollState {
    private(set) var docked = false
    private var travel: CGFloat = 0
    private let threshold: CGFloat = 18

    mutating func scroll(from previous: CGFloat, to current: CGFloat, userDriven: Bool) {
        guard userDriven else { return }
        let start = max(0, previous)
        let end = max(0, current)
        if end <= 2, end < start { reveal(); return }
        let delta = end - start
        guard abs(delta) > 0.1 else { return }
        if docked && delta > 0 || !docked && delta < 0 { travel = 0; return }
        travel += delta
        if abs(travel) >= threshold {
            docked = travel > 0
            travel = 0
        }
    }

    mutating func endGesture() { travel = 0 }

    mutating func reveal() {
        docked = false
        endGesture()
    }
}
