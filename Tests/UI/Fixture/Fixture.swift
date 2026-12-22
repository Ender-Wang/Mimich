import SwiftUI

struct Fixture: View {
    var body: some View {
        Button("Fixture ready") {}
            .buttonStyle(MimmichControlStyle())
            .accessibilityIdentifier("ready")
            .frame(width: 320, height: 180)
            .background(Color.white)
    }
}

#if !OFFSCREEN
@main struct InteractionFixture: App {
    var body: some Scene {
        Window("Mimmich UI Fixture", id: "fixture") {
            Fixture()
        }
        .windowResizability(.contentSize)
    }
}
#endif
