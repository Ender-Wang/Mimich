@MainActor
func checkSmoke() {
    let scene = RenderWindow(Fixture(), width: 320, height: 180)
    defer { scene.window.orderOut(nil) }
    let bitmap = scene.capture("smoke")
    precondition(bitmap.size == CGSize(width: 320, height: 180))
    precondition(bitmap.pixel(5, 5).redComponent > 0.95)
    precondition((125..<195).contains { bitmap.pixel(CGFloat($0), 90).redComponent < 0.6 },
                 "Missing fixture button")
}
