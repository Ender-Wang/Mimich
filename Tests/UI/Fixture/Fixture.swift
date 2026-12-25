import SwiftUI

struct Fixture: View {
    @State private var hover = HoverState()
    @State private var account = AppModel()
    let page = ProcessInfo.processInfo.environment["FIXTURE_PAGE"] ?? "smoke"

    var body: some View {
        switch page {
        case "hover": HoverPage(model: hover)
        case "settings":
            AccountSettingsTabs().environment(account).defaultAppStorage(account.store)
                .onSubmit {
                    // Return normally leaves the shared AppKit field editor active.
                    // Finish the edit after the text field processes the submission.
                    Task { @MainActor in
                        guard let window = NSApp.keyWindow,
                              let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return }
                        window.makeFirstResponder(nil)
                    }
                }
        case "pages": TabFixture()
        case "viewer": ViewerPreview(model: ViewerFixture())
        case "catalog": CatalogFixture().frame(width: 640, height: 540)
        case "search": SearchFixture().frame(width: 640, height: 540)
        default: smoke
        }
    }

    private var smoke: some View {
        Button("Fixture ready") {}
            .buttonStyle(MimichControlStyle())
            .accessibilityIdentifier("ready")
            .frame(width: 320, height: 180)
            .background(Color.white)
            .environment(\.colorScheme, .light)
    }
}

#if !OFFSCREEN
@main struct InteractionFixture: App {
    var body: some Scene {
        Window("Mimich UI Fixture", id: "fixture") {
            Fixture()
                .onAppear { NSApp.activate() }
        }
        .windowResizability(.contentSize)
    }
}
#endif
