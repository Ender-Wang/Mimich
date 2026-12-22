import SwiftUI

struct Fixture: View {
    @State private var hover = HoverState()
    @State private var account = AppModel()
    let page = ProcessInfo.processInfo.environment["FIXTURE_PAGE"] ?? "smoke"

    var body: some View {
        switch page {
        case "hover": HoverPage(model: hover)
        case "settings": AccountSettingsTabs().environment(account).defaultAppStorage(account.store)
        case "pages": TabFixture()
        case "viewer": ViewerPreview(model: ViewerFixture())
        case "catalog": CatalogFixture().frame(width: 640, height: 540)
        case "search": SearchFixture().frame(width: 640, height: 540)
        default: smoke
        }
    }

    private var smoke: some View {
        Button("Fixture ready") {}
            .buttonStyle(MimmichControlStyle())
            .accessibilityIdentifier("ready")
            .frame(width: 320, height: 180)
            .background(Color.white)
            .environment(\.colorScheme, .light)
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
