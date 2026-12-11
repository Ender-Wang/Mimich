#if DEBUG
import AppKit

@MainActor
enum MimmichUIAccessibility {
    struct Element: Equatable {
        let role: String
        let name: String?
        let frame: CGRect
        let enabled: Bool
        let selected: Bool
        let focused: Bool

        var fields: String {
            "role=\(role) name=\(name ?? "-") \(MimmichUIAccessibility.describe(frame)) enabled=\(enabled) selected=\(selected) focused=\(focused)"
        }
    }

    struct Snapshot {
        let elements: [String: Element]
        let limited: Bool
    }

    private static let publicRoles: Set<String> = [
        "AXWindow", "AXSheet", "AXDialog", "AXToolbar", "AXGroup", "AXSplitGroup", "AXTabGroup",
        "AXButton", "AXPopUpButton", "AXMenuButton", "AXCheckBox", "AXRadioButton", "AXDisclosureTriangle",
        "AXMenu", "AXMenuBar", "AXMenuItem", "AXSlider", "AXIncrementor", "AXComboBox", "AXTextField",
        "AXSecureTextField", "AXTextArea", "AXStaticText", "AXImage", "AXLink", "AXScrollArea", "AXScrollBar",
        "AXList", "AXOutline", "AXTable", "AXBrowser", "AXRow", "AXColumn", "AXCell", "AXProgressIndicator",
        "AXValueIndicator", "AXColorWell", "AXPopover", "AXLayoutArea", "AXLayoutItem", "AXSplitter", "AXHeading"
    ]

    static func snapshot(in window: NSWindow, limit: Int = 400) -> Snapshot {
        var elements: [String: Element] = [:]
        var pending: [(String, Any)] = [("0", window)]
        var next = 0
        var limited = false
        var visited = Set<ObjectIdentifier>()
        // Large lazy grids can expose offscreen accessibility elements. Skip their subtrees and bound discovery.
        let visitLimit = limit * 3
        while next < pending.count, elements.count < limit {
            let (path, raw) = pending[next]
            next += 1
            guard let node = raw as? any NSAccessibilityProtocol,
                  visited.insert(ObjectIdentifier(node)).inserted else { continue }
            let frame = node.accessibilityFrame()
            if let frame = normalized(frame, in: window), !frame.isEmpty {
                guard CGRect(origin: .zero, size: window.frame.size).intersects(frame) else { continue }
                if node.isAccessibilityElement() || path == "0" {
                    elements[path] = element(node, frame: frame)
                }
            }
            if let children = node.accessibilityChildren() {
                let remaining = visitLimit - pending.count
                limited = limited || children.count > remaining
                for (index, child) in children.prefix(remaining).enumerated() {
                    pending.append(("\(path).\(index)", child))
                }
            }
        }
        return Snapshot(elements: elements, limited: limited || next < pending.count)
    }

    static func target(at point: CGPoint, in window: NSWindow) -> Element? {
        let screenPoint = window.convertPoint(toScreen: point)
        guard let node = window.accessibilityHitTest(screenPoint) as? any NSAccessibilityProtocol,
              let frame = normalized(node.accessibilityFrame(), in: window) else { return nil }
        return element(node, frame: frame)
    }

    nonisolated static func describe(_ frame: CGRect) -> String {
        "x=\(number(frame.minX)) y=\(number(frame.minY)) width=\(number(frame.width)) height=\(number(frame.height))"
    }

    nonisolated static func number(_ value: CGFloat) -> Int {
        value.isFinite ? Int(min(1_000_000, max(-1_000_000, value.rounded()))) : 0
    }

    private static func normalized(_ frame: CGRect, in window: NSWindow) -> CGRect? {
        guard !frame.isNull, !frame.isInfinite, frame.minX.isFinite, frame.minY.isFinite,
              frame.width.isFinite, frame.height.isFinite else { return nil }
        return CGRect(x: frame.minX - window.frame.minX, y: window.frame.maxY - frame.maxY,
                      width: frame.width, height: frame.height).integral
    }

    private static func element(_ node: any NSAccessibilityProtocol, frame: CGRect) -> Element {
        let role = node.accessibilityRole()?.rawValue ?? ""
        // Accessibility labels and values can be filenames, credentials, or other user data.
        let name = node.accessibilityIdentifier().flatMap { MimmichUIElement.publicIdentifiers[$0] }
        return Element(role: publicRoles.contains(role) ? role : "other", name: name, frame: frame,
                       enabled: node.isAccessibilityEnabled(), selected: node.isAccessibilitySelected(),
                       focused: node.isAccessibilityFocused())
    }
}
#endif
