import Foundation

@main struct NavigationScrollChecks {
    static func main() {
        var state = NavigationScrollState()
        state.scroll(from: 0, to: 100, userDriven: false)
        precondition(!state.docked)
        state.scroll(from: -40, to: -10, userDriven: true)
        precondition(!state.docked)
        state.scroll(from: 0, to: 10, userDriven: true)
        state.scroll(from: 10, to: 19, userDriven: true)
        precondition(state.docked)
        state.scroll(from: 150, to: 0, userDriven: false)
        precondition(state.docked, "A date rail jump must preserve docking")
        state.scroll(from: 52, to: 45, userDriven: true)
        state.scroll(from: 45, to: 47, userDriven: true)
        state.scroll(from: 47, to: 34, userDriven: true)
        precondition(state.docked, "Minor direction reversals reset the threshold")
        state.scroll(from: 34, to: 28, userDriven: true)
        precondition(!state.docked)
        state.scroll(from: 28, to: 60, userDriven: true)
        precondition(state.docked)
        state.scroll(from: 5, to: -12, userDriven: true)
        precondition(!state.docked, "A user scroll into the top restores the primary row")
        print("Scroll direction, jitter, bounce, and programmatic date jumps passed.")
    }
}
