import MapKit
import SwiftUI

struct AssetInspector: View {
    @Environment(LibrarySession.self) private var session
    let assetID: String?
    var fitsPopover = false

    @State private var state = AssetInspectorState()
    @State private var attempt = 0 // Retry
    @State private var peopleRevision = 0 // People
    @State private var detailsHeight: CGFloat = 120
    @State private var recognizedText: RecognizedAssetText?

    var body: some View {
        Group {
            switch state.phase(for: assetID) {
            case .none:
                ContentUnavailableView("No Selection", systemImage: "info.circle",
                                       description: Text("Select a single photo to see its details."))
            case .failed:
                ContentUnavailableView {
                    Label("Couldn't Load Info", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Try Again") { attempt += 1 }
                }
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .current, .stale:
                if let asset = state.asset {
                    // The previous photo's details stay, read-only and dimmed, until the next one's arrive, instead
                    // of a spinner flashing at every step through the photos. Its editing controls go: they would
                    // write to the photo no longer selected.
                    let editable = state.canEdit(assetID)
                    ScrollView {
                        details(asset, editable: editable)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                if fitsPopover { detailsHeight = $0 }
                            }
                    }
                    .opacity(editable ? 1 : 0.5)
                    .allowsHitTesting(editable)
                    .accessibilityHidden(!editable)
                    .overlay(alignment: .top) {
                        if !editable { ProgressView().controlSize(.small).padding(.top, 8) }
                    }
                }
            }
        }
        .frame(height: fitsPopover ? min(540, max(100, detailsHeight)) : nil)
        .onReceive(NotificationCenter.default.publisher(for: .peopleChanged, object: session.services)) { _ in peopleRevision += 1 }
        .task(id: "\(assetID ?? "")-\(session.metadata.revision)-\(attempt)") { // Metadata: reload after edits.
            await AssetInspectorState.load(assetID, asset: { try await session.client.asset($0) },
                                           albums: { (try? await session.client.albums(containing: $0)) ?? [] },
                                           update: { $0(&state) })
        }
        .task(id: "\(assetID ?? "")-\(peopleRevision)") {
            guard peopleRevision > 0, let assetID else { return }
            if let loaded = try? await session.client.asset(assetID), !Task.isCancelled {
                state.loaded(loaded, for: assetID)
            }
        }
        .task(id: OCRRequest(assetID: assetID, enabled: session.features.ocr)) {
            recognizedText = nil
            guard session.features.ocr, let assetID, session.lockedFolder == nil,
                  !session.services.hiddenAssetIDs.contains(assetID) else { return }
            do {
                let lines = try await session.client.recognizedText(for: assetID)
                guard !Task.isCancelled, !session.services.hiddenAssetIDs.contains(assetID) else { return }
                recognizedText = .init(id: assetID, text: lines.joined(separator: "\n"))
            } catch ImmichError.http(404, _), ImmichError.http(403, _) {
                // The server or credential may support searching without exposing per-asset text.
            } catch {
                if !Task.isCancelled { session.handle(error) }
            }
        }
    }

    private func details(_ asset: AssetResponse, editable: Bool) -> some View {
        let exif = asset.exifInfo
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(asset.originalFileName)
                    .font(.headline)
                    .textSelection(.enabled)
                if let date = ImmichDate.parse(asset.localDateTime) {
                    Text(ImmichDate.long(date)).foregroundStyle(.secondary)
                }
            }

            if editable {
                MetadataInspectorControls(asset: asset).id(asset.id) // Metadata
            } else if let description = asset.exifInfo?.description, !description.isEmpty {
                Text(description)
            }

            if let exif, exif.make != nil || exif.model != nil || exif.lensModel != nil {
                card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text([exif.make, exif.model].compactMap { $0 }.joined(separator: " "))
                            .font(.callout.weight(.semibold))
                        if let lens = exif.lensModel {
                            Text(lens).font(.caption).foregroundStyle(.secondary)
                        }
                        let specs = exposureSpecs(exif)
                        if !specs.isEmpty {
                            HStack(spacing: 0) {
                                ForEach(Array(specs.enumerated()), id: \.offset) { i, spec in
                                    if i > 0 { Divider().frame(height: 14) }
                                    Text(spec).font(.caption.monospacedDigit()).frame(maxWidth: .infinity)
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                }
            }

            card {
                VStack(alignment: .leading, spacing: 6) {
                    row("Type", asset.originalMimeType ?? asset.type.rawValue.capitalized)
                    if let w = exif?.exifImageWidth ?? asset.width, let h = exif?.exifImageHeight ?? asset.height {
                        row("Dimensions", "\(w) × \(h)")
                        row("Resolution", "\(String(format: "%.1f", Double(w * h) / 1_000_000)) MP")
                    }
                    if let bytes = exif?.fileSizeInByte {
                        row("Size", bytes.formatted(.byteCount(style: .file)))
                    }
                    if let duration = asset.duration?.milliseconds, asset.type == .video {
                        row("Duration", Duration.formatMilliseconds(duration))
                    }
                }
            }

            if let lat = exif?.latitude, let lon = exif?.longitude,
               CLLocationCoordinate2DIsValid(.init(latitude: lat, longitude: lon)) {
                VStack(alignment: .leading, spacing: 6) {
                    let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                    InspectorMap(coordinate: coordinate)
                        .frame(height: 180)
                        .clipShape(.rect(cornerRadius: 10))
                    let place = [exif?.city, exif?.state, exif?.country].compactMap { $0 }.joined(separator: ", ")
                    if !place.isEmpty { Text(place).font(.callout) }
                }
            }

            section("People") {
                InspectorPeopleList(people: asset.people ?? [])
            }

            if !state.albums.isEmpty {
                section("Albums") {
                    FlowText(state.albums.map(\.albumName), symbol: "rectangle.stack")
                }
            }

            if let recognizedText, recognizedText.id == asset.id, !recognizedText.text.isEmpty,
               !session.services.hiddenAssetIDs.contains(asset.id) {
                section("Recognized Text") {
                    Text(recognizedText.text).textSelection(.enabled)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func exposureSpecs(_ exif: Exif) -> [String] {
        var specs: [String] = []
        if let iso = exif.iso { specs.append("ISO \(iso)") }
        if let focal = exif.focalLength { specs.append("\(focal.formatted(.number.precision(.fractionLength(0...1)))) mm") }
        if let f = exif.fNumber { specs.append("ƒ\(f.formatted(.number.precision(.fractionLength(0...1))))") }
        if let t = exif.exposureTime { specs.append("\(t) s") }
        return specs
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.callout)
    }
}

private struct OCRRequest: Equatable {
    let assetID: String?
    let enabled: Bool
}

private struct RecognizedAssetText {
    let id: String
    let text: String
}

private struct FlowText: View {
    let items: [String]
    let symbol: String

    init(_ items: [String], symbol: String) {
        self.items = items
        self.symbol = symbol
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(items, id: \.self) { Label($0, systemImage: symbol).font(.callout) }
        }
    }
}

/// A regional locator with no tile requests or native map renderer. Click for street-level detail.
struct InspectorMap: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.colorScheme) private var colorScheme
    @AuditedBitmap(.inspectorLocator) private var preview: CGImage?
    let coordinate: CLLocationCoordinate2D

