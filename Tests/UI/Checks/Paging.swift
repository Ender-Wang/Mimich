@MainActor
func checkPaging() {
    let navigation = PageNavigation()
    let tabs = RenderWindow(TabFixture(navigation: navigation), width: 400, height: 240)
    defer { tabs.window.orderOut(nil) }
    func monitor(in view: NSView) -> PageSwipeScroll.Monitor? {
        if let source = view as? PageSwipeScroll.Monitor { return source }
        for child in view.subviews {
            if let source = monitor(in: child) { return source }
        }
        return nil
    }
    let input = monitor(in: tabs.host)!
    var tracker = ViewerSwipeTracker()
    var time = 0.0
    func send(_ phase: NSEvent.Phase, _ dx: CGFloat = 0) {
        time += 0.05
        let targets = input.targets!
        let action = tracker.handle(phase: phase, delta: CGSize(width: dx, height: 0),
            time: time, viewport: input.bounds.size, pageSwipeEnabled: true, infoOpen: false,
            pages: .init(right: targets.right != nil, left: targets.left != nil))
        if let action { input.onSwipe!(action, input.bounds.width) }
        settle(phase == .ended || phase == .cancelled ? 0.55 : 0.1)
    }
    let idle = tabs.capture("photos")
    send(.began, -200)
    let half = tabs.capture("half")
    precondition(half.pixel(198, 100).redComponent > 0.9 && half.pixel(202, 100).blueComponent > 0.9)
    precondition(half.pixel(26, 19).redComponent > idle.pixel(26, 19).redComponent + 0.04)
    precondition(half.pixel(92, 19).redComponent < idle.pixel(92, 19).redComponent - 0.04)
    precondition(navigation.item == .library)
    send(.cancelled)
    precondition(navigation.item == .library && tabs.capture("cancelled").pixel(350, 100).redComponent > 0.9)
    send(.began, -150)
    send(.ended)
    precondition(navigation.item == .videos)
    navigation.select(.album("sample"))
    settle(0.5)
    precondition(input.targets?.left == nil)
    send(.began, 170)
    let back = tabs.capture("back")
    precondition(back.pixel(160, 100).greenComponent > 0.5 && back.pixel(180, 100).redComponent > 0.9)
    send(.changed, -190)
    send(.ended)
    precondition(navigation.item == .album("sample"))
    send(.began, 220)
    send(.ended)
    precondition(navigation.item == .albums)

    let model = ViewerFixture()
    let viewer = RenderWindow(ViewerPreview(model: model), width: 400, height: 256)
    defer { viewer.window.orderOut(nil) }
    let size = CGSize(width: 400, height: 200)
    model.position.drag(-103, viewport: size, hasNeighbor: true)
    settle()
    let peek = viewer.capture("peek")
    func verifyPeek(_ bitmap: NSBitmapImageRep) {
        precondition(bitmap.pixel(296, 100).redComponent > 0.9 && bitmap.pixel(310, 100).blueComponent > 0.9)
        precondition(bitmap.pixel(300, 100).redComponent < 0.1 && bitmap.pixel(300, 100).blueComponent < 0.1)
        precondition(bitmap.pixel(206, 228).redComponent > 0.9 && bitmap.pixel(225, 228).blueComponent > 0.9)
    }
    verifyPeek(peek)
    model.index += 1
    model.position.advance(1)
    settle()
    verifyPeek(viewer.capture("handoff"))
    let spring = model.position.release(velocity: -1600, viewport: size)
    withAnimation(spring.animation) { model.position = ViewerPagePosition() }
    settle(0.06)
    model.position.drag(-206, viewport: size, hasNeighbor: true)
    settle()
    let next = viewer.capture("second-swipe")
    precondition(next.pixel(150, 100).blueComponent > 0.9 && next.pixel(270, 100).greenComponent > 0.5)
    precondition(next.pixel(170, 228).blueComponent > 0.9 && next.pixel(230, 228).greenComponent > 0.5)
}
