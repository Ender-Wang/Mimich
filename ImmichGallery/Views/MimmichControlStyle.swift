import SwiftUI

extension EnvironmentValues {
    @Entry var mimmichHoverSuppressed = false
}

extension Animation {
    static func mimmichHover(_ active: Bool) -> Animation {
        .easeOut(duration: active ? 0.13 : 0.19)
    }
}

/// For custom controls that would otherwise use the plain button style.
struct MimmichControlStyle: ButtonStyle {
    var selected = false
    var row = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(ControlFeedback(kind: row ? .row : .button, selected: selected,
                                      pressed: configuration.isPressed, destructive: configuration.role == .destructive))
    }
}

extension View {
    /// Keep the native picker, including its keyboard navigation and selection drawing.
    func mimmichPickerHover() -> some View {
        modifier(ControlFeedback(kind: .picker))
    }
}

private struct ControlFeedback: ViewModifier {
    enum Kind { case button, row, picker }

    let kind: Kind
    var selected = false
    var pressed = false
    var destructive = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichHoverSuppressed) private var suppressed
    @State private var hovering = false

    func body(content: Content) -> some View {
        let highlighted = enabled && !suppressed && hovering && !selected
        let down = enabled && pressed
        let tint = destructive ? Color.red : Color.primary
        let fade = Animation.mimmichHover(highlighted)
        content
            .scaleEffect(down && kind == .button && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: down)
            .background {
                if kind != .picker {
                    Group {
                        if kind == .row { RoundedRectangle(cornerRadius: 6) }
                        else { Capsule() }
                    }
                    .foregroundStyle(tint)
                    .opacity(down ? 0.13 : highlighted ? 0.07 : 0)
                    .animation(fade, value: highlighted)
                    .animation(.easeOut(duration: 0.09), value: down)
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                if kind == .picker {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(tint.opacity(highlighted ? 0.16 : 0), lineWidth: 1)
                        .animation(fade, value: highlighted)
                        .allowsHitTesting(false)
                }
            }
            .opacity(enabled || kind == .picker ? 1 : 0.45)
            .onHover { hovering = $0 }
            .onDisappear { hovering = false }
    }
}
