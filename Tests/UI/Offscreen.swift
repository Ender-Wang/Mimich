import AppKit
import SwiftUI

// Swift's interpreter doesn't link the compiler runtime used by SwiftUI availability checks.
@_cdecl("__isPlatformVersionAtLeast")
func platformVersion(_ platform: Int32, _ major: Int32, _ minor: Int32, _ patch: Int32) -> Int32 {
    ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: Int(major),
        minorVersion: Int(minor), patchVersion: Int(patch))) ? 1 : 0
}

@MainActor
func settle(_ seconds: TimeInterval = 0.3) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
}

private let pointerMoved = Notification.Name("fixture.pointer")

extension EnvironmentValues {
    @Entry var fixtureReduceMotion = false
}

extension View {
    func fixtureHover(_ action: @escaping (Bool) -> Void) -> some View {
        overlay {
            GeometryReader { proxy in
                Color.clear.onReceive(NotificationCenter.default.publisher(for: pointerMoved)) { event in
                    action(proxy.frame(in: .global).contains(event.object as! CGPoint))
                }
            }.allowsHitTesting(false)
        }
    }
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

    func hover(_ x: CGFloat, _ y: CGFloat, update: () -> Void = {}) {
        // Include state changes even when the pointer stays on the same target.
        // The workflow guards against hangs. Only SwiftUI decides when to sample.
        var completed = false
        var transaction = Transaction()
        transaction.addAnimationCompletion(criteria: .removed) { completed = true }
        withTransaction(transaction) {
            update()
            NotificationCenter.default.post(name: pointerMoved, object: CGPoint(x: x, y: y))
        }
        while !completed {
            settle(0.01)
        }
    }

    func click(_ x: CGFloat, _ y: CGFloat) {
        let point = NSPoint(x: x, y: host.bounds.height - y)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        // AppKit switches can track synchronously inside mouseDown. Make the
        // release available there, then deliver it ourselves if still pending.
        let down = event(.leftMouseDown)
        NSApp.postEvent(event(.leftMouseUp), atStart: true)
        window.sendEvent(down)
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            window.sendEvent(up)
        }
        settle(0.05)
    }

    @discardableResult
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
        let color = colorAt(x: Int(x * CGFloat(pixelsWide) / size.width),
                            y: Int(y * CGFloat(pixelsHigh) / size.height))!
        // Only correct mistagged wide-gamut samples. Reinterpreting the Intel runner's
        // virtual display profile would mask a partially faded hover tint.
        guard colorSpace.cgColorSpace?.isWideGamutRGB == true, color.colorSpace == .genericRGB else {
            return color.usingColorSpace(.sRGB)!
        }
        let rgba = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
        return NSColor(colorSpace: colorSpace, components: rgba, count: 4).usingColorSpace(.sRGB)!
    }
}