    private var location: CGPoint { CGPoint(x: coordinate.longitude, y: coordinate.latitude) }

    var body: some View {
        Button {
            MKMapItem(placemark: MKPlacemark(coordinate: coordinate)).openInMaps()
        } label: {
            GeometryReader { geometry in
                ZStack {
                    Rectangle().fill(.blue.opacity(0.16))
                    if let preview {
                        Image(decorative: preview, scale: 1).resizable().scaledToFill()
                    }
                    Image(systemName: "mappin.circle.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.red, .white)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                .contentShape(Rectangle())
            }
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open Location in Maps")
        .help("Open Location in Maps")
        .task(id: RenderRequest(location: location, dark: colorScheme == .dark)) {
            let request = RenderRequest(location: location, dark: colorScheme == .dark)
            preview = nil
            let image = await Self.rasterize(request, land: Self.coastlines.value)
            guard !Task.isCancelled else { return }
            preview = image
            trace(image == nil ? "inspectorLocatorUnavailable" : "inspectorLocatorReady")
        }
        .onChange(of: location) { trace("inspectorLocationChanged") }
        .onDisappear { trace("inspectorClosed") }
    }

    private func trace(_ phase: String) {
        MimmichPerformanceTrace.mapCanvas(phase, in: session.macWindow, markers: 1,
                                           clusters: 0, places: 0, renderer: "offline-locator")
        MimmichPerformanceTrace.memoryCheckpoint(phase, session: session)
    }

    private struct Polygon: Sendable {
        let path: Path
        let bounds: CGRect
    }

    private struct RenderRequest: Equatable, Sendable {
        let location: CGPoint
        let dark: Bool
    }

    @concurrent private static func rasterize(_ request: RenderRequest, land: [Polygon]) async -> CGImage? {
        guard !Task.isCancelled, !land.isEmpty, let context = CGContext(data: nil, width: 420, height: 180,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let viewport = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        let scale = viewport.height / 26
        let widthScale = scale * max(0.42, cos(request.location.y * .pi / 180))
        let sea = request.dark ? CGColor(red: 0.13, green: 0.21, blue: 0.27, alpha: 1)
                               : CGColor(red: 0.78, green: 0.86, blue: 0.91, alpha: 1)
        context.setFillColor(sea)
        context.fill(viewport)
        context.setFillColor(gray: request.dark ? 0.24 : 0.94, alpha: 1)
        context.setStrokeColor(gray: request.dark ? 0.42 : 0.64, alpha: 1)
        context.setLineWidth(0.7)
        for wrap in [-360.0, 0, 360] {
            var transform = CGAffineTransform(a: widthScale, b: 0, c: 0, d: scale,
                tx: viewport.midX + (wrap - request.location.x) * widthScale, ty: viewport.midY - request.location.y * scale)
            for polygon in land where polygon.bounds.applying(transform).intersects(viewport) {
                guard !Task.isCancelled else { return nil }
                if let projected = polygon.path.cgPath.copy(using: &transform) {
                    context.addPath(projected)
                    context.drawPath(using: .eoFillStroke)
                }
            }
        }
        return context.makeImage()
    }

    // Public-domain Natural Earth 1:110m land, v5.1.2. Only polygon coordinates are bundled.
    private static let coastlines = Task.detached(priority: .utility) { () -> [Polygon] in
        guard let url = Bundle.main.url(forResource: "InspectorLand", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let regions = try? JSONDecoder().decode([[[CGPoint]]].self, from: data) else { return [] }
        return regions.map { rings in
            let path = Path { path in
                for ring in rings {
                    path.addLines(ring)
                    path.closeSubpath()
                }
            }
            return Polygon(path: path, bounds: path.boundingRect)
        }
    }
}
