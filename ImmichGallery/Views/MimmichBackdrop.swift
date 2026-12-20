import SwiftUI

struct MimmichBackdropSelection: Hashable {
    let route: SidebarItem
    let assetID: String
}

struct MimmichBackdropSelections: PreferenceKey {
    static let defaultValue: [MimmichBackdropSelection] = []

    static func reduce(value: inout [MimmichBackdropSelection], nextValue: () -> [MimmichBackdropSelection]) {
        value += nextValue()
    }
}

struct MimmichViewerRoutes: PreferenceKey {
    static var defaultValue: Set<SidebarItem> { [] }

    static func reduce(value: inout Set<SidebarItem>, nextValue: () -> Set<SidebarItem>) {
        value.formUnion(nextValue())
    }
}

extension EnvironmentValues {
    @Entry var mimmichBackdropRoute: SidebarItem?
}

extension View {
    func mimmichBackdropSelection(_ assetID: String?, in route: SidebarItem?) -> some View {
        // Preserve a selection supplied by the Memories row inside the grid.
        transformPreference(MimmichBackdropSelections.self) { selections in
            guard let route, let assetID else { return }
            selections.append(MimmichBackdropSelection(route: route, assetID: assetID))
        }
    }
}

struct MimmichBackdrop: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.colorScheme) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let selection: MimmichBackdropSelection?

    private struct Artwork {
        let selection: MimmichBackdropSelection
        let bitmap: AuditedBitmapValue
    }

    private struct Request: Equatable {
        let selection: MimmichBackdropSelection?
        let revision: Int
    }

    @State private var displayed: Artwork?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if !reduceTransparency, let displayed, !session.services.hiddenAssetIDs.contains(displayed.selection.assetID) {
                    Image(decorative: displayed.bitmap.image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width + 120, height: geometry.size.height + 120)
                        .blur(radius: 52, opaque: true)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .opacity(appearance == .light ? 0.24 : 0.34)
                        .id(displayed.selection)
                        .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: Request(selection: reduceTransparency ? nil : selection, revision: session.metadata.imageRevision)) {
            guard !reduceTransparency, let selection, !session.services.hiddenAssetIDs.contains(selection.assetID) else {
                update(nil)
                return
            }
            if let current = displayed, current.selection.route != selection.route { update(nil) }
            let image: CGImage?
            if let cached = session.pipeline.cachedDisplayThumbnailForTransition(selection.assetID) {
                image = cached
            } else {
                image = await session.pipeline.gridThumbnail(selection.assetID, size: .thumbnail)
            }
            guard !Task.isCancelled, !session.services.hiddenAssetIDs.contains(selection.assetID) else { return }
            update(image.map { Artwork(selection: selection, bitmap: AuditedBitmapValue($0, owner: .backdrop)) })
        }
    }

    private func update(_ artwork: Artwork?) {
        withAnimation(reduceMotion || reduceTransparency ? nil : .easeInOut(duration: 0.24)) { displayed = artwork }
    }
}

struct MimmichGridWashAnchors: PreferenceKey {
    struct Stop {
        let hash: String
        let bounds: Anchor<CGRect>
    }

    static let defaultValue: [String: Stop] = [:]

    static func reduce(value: inout [String: Stop], nextValue: () -> [String: Stop]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newest in newest })
    }
}

struct MimmichGridWash: View {
    let hash: String
    let opacity: Double
    @AuditedBitmap(.backdrop) private var image: CGImage?

    var body: some View {
        GeometryReader { geometry in
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .blur(radius: 32)
                    .opacity(opacity)
                    .mask {
                        LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .top, endPoint: .bottom)
                            .mask { LinearGradient(colors: [.clear, .black, .clear], startPoint: .leading, endPoint: .trailing) }
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: hash) {
            let result = await ThumbHash.placeholder(base64: hash)
            if !Task.isCancelled { image = result }
        }
    }
}
