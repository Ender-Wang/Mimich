import SwiftUI

/// Square, cropped thumbnail for an asset id (album covers etc.).
struct RemoteThumbnail: View {
    @Environment(\.mimmichPagePerformanceRun) private var performanceRun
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
        let imageRole: MimmichHeldImageRole? = switch rendition?.surface {
        case .mapPin, .mapPlace: .mapThumbnail
        case .timeline: .grid
        default: traceAlbumCover ? .albumCover : nil
        }
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if assetID == nil || placeholderSystemImage != nil {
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
                guard let assetID, let rendition, !Task.isCancelled else { return }
                let work = traceAlbumCover ? MimmichPerformanceTrace.startAlbumCover(in: performanceRun) : nil
                var result = MimmichPerformanceTrace.CoverResult.incomplete
                defer { MimmichPerformanceTrace.albumCoverFinished(work, result: result) }
                if let cached = pipeline.cachedDisplayThumbnail(assetID, rendition: rendition) {
                    image = cached
                    result = .memory
                } else {
                    let loaded = await pipeline.displayThumbnail(assetID, rendition: rendition)
                    guard !Task.isCancelled else { return }
                    // Fades in when it arrives; from the cache it is just there.
                    if let loaded { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { image = loaded } }
                    if loaded != nil { result = .pipeline }
                }
            }
            .onDisappear { image = nil }
            .traceMimmichHeldImage(image, as: imageRole)
    }
}
