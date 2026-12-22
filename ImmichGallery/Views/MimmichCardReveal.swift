import SwiftUI

private struct CardRevealSource: Equatable {
    let frame: CGRect
    let cornerRadius: CGFloat
}

private enum CardRevealCoordinates {
    static let name = "mimmichCardReveal"
}

private struct CardToolbarRoute: Hashable {
    let parent: AnyHashable
    let card: AnyHashable
}

extension EnvironmentValues {
    @Entry var mimmichCardDetailInteractive: Bool?
}

private struct CardRevealSources: PreferenceKey {
    static var defaultValue: [AnyHashable: CardRevealSource] { [:] }

    static func reduce(value: inout [AnyHashable: CardRevealSource], nextValue: () -> [AnyHashable: CardRevealSource]) {
        value.merge(nextValue()) { _, next in next }
    }
}

extension View {
    func mimmichCardSource<ID: Hashable>(_ id: ID?, cornerRadius: CGFloat) -> some View {
        background {
            if let id {
                GeometryReader { geometry in
                    Color.clear.preference(key: CardRevealSources.self, value: [AnyHashable(id):
                        CardRevealSource(frame: geometry.frame(in: .named(CardRevealCoordinates.name)), cornerRadius: cornerRadius)])
                }
            }
        }
    }
}

enum MimmichCardCatalogPhase {
    case interactive, revealing, covered
}

