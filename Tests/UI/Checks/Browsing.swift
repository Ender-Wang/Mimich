@MainActor
func checkBrowsing() {
    let page = CatalogFixture()
    let catalog = RenderWindow(page.background(.white), width: 640, height: 420)
    defer { catalog.window.orderOut(nil) }
    let idle = catalog.capture("catalog")
    let first = page.anchors.frames["A"]!
    precondition(first.minX == 20 && abs(first.width / first.height - 16 / 9) < 0.01)
    precondition(idle.pixel(638, 55).redComponent < 0.6, "Memories must reach the trailing edge")
    catalog.hover(first.midX, first.maxY + 12)
    let memory = catalog.capture("memory-caption")
    precondition(page.anchors.frames["A"] == first)
    precondition(memory.pixel(100, 50).blueComponent > idle.pixel(100, 50).blueComponent)
    catalog.hover(270, 340)
    let album = catalog.capture("album-caption")
    precondition(album.pixel(250, 250).blueComponent > idle.pixel(250, 250).blueComponent)
    catalog.hover(402, 273)
    let person = catalog.capture("person-caption")
    precondition(person.pixel(402, 260).redComponent < idle.pixel(402, 260).redComponent)
    for (frame, y) in [(memory, 125), (album, 334), (person, 273)] {
        let text = (20..<455).filter { idle.pixel(CGFloat($0), CGFloat(y)).redComponent < 0.4 }
        precondition(!text.isEmpty && text.allSatisfy {
            frame.pixel(CGFloat($0), CGFloat(y)) == idle.pixel(CGFloat($0), CGFloat(y))
        }, "Caption moved during hover")
    }
    page.anchors.movingID = "A"
    settle()
    precondition(catalog.capture("moving").pixel(100, 50).blueComponent > 0.95,
                 "Source cover must disappear during handoff")
    page.anchors.movingID = nil
    settle()
    precondition(catalog.capture("returned").pixel(100, 50) == idle.pixel(100, 50))
    for fit in [false, true] {
        let shape = RenderWindow(CropPreview(fit: fit).frame(width: 150, height: 150).background(.white), width: 150, height: 150)
        let bitmap = shape.capture(fit ? "natural" : "square")
        precondition(bitmap.pixel(75, 75).greenComponent < 0.5)
        precondition((bitmap.pixel(75, 25).greenComponent > 0.95) == fit)
        precondition(bitmap.pixel(2, 75).greenComponent < 0.5, "The asset should reach the sides of its frame")
        shape.window.orderOut(nil)
    }
    let search = RenderWindow(SearchFixture().background(.white), width: 380, height: 520)
    let results = search.capture("search")
    precondition(results.pixel(50, 155).greenComponent < 0.5 && results.pixel(220, 155).blueComponent > 0.8)
    search.hover(67, 82)
    precondition(search.capture("places").pixel(16, 82) != results.pixel(16, 82),
                 "Places heading should highlight beyond the leading icon")
    search.window.orderOut(nil)
}
