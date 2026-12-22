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
    var padding: HoverPadding?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(ControlFeedback(kind: row ? .row : .button, selected: selected,
                                      padding: padding ?? (row ? .row : .fitted),
                                      pressed: configuration.isPressed, destructive: configuration.role == .destructive))
    }
}

/// Extra space for the drawing only. Framed buttons and already padded rows keep their bounds.
struct HoverPadding {
    let horizontal: CGFloat
    let vertical: CGFloat

    static let fitted = HoverPadding(horizontal: 0, vertical: 0)
    static let compact = HoverPadding(horizontal: 4, vertical: 2)
    static let sides = HoverPadding(horizontal: 6, vertical: 0)
    static let row = HoverPadding(horizontal: 6, vertical: 3)
    static let picker = HoverPadding(horizontal: 6, vertical: 4)
}

extension View {
    /// Preserve the native control's own disabled, focused and selected appearance.
    func mimmichRowHover(selected: Bool = false) -> some View {
        modifier(ControlFeedback(kind: .nativeRow, selected: selected, padding: .row))
    }

    func mimmichLabelHover(destructive: Bool = false) -> some View {
        modifier(ControlFeedback(kind: .label, padding: .compact, destructive: destructive))
    }

    /// Keep the native picker, including its keyboard navigation and selection drawing.
    func mimmichPickerHover() -> some View {
        modifier(ControlFeedback(kind: .picker, padding: .picker))
    }
}

private struct ControlFeedback: ViewModifier {
    enum Kind { case button, row, nativeRow, label, picker }

    let kind: Kind
    var selected = false
    let padding: HoverPadding
    var pressed = false
    var destructive = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichHoverSuppressed) private var suppressed
    @State private var hovering = false

    func body(content: Content) -> some View {
        let highlighted = enabled && !suppressed && hovering && !selected
        let down = enabled && pressed
        let tint = destructive ? Color.red : (kind == .label ? Color.accentColor : Color.primary)
        let hoverOpacity = kind == .label ? 0.12 : 0.07
        let customButton = kind == .button || kind == .row
        let fade = Animation.mimmichHover(highlighted)
        content
            .scaleEffect(down && kind == .button && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: down)
            .background {
                if kind != .picker {
                    Group {
                        if kind == .button { Capsule() }
                        else { RoundedRectangle(cornerRadius: 6) }
                    }
                    .padding(.horizontal, -padding.horizontal)
                    .padding(.vertical, -padding.vertical)
                    .foregroundStyle(tint)
                    .opacity(down ? 0.13 : highlighted ? hoverOpacity : 0)
                    .animation(fade, value: highlighted)
                    .animation(.easeOut(duration: 0.09), value: down)
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                if kind == .picker {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(tint.opacity(highlighted ? 0.16 : 0), lineWidth: 1)
                        .padding(.horizontal, -padding.horizontal)
                        .padding(.vertical, -padding.vertical)
                        .animation(fade, value: highlighted)
                        .allowsHitTesting(false)
                }
            }
            .opacity(enabled || !customButton ? 1 : 0.45)
            .onHover { hovering = $0 }
            .onDisappear { hovering = false }
    }
}
