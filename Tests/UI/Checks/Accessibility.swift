@MainActor
func checkAccessibility() {
    let model = HoverState()
    let reduced = RenderWindow(HoverPage(model: model).environment(\.fixtureReduceMotion, true),
                               width: 480, height: 260)
    defer { reduced.window.orderOut(nil) }
    let idle = reduced.capture("reduced-idle")
    reduced.hover(90, 178)
    let photo = reduced.capture("reduced-asset")
    precondition(photo.pixel(59, 178).redComponent < 0.3 && photo.pixel(60, 178).redComponent > 0.9,
                 "Reduce Motion must keep the original crop")
    precondition(photo.pixel(50, 178).redComponent > idle.pixel(50, 178).redComponent + 0.08)
    reduced.hover(200, 210)
    let album = reduced.capture("reduced-album")
    precondition(album.pixel(200, 198) == idle.pixel(200, 198), "No shadow lift with reduced motion")
    precondition(album.pixel(200, 145).redComponent > 0.08)

    for dark in [false, true] {
        for width: CGFloat in [380, 980] {
            for populated in [false, true] {
                var measuredWidth: CGFloat?
                let search = SearchFixture(populated: populated)
                    .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.width }
                        action: { _, value in measuredWidth = value }
                    .background(dark ? Color.black : .white)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let scene = RenderWindow(search, width: width, height: 520, dark: dark)
                defer { scene.window.orderOut(nil) }
                let shot = scene.capture("search-\(dark ? "dark" : "light")-\(Int(width))-\(populated ? "results" : "empty")")
                let edge = shot.pixel(4, 300).redComponent
                precondition(dark ? edge < 0.1 : edge > 0.9)
                let tile = shot.pixel(60, 155)
                precondition((tile.redComponent - tile.greenComponent > 0.4) == populated)
                precondition((measuredWidth ?? .infinity) <= width + 1,
                             "Only horizontal rows may exceed the viewport")
            }
        }
    }
}
