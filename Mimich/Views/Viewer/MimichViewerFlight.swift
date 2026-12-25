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
    let tile: CGRect
    private let sphereStageOrigin: CGPoint?
    let fitted: CGRect
    var returning: Bool

    var sphereTile: CGRect? { sphereStageOrigin.map { tile.offsetBy(dx: -$0.x, dy: -$0.y) } }

    init(assetID: String, image: CGImage, tile: CGRect, stage: CGRect, returning: Bool,
         sphereStageOrigin: CGPoint? = nil) {
        self.assetID = assetID
        bitmap = AuditedBitmapValue(image, owner: .viewerTransition)
        self.tile = tile
        self.sphereStageOrigin = sphereStageOrigin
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

    var body: some View {
        let frame = fitted ? flight.fitted : flight.tile
        Image(decorative: flight.image, scale: 1)
            .resizable()
            .scaledToFill()
            .frame(width: frame.width, height: frame.height)
            .clipped()
            .opacity(flight.sphereTile != nil && fitted ? 0 : 1)
            .position(x: frame.midX, y: frame.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    @Entry var movingViewerAsset: String?
    @Entry var sphereFlightTile: CGRect?
}
