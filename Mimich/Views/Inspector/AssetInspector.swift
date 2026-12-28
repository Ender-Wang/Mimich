import MapKit
import SwiftUI

/// Animate the measured width so the shared toolbar glass follows the button on every frame.
struct GridInfoTool: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: AssetGridModel?
    var width: CGFloat = MimichChromeMetrics.primaryPillHeight
    var height: CGFloat = MimichChromeMetrics.primaryPillHeight
    var spacing: CGFloat = MimichChromeMetrics.toolbarButtonSpacing

    func body(content: Content) -> some View {
        let available = model?.currentAssetID != nil
        content
            .modifier(MimichToolbarLeadingInset(inset: available ? width + spacing : 0))
            .overlay(alignment: .leading) {
                if let model, available {
                    AssetInfoButton(model: model, width: width, height: height)
                        .mimichPageToolGlass(interactive: true)
                        .transition(.scale(scale: 0.06, anchor: .leading).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : MimichChromeMetrics.backAnimation, value: available)
    }
}

struct AssetInfoButton: View {
    @Environment(\.mimichNavigationScroll) private var navigationScroll
    @Environment(\.mimichBackdropRoute) private var route
    @State private var source = InfoPopoverSource()
    @State private var holdsNavigation = false
    let model: AssetGridModel
    var anchor: AssetGridModel.InfoAnchor = .grid
    var width: CGFloat = MimichChromeMetrics.primaryControlHeight
    var height: CGFloat = MimichChromeMetrics.primaryControlHeight
    var step: ((Int) -> Void)?

    private var presented: Binding<Bool> {
        Binding(get: { model.infoAnchor == anchor }, set: { showing in
            if !showing, model.infoAnchor == anchor { model.infoAnchor = nil }
        })
    }

    var body: some View {
        // Read selection here so a retained, dismissed popover no longer observes it.
        if let assetID = model.currentAssetID { button(for: assetID) }
    }

    private func button(for assetID: String) -> some View {
        let above = anchor == .fullScreen
        let progress = anchor == .grid ? 0 : model.infoSwipeProgress
        return Button { model.toggleInfo(at: anchor) } label: {
            Image(systemName: "info.circle").mimichIcon(.toolbar)
                .frame(width: width, height: height)
                .background(Circle().fill(.primary.opacity(0.14 * progress)))
                .scaleEffect(1 + 0.1 * progress)
                .contentShape(Rectangle())
        }
        .buttonStyle(MimichControlStyle(selected: progress > 0))
        .accessibilityLabel("Info")
        .help("Info")
        .traceMimichElement(anchor == .grid ? .gridInfo : .viewerInfo)
        .background(source.allowsHitTesting(false))
        .popover(isPresented: presented, arrowEdge: above ? .top : .bottom) {
            // Native toolbar items live outside the grid's environment, including Locked Folder.
            if let session = model.session {
                AssetInfoPopover(presented: presented, assetID: assetID, model: model, source: source, above: above, move: move)
                    .environment(session)
                    .focusedSceneValue(\.gridModel, model)
            }
        }
        .onChange(of: presented.wrappedValue, initial: true) { _, showing in holdNavigation(showing) }
        .onDisappear {
            // Clearing selection can remove the button in the same update that closes Info.
            holdNavigation(false)
            if presented.wrappedValue { presented.wrappedValue = false }
        }
    }

    private func holdNavigation(_ showing: Bool) {
        guard holdsNavigation != showing else { return }
        holdsNavigation = showing
        navigationScroll?.hold(showing, for: route)
        MimichUITrace.state(anchor == .grid ? .gridInfo : .viewerInfo, "presented", showing)
    }

    private func move(_ press: KeyPress) -> KeyPress.Result {
        if let step {
            guard press.key == .leftArrow || press.key == .rightArrow else { return .ignored }
            step(press.key == .leftArrow ? -1 : 1)
        } else {
            guard let direction = AssetGridView.move(for: press.key, modifiers: press.modifiers) else { return .ignored }
            Task { await model.move(direction, extending: press.modifiers.contains(.shift)) }
        }
        return .handled
    }
}

/// Measure from the actual button, including when AppKit hosts it in the title bar.
private struct InfoPopoverSource: NSViewRepresentable {
    let view = NSView()

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}

    func availableHeight(above: Bool) -> CGFloat? {
        guard let window = view.window else { return nil }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        let visible = window.frame.intersection(window.screen?.visibleFrame ?? window.frame)
        let room = above ? visible.maxY - rect.maxY : rect.minY - visible.minY
        // Leave space for the arrow, border and a small gap at the window edge.
        return max(0, floor(room) - 40)
    }
}

