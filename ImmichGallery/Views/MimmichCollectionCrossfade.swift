import SwiftUI

extension View {
    /// Pass the filter or grouping of the displayed results. Keep the toolbar
    /// outside this modifier so only the collection changes during the fade.
    func mimmichCollectionCrossfade<Scope: Hashable>(_ scope: Scope) -> some View {
        CollectionCrossfade(scope: scope, content: self)
    }
}

// Keep the departing grid's own content. A ViewModifier's content proxy
// can otherwise build the incoming cards again in the outgoing layer.
private struct CollectionCrossfade<Scope: Hashable, Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scope: Scope
    let content: Content

    var body: some View {
        if reduceMotion {
            content.id(scope).transition(.identity)
        } else {
            ZStack {
                content.id(scope).transition(CollectionFade())
            }
            .animation(.easeInOut(duration: 0.18), value: scope)
        }
    }
}

private struct CollectionFade: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .allowsHitTesting(phase.isIdentity)
            .accessibilityHidden(!phase.isIdentity)
    }
}