/// Retain the catalog while the active card owns the part of the pane that its reveal covers.
struct MimmichCardReveal<Route: Hashable, Catalog: View, Detail: View>: View {
    @Environment(\.pageSwipePreview) private var preview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichPageRoute) private var page
    @Environment(\.mimmichCardToolbarRoute) private var enclosingCard
    let destination: Route?
    let cover: (Route) -> CGImage?
    let onReturn: (Route) -> Void
    let catalog: (MimmichCardCatalogPhase) -> Catalog
    let detail: (Route) -> Detail

    @State private var presented: Route?
    @State private var sources: [AnyHashable: CardRevealSource] = [:]
    @State private var paneSize: CGSize = .zero
    @State private var origin: CardRevealSource?
    @State private var artwork: CGImage?
    @State private var progress: CGFloat = 0
    @State private var transition: UUID?

    init(destination: Route?, cover: @escaping (Route) -> CGImage? = { _ in nil },
         onReturn: @escaping (Route) -> Void = { _ in }, @ViewBuilder catalog: @escaping (MimmichCardCatalogPhase) -> Catalog,
         @ViewBuilder detail: @escaping (Route) -> Detail) {
        self.destination = destination
        self.cover = cover
        self.onReturn = onReturn
        self.catalog = catalog
        self.detail = detail
        _presented = State(initialValue: destination)
        _progress = State(initialValue: destination == nil ? 0 : 1)
    }

    private var backSlide: PageSwipePreview? {
        guard let preview, case .back(.card(let root, let detail)) = preview.target, let presented,
              page == AnyHashable(root), AnyHashable(presented) == AnyHashable(detail) else { return nil }
        return preview
    }

    var body: some View {
        let slide = backSlide
        let phase: MimmichCardCatalogPhase = presented == nil ? .interactive : (transition == nil && slide == nil ? .covered : .revealing)
        // Keep the same catalog and detail mounted. A swipe exposes their full edges, without replaying the cover reveal.
        let catalogProgress = slide == nil ? progress : 0
        ZStack {
            catalog(phase)
                .transformPreference(MimmichPageLayoutKey.self) { layout in
                    if phase == .covered, let page { layout[page]?.secondary = nil }
                }
                .clipShape(CardRevealMask(source: slide == nil ? origin : nil, progress: catalogProgress, outside: true), style: FillStyle(eoFill: true))
                .modifier(CardRevealHandoff(progress: catalogProgress, isDetail: false))
                .offset(x: slide?.incoming ?? 0)
                .allowsHitTesting(presented == nil)
                .accessibilityHidden(presented != nil)
            ZStack {
                if let presented {
                    let interactive = transition == nil && slide == nil && destination == presented
                    detail(presented)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id(presented)
                        .environment(\.mimmichCardDetailInteractive, interactive)
                        .environment(\.mimmichCardToolbarRoute, toolbarRoute(for: presented))
                        .allowsHitTesting(interactive)
                        .accessibilityHidden(!interactive)
                        .task(id: presented) {
                            if destination == presented, progress == 0 { move(to: 1) }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(CardRevealMask(source: origin, progress: progress, outside: false))
            .modifier(CardRevealHandoff(progress: progress, isDetail: true))
            .offset(x: slide?.outgoing ?? 0)
        }
        .transformPreference(PageTransitionInFlight.self) { if transition != nil { $0 = true } }
        .overlay {
            CardRevealArtwork(image: artwork, source: origin, progress: progress)
                .clipShape(CardRevealMask(source: origin, progress: progress, outside: false))
        }
        .coordinateSpace(name: CardRevealCoordinates.name)
        .transformPreference(MimmichPageToolbarKey.self) { toolbar in
            if let parentRoute, let presented, let card = toolbarRoute(for: presented) {
                if let slide {
                    toolbar.cardHandoffs[parentRoute] = MimmichToolbarHandoff(current: card, target: parentRoute, progress: slide.progress)
                } else {
                    toolbar.cardHandoffs[parentRoute] = transition == nil ? MimmichToolbarHandoff(current: card)
                        : MimmichToolbarHandoff(current: parentRoute, target: card, progress: progress)
                }
            }
        }
        .onPreferenceChange(CardRevealSources.self) { sources = $0 }
        .transformPreference(CardRevealSources.self) { $0.removeAll() }
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { paneSize = $0 }
        .onChange(of: destination) { _, next in
            if slide != nil && next == nil { finishImmediately() }
            else { show(next) }
        }
        .onChange(of: reduceMotion) { if reduceMotion { finishImmediately() } }
        .task(id: transition) {
            guard let token = transition else { return }
            do { try await Task.sleep(for: .milliseconds(650)) }
            catch { return }
            settle(token, at: progress)
        }
    }

    private var parentRoute: AnyHashable? { enclosingCard ?? page }

    private func toolbarRoute(for card: Route) -> AnyHashable? {
        parentRoute.map { AnyHashable(CardToolbarRoute(parent: $0, card: AnyHashable(card))) }
    }

    private func show(_ next: Route?) {
        if reduceMotion {
            finishImmediately()
        } else if let presented {
            if next == presented {
                move(to: 1)
            } else {
                if transition == nil {
                    origin = visibleSource(for: presented)
                    artwork = origin == nil ? nil : cover(presented)
                }
                move(to: 0)
            }
        } else if let next {
            origin = visibleSource(for: next)
            artwork = origin == nil ? nil : cover(next)
            progress = 0
            transition = UUID()
            presented = next
        }
    }

    private func visibleSource(for route: Route) -> CardRevealSource? {
        guard let source = sources[AnyHashable(route)],
              source.frame.intersects(CGRect(origin: .zero, size: paneSize)) else { return nil }
        return source
    }

    private func move(to end: CGFloat) {
        let token = UUID()
        transition = token
        withAnimation(.easeInOut(duration: 0.34), completionCriteria: .logicallyComplete) {
            progress = end
        } completion: {
            settle(token, at: end)
        }
    }

    private func settle(_ token: UUID, at end: CGFloat) {
        guard transition == token else { return }
        transition = nil
        artwork = nil
        if end == 0, let dismissed = presented {
            presented = nil
            origin = nil
            if destination == dismissed { finishImmediately() }
            else if destination == nil { onReturn(dismissed) }
            else { show(destination) }
        }
    }

    private func finishImmediately() {
        let previous = presented
        transition = nil
        presented = destination
        progress = destination == nil ? 0 : 1
        origin = nil
        artwork = nil
        if destination == nil, let previous { onReturn(previous) }
    }
}

private struct CardRevealMask: Shape {
    let source: CardRevealSource?
    var progress: CGFloat
    let outside: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if outside { path.addRect(rect) }
        let frame = cardRevealFrame(from: source?.frame, in: rect, progress: progress)
        // Keep the cutout inside the catalog even for a card partly below its scroll viewport.
        let visible = frame.intersection(rect)
        if !visible.isNull, !visible.isEmpty {
            let radius = (source?.cornerRadius ?? 0) * (1 - progress)
            path.addRoundedRect(in: visible, cornerSize: CGSize(width: radius, height: radius))
        }
        return path
    }
}

private struct CardRevealHandoff: ViewModifier, Animatable {
    nonisolated var progress: CGFloat
    let isDetail: Bool

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        // Native scroll views can draw past a moving clip for one frame. The cover bridges the two surfaces.
        let opacity = isDetail ? cardRevealFraction(progress, from: 0.58, to: 0.9)
            : 1 - cardRevealFraction(progress, from: 0.3, to: 0.58)
        return content.opacity(opacity)
    }
}

private struct CardRevealArtwork: View, Animatable {
    let image: CGImage?
    let source: CardRevealSource?
    nonisolated var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { geometry in
            let rect = cardRevealFrame(from: source?.frame, in: CGRect(origin: .zero, size: geometry.size), progress: progress)
            Group {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(width: rect.width, height: rect.height)
            .clipped()
            .position(x: rect.midX, y: rect.midY)
            .opacity(1 - cardRevealFraction(progress, from: 0.58, to: 0.9))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private func cardRevealFraction(_ progress: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
    min(1, max(0, (progress - start) / (end - start)))
}

private func cardRevealFrame(from source: CGRect?, in rect: CGRect, progress: CGFloat) -> CGRect {
    let start = source ?? CGRect(x: rect.maxX, y: rect.minY, width: 0, height: rect.height)
    func interpolate(_ start: CGFloat, _ end: CGFloat) -> CGFloat { start + (end - start) * progress }
    return CGRect(x: interpolate(start.minX, rect.minX), y: interpolate(start.minY, rect.minY),
                  width: interpolate(start.width, rect.width), height: interpolate(start.height, rect.height))
}