private struct AssetInfoPopover: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var presented: Bool
    let assetID: String?
    let model: AssetGridModel
    let source: InfoPopoverSource
    let above: Bool
    let move: (KeyPress) -> KeyPress.Result
    @FocusState private var focused: Bool

    @State private var state = AssetInspectorState()
    @State private var attempt = 0 // Retry
    @State private var peopleRevision = 0 // People
    @State private var detailsHeight: CGFloat?
    @State private var heightLimit: CGFloat?
    @State private var dismissed = false
    @State private var recognizedText: RecognizedAssetText?

    var body: some View {
        Group {
            switch state.phase(for: assetID) {
            case .none:
                ContentUnavailableView("No Selection", systemImage: "info.circle",
                                       description: Text("Select a single photo to see its details."))
            case .failed:
                if session.services.catalog != nil {
                    ContentUnavailableView("Reconnect to load info", systemImage: "wifi.slash")
                } else {
                    ContentUnavailableView {
                        Label("Couldn't Load Info", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("Try Again") { attempt += 1 }
                    }
                }
            case .loading:
                ProgressView().padding(PopoverMetrics.inset)
            case .current, .stale:
                if let asset = state.asset {
                    // The previous photo's details stay, read-only and dimmed, until the next one's arrive, instead
                    // of a spinner flashing at every step through the photos. Its editing controls go: they would
                    // write to the photo no longer selected.
                    let editable = state.canEdit(assetID)
                    ScrollView {
                        details(asset, editable: editable && session.services.catalog == nil)
                            .onGeometryChange(for: CGFloat?.self) { editable ? ceil($0.size.height) : nil } action: {
                                if let height = $0 { detailsHeight = height }
                            }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: detailsHeight.map { min($0, heightLimit ?? $0) })
                    .opacity(editable ? 1 : 0.5)
                    .allowsHitTesting(editable)
                    .accessibilityHidden(!editable)
                    .overlay(alignment: .top) {
                        if !editable { ProgressView().controlSize(.small).padding(.top, 8) }
                    }
                }
            }
        }
        .frame(width: 340)
        .onExitCommand { presented = false }
        // SwiftUI can retain a dismissed popover. Release its renderer even if Info reopens on the same button.
        .onChange(of: presented) { if !presented { dismissed = true } }
        .onAppear { heightLimit = source.availableHeight(above: above) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification, object: source.view.window)) { _ in
            heightLimit = source.availableHeight(above: above)
        }
        .background {
            // Keep arrow navigation outside the description editor's responder chain.
            Color.clear
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onAppear { focused = true }
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], action: move)
        }
        .onReceive(NotificationCenter.default.publisher(for: .peopleChanged, object: session.services)) { _ in peopleRevision += 1 }
        .task(id: "\(assetID ?? "")-\(session.metadata.revision)-\(attempt)") { // Metadata: reload after edits.
            if let catalog = session.services.catalog {
                await AssetInspectorState.load(assetID, asset: { id in
                    guard let detail = await catalog.detail(id), !session.services.hiddenAssetIDs.contains(id) else {
                        throw URLError(.resourceUnavailable)
                    }
                    return detail
                }, albums: { _ in [] }, update: { $0(&state) })
                return
            }
            let library = session.lockedFolder == nil ? session.services.libraryIndex : nil
            let ticket = library?.detailLease
            await AssetInspectorState.load(assetID, asset: { id in
                if let saved = await library?.read(IndexedDetail.self, .detail, key: id),
                   saved.row.owner == session.user?.id, !session.services.hiddenAssetIDs.contains(id) {
                    state.preview(saved.asset, for: id)
                }
                try Task.checkCancellation()
                let fresh = try await session.client.asset(id)
                if let ticket, let owner = session.user?.id, !session.services.hiddenAssetIDs.contains(id),
                   let detail = IndexedDetail(fresh, owner: owner), fresh.id == id {
                    await library?.write(detail, .detail, key: id, lease: ticket)
                }
                return fresh
            },
                                           albums: { (try? await session.client.albums(containing: $0)) ?? [] },
                                           update: { $0(&state) })
        }
        .task(id: "\(assetID ?? "")-\(peopleRevision)") {
            guard session.services.catalog == nil, peopleRevision > 0, let assetID else { return }
            if let loaded = try? await session.client.asset(assetID), !Task.isCancelled {
                state.loaded(loaded, for: assetID)
            }
        }
        .task(id: OCRRequest(assetID: assetID, enabled: session.features.ocr)) {
            recognizedText = nil
            guard session.services.catalog == nil, session.features.ocr, let assetID, session.lockedFolder == nil,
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
        return VStack(alignment: .leading, spacing: PopoverMetrics.spacing) {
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
                    VStack(spacing: 8) {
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
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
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
                        row("Size", ImmichByteCount.format(bytes))
                    }
                    if let duration = asset.duration?.milliseconds, asset.type == .video {
                        row("Duration", Duration.formatMilliseconds(duration))
                    }
                }
            }

            if let lat = exif?.latitude, let lon = exif?.longitude,
               CLLocationCoordinate2DIsValid(.init(latitude: lat, longitude: lon)) {
                VStack(spacing: 6) {
                    let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                    ZStack {
                        if !dismissed { InspectorMap(assetID: asset.id, coordinate: coordinate) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 180, maxHeight: 180)
                    .clipShape(.rect(cornerRadius: 10))
                    let pending = model.infoAnchor == .viewer && model.isResolvingPlace(for: asset.id)
                    let place = pending ? "" : model.viewerAddress(for: asset) ?? [exif?.city, exif?.state, exif?.country].compactMap { $0 }.joined(separator: ", ")
                    Text(place).font(.callout).multilineTextAlignment(.center)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: place)
                        .frame(height: place.isEmpty ? 0 : nil)
                        .accessibilityHidden(place.isEmpty)
                    if state.canEdit(assetID), assetID == asset.id, let sync = session.services.placeSync,
                       sync.canAdjust([asset.id]), !session.services.hiddenAssetIDs.contains(asset.id),
                       !asset.isTrashed, asset.visibility != "locked", asset.visibility != "hidden" {
                        Button("Adjust Place Name…") {
                            presented = false
                            session.metadata.present(.placeName, ids: [asset.id])
                        }
                        .buttonStyle(.link)
                        .disabled(session.metadata.busy)
                    }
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
        .padding(PopoverMetrics.inset)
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

    @ViewBuilder private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Divider()
        content().frame(maxWidth: .infinity, alignment: .leading)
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

private struct InspectorMap: View {
    @Environment(LibrarySession.self) private var session
    @State private var styleError: String?
    let assetID: String
    let coordinate: CLLocationCoordinate2D

    private var canLoadTiles: Bool {
        session.features.map && session.lockedFolder == nil && !session.services.hiddenAssetIDs.contains(assetID)
    }

    var body: some View {
        ZStack {
            if canLoadTiles, styleError == nil {
                ExploreMapSurface(content: .location(assetID: assetID, coordinate: coordinate),
                                  styleError: $styleError, onRenderer: trace)
            } else {
                VStack(spacing: 8) {
                    Label("Map Unavailable", systemImage: "map")
                    Text(verbatim: String(format: "%.6f, %.6f", coordinate.latitude, coordinate.longitude))
                        .monospacedDigit().textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                MKMapItem(placemark: MKPlacemark(coordinate: coordinate)).openInMaps()
            } label: {
                Image(systemName: "arrow.up.right.square").mimichIcon(.compact)
                    .frame(width: 28, height: 28).contentShape(Circle())
            }
            .buttonStyle(MimichControlStyle())
            .adaptiveGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Open Location in Maps")
            .help("Open Location in Maps")
            .padding(8)
        }
    }

    private func trace(_ phase: String) {
        MimichPerformanceTrace.mapCanvas(phase, in: session.macWindow, markers: 1,
                                           clusters: 0, places: 0, renderer: "inspector-maplibre")
        MimichPerformanceTrace.memoryCheckpoint(phase, session: session)
    }
}
