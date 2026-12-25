import SwiftUI

struct ViewerFrameAnchors: PreferenceKey {
    static let stageKey = "viewer-stage"
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct ViewerFrames: Equatable {
    let assetID: String?
    let tile: CGRect?
    let stage: CGRect?
}

struct ViewerFlight {
    let id = UUID()
    let assetID: String
    private let bitmap: AuditedBitmapValue
    var image: CGImage { bitmap.image }
    private let gridTile: CGRect
    private let previewOrigin: CGRect?
    private let sphereStageOrigin: CGPoint?
    let fitted: CGRect
    var returning: Bool

    // Once the popup opens the viewer it no longer exists, even if opening is reversed.
    var fromPreview: Bool { !returning && previewOrigin != nil }
    var tile: CGRect { returning ? gridTile : previewOrigin ?? gridTile }
    var sphereTile: CGRect? { sphereStageOrigin.map { tile.offsetBy(dx: -$0.x, dy: -$0.y) } }

    init(assetID: String, image: CGImage, tile: CGRect, stage: CGRect, returning: Bool,
         sphereStageOrigin: CGPoint? = nil, previewOrigin: CGRect? = nil) {
        self.assetID = assetID
        bitmap = AuditedBitmapValue(image, owner: .viewerTransition)
        gridTile = tile
        self.sphereStageOrigin = sphereStageOrigin
        self.previewOrigin = previewOrigin
        let scale = min(stage.width / CGFloat(image.width), stage.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        fitted = sphereStageOrigin != nil ? stage : CGRect(x: stage.midX - size.width / 2, y: stage.midY - size.height / 2,
                                                          width: size.width, height: size.height)
        self.returning = returning
    }
}

struct ViewerFlightImage: View {
    let flight: ViewerFlight
    let fitted: Bool
    let thumbnail: ThumbnailPicture?

    var body: some View {
        let frame = fitted ? flight.fitted : flight.tile
        let corner = flight.fromPreview ? 16 : thumbnail?.corner ?? 0
        // The live camera already supplies the viewer side of a sphere transition.
        let showsPoster = flight.sphereTile == nil || (thumbnail == nil && !fitted)
        Image(decorative: flight.image, scale: 1)
            .resizable()
            .scaledToFill()
            .frame(width: frame.width, height: frame.height)
            .clipShape(.rect(cornerRadius: fitted ? 0 : corner))
            .opacity(showsPoster ? 1 : 0)
            .gridThumbnailHandoff(thumbnail, expanded: fitted)
            .position(x: frame.midX, y: frame.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension Animation {
    // A finite curve lands exactly at the tile before the overlay hands off to the grid.
    static func thumbnailFlight(duration: Double) -> Animation {
        .timingCurve(0.22, 0, 0.19, 1, duration: duration)
    }
}

extension View {
    func gridThumbnailHandoff(_ thumbnail: ThumbnailPicture?, expanded: Bool) -> some View {
        // The flat poster must disappear behind the globe's transparent corners.
        opacity(!expanded && thumbnail?.asset?.showsGlobe == true ? 0 : 1)
            .overlay { thumbnail?.opacity(expanded ? 0 : 1).allowsHitTesting(false) }
    }
}

extension EnvironmentValues {
    @Entry var movingViewerAsset: String?
    @Entry var sphereFlightTile: CGRect?
}
