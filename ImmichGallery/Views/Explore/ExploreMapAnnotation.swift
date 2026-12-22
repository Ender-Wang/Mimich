import SwiftUI

/// Cluster thumbnails use explicit image dependencies in the AppKit overlay.
struct ExploreMapAnnotation: View {
    @Environment(\.displayScale) private var displayScale
    let cluster: ExploreMapCluster
    let pipeline: ImagePipeline
    let select: () -> Void
    static let edge: CGFloat = 52

    var body: some View {
        let pixels = Self.edge * displayScale
        let rendition = DisplayThumbnail(size: .thumbnail, pixelWidth: pixels, pixelHeight: pixels, surface: .mapPin)
        Button(action: select) {
            RemoteThumbnail(pipeline: pipeline, assetID: cluster.assets.first, displayRendition: rendition)
                .frame(width: Self.edge, height: Self.edge)
                .mimmichMediaZoom()
                .clipShape(.rect(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    Text("\(cluster.assets.count)").font(.caption.bold()).padding(3).background(.regularMaterial, in: Capsule())
                }
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white, lineWidth: 2))
        }.buttonStyle(.plain)
        .mimmichMediaTarget()
    }
}
