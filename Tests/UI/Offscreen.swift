import AppKit
import SwiftUI

@MainActor
func settle(_ seconds: TimeInterval = 0.3) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
}

@MainActor
final class RenderWindow<Content: View> {
    let window: NSWindow
    let host: NSHostingView<Content>

    init(_ content: Content, width: CGFloat, height: CGFloat, dark: Bool = false) {
        let rect = NSRect(x: -8000, y: 0, width: width, height: height)
        window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.frame.size = rect.size
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderBack(nil)
        settle()
    }

    func capture(_ name: String) -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try! bitmap.representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: name + ".png"))
        return bitmap
    }
}

extension NSBitmapImageRep {
    /// Coordinates are points from the top left, including on Retina screens.
    func pixel(_ x: CGFloat, _ y: CGFloat) -> NSColor {
        colorAt(x: Int(x * CGFloat(pixelsWide) / size.width),
                y: Int(y * CGFloat(pixelsHigh) / size.height))!.usingColorSpace(.sRGB)!
    }
}
