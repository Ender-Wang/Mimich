import SwiftUI

struct TimelineTilePlaceholder: View {
    static let tint = Color.secondary.opacity(0.12)
    var body: some View { Rectangle().fill(Self.tint) }
}

/// Square, cropped thumbnail for an asset id (album covers etc.).
struct RemoteThumbnail: View {
    @Environment(\.mimichPagePerformanceRun) private var performanceRun
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pipeline: ImagePipeline
    let assetID: String?
    var size: ImmichClient.ThumbnailSize = .thumbnail
    var placeholderSystemImage: String? = nil
    var traceAlbumCover = false
    var displayRendition: DisplayThumbnail?
    var sizedSurface: DisplayThumbnail.Surface?
    @AuditedBitmap(.remoteThumbnail) private var image: CGImage?
    @State private var loadedID: String?
    @State private var failed = false
    @State private var measuredRendition: DisplayThumbnail?

    private struct LoadKey: Equatable {
        let id: String?
        let rendition: DisplayThumbnail?
    }

    var body: some View {
        let scale = displayScale
        let surface = sizedSurface ?? (traceAlbumCover ? .albumCover : .browse)
        let sourceSize = size
        let rendition = displayRendition ?? measuredRendition
        let needsMeasurement = displayRendition == nil
        let imageRole: MimichHeldImageRole? = switch rendition?.surface {
        case .mapPin, .mapPlace: .mapThumbnail
        case .timeline: .grid
        default: traceAlbumCover ? .albumCover : nil
        }
        TimelineTilePlaceholder()
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if assetID == nil || failed {
                    Image(systemName: placeholderSystemImage ?? "photo.on.rectangle")
                        .font(placeholderSystemImage == nil ? .largeTitle : .body)
                        .foregroundStyle(.tertiary)
                }
            }
            .clipped()
            // A scaled-to-fill image can otherwise intercept clicks on neighboring cards.
            .contentShape(Rectangle())
            .onGeometryChange(for: DisplayThumbnail?.self) { geometry in
                guard needsMeasurement, geometry.size.width > 0, geometry.size.height > 0 else { return nil }
                return DisplayThumbnail(size: sourceSize, pixelWidth: geometry.size.width * scale,
                                        pixelHeight: geometry.size.height * scale, surface: surface)
            } action: { measuredRendition = $0 }
            .task(id: LoadKey(id: assetID, rendition: rendition)) {
                if loadedID != assetID { image = nil; loadedID = assetID }
                failed = false
                guard let assetID, let rendition, !Task.isCancelled else { return }
                let work = traceAlbumCover ? MimichPerformanceTrace.startAlbumCover(in: performanceRun) : nil
                var result = MimichPerformanceTrace.CoverResult.incomplete
                defer { MimichPerformanceTrace.albumCoverFinished(work, result: result) }
                if let cached = pipeline.cachedDisplayThumbnail(assetID, rendition: rendition) {
                    image = cached
                    result = .memory
                } else {
                    let loaded = await pipeline.displayThumbnail(assetID, rendition: rendition)
                    guard !Task.isCancelled else { return }
                    // Fades in when it arrives; from the cache it is just there.
                    if let loaded { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { image = loaded } }
                    if loaded != nil { result = .pipeline } else { failed = image == nil }
                }
            }
            .onDisappear { image = nil }
            .traceMimichHeldImage(image, as: imageRole)
    }
}
