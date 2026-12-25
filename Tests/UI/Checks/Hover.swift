@MainActor
func checkHover() {
    let model = HoverState()
    let scene = RenderWindow(HoverPage(model: model), width: 480, height: 260)
    defer { scene.window.orderOut(nil) }
    let idle = scene.capture("idle")
    let initial = scene.host.fittingSize
    func sample(_ name: String, _ x: CGFloat, _ y: CGFloat) -> NSBitmapImageRep {
        scene.hover(x, y)
        precondition(scene.host.fittingSize == initial && model.taps == 0 && model.order == 0)
        return scene.capture(name)
    }

    let tab = sample("tab", 120, 58)
    precondition(tab.pixel(83, 58).redComponent < 0.97 && idle.pixel(83, 58).redComponent > 0.99)
    for mode in ["selected", "disabled", "scrolling"] {
        model.selected = mode == "selected"
        model.enabled = mode != "disabled"
        model.suppress = mode == "scrolling"
        let quiet = sample(mode, 120, 58)
        precondition(quiet.pixel(83, 58).redComponent > 0.99, mode)
    }
    model.suppress = false

    let row = sample("row", 240, 58)
    let red = row.pixel(186, 58)
    precondition(red.redComponent > red.greenComponent + 0.03 && row.pixel(182, 58).greenComponent > 0.99,
                 "Destructive row must extend 6 pt horizontally")
    precondition(row.pixel(240, 40).greenComponent < 0.99 && row.pixel(240, 37).greenComponent > 0.99)
    let label = sample("label", 360, 58)
    precondition(label.pixel(308, 58) != idle.pixel(308, 58) && label.pixel(304, 58) == idle.pixel(304, 58))
    let picker = sample("picker", 240, 105)
    precondition((151..<160).contains { picker.pixel(CGFloat($0), 105).redComponent < 0.98 })
    precondition(picker.pixel(149, 105).redComponent > 0.99)

    let asset = sample("asset", 90, 178)
    precondition(asset.pixel(59, 178).redComponent > 0.5 && idle.pixel(59, 178).redComponent < 0.1,
                 "Artwork should expand by about one point on either side")
    precondition(asset.pixel(39, 178).redComponent > 0.99 && asset.pixel(45, 178).redComponent < 0.15)
    precondition(asset.pixel(130, 212) == idle.pixel(130, 212) && asset.pixel(130, 212).redComponent > 0.95)
    func heart(_ bitmap: NSBitmapImageRep) -> Bool {
        (40..<60).contains { x in (139..<156).contains { y in
            bitmap.pixel(CGFloat(x), CGFloat(y)).redComponent > 0.5
        }}
    }
    precondition(!heart(idle) && heart(asset), "Favorite should appear over the photo")
    model.selected = true
    precondition(sample("selected-asset", 90, 178).pixel(59, 178).redComponent < 0.1)
    model.selected = false
    for (name, x) in [("album", 200), ("memory", 300), ("person", 400)] {
        let center = CGFloat(x)
        let card = sample(name, center, 210)
        precondition(card.pixel(center, 145).redComponent > 0.02, "Missing tint over \(name)")
        precondition(card.pixel(center, 198).redComponent < idle.pixel(center, 198).redComponent,
                     "Missing shadow under \(name)")
        precondition(!heart(card))
    }
    // A busy host can still be drawing the Person fade after the initial settle.
    // Move once and observe the same exit. A stuck tint must still fail.
    var exit = sample("exit", 12, 12)
    let deadline = ContinuousClock.now + .seconds(3)
    while exit.pixel(400, 145).redComponent >= 0.01 && ContinuousClock.now < deadline {
        precondition(!heart(exit), "Favorite reappeared during hover exit")
        settle(0.05)
        exit = scene.capture("exit")
    }
    precondition(scene.host.fittingSize == initial && model.taps == 0 && model.order == 0)
    precondition(!heart(exit) && exit.pixel(400, 145).redComponent < 0.01,
                 "Hover exit did not settle: heart=\(heart(exit)), red=\(exit.pixel(400, 145).redComponent)")
}
