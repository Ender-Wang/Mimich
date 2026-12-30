import SwiftUI

enum ActivityTab: Int, CaseIterable {
    case uploads, downloads, index

    var title: LocalizedStringKey {
        switch self {
        case .uploads: "Uploads"
        case .downloads: "Downloads"
        case .index: "Index"
        }
    }

    func color(in scheme: ColorScheme) -> Color {
        switch self {
        case .uploads:
            scheme == .dark ? Color(red: 255/255, green: 126/255, blue: 118/255)
                            : Color(red: 202/255, green: 73/255, blue: 69/255)
        case .downloads:
            scheme == .dark ? Color(red: 108/255, green: 189/255, blue: 255/255)
                            : Color(red: 31/255, green: 116/255, blue: 201/255)
        case .index: Color(red: 21/255, green: 187/255, blue: 66/255)
        }
    }

    var symbol: String {
        switch self {
        case .uploads: "arrow.up"
        case .downloads: "arrow.down"
        case .index: "arrow.triangle.2.circlepath"
        }
    }
}

struct ActivityButton: View {
    let services: AccountServices
    let visible: Bool
    @Binding var presented: Bool
    @State private var tab = ActivityTab.index
    @State private var openFailed = false
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    private var sync: LibraryIndexSync? { services.libraryIndex?.background }
    private var up: UploadQueue { services.upload }
    private var down: DownloadQueue { services.downloads }
    private var offline: Bool { services.catalog != nil }
    private var uploading: Bool { up.isRunning && (!up.paused || up.sending) }
    private var downloading: Bool { !down.paused && down.pending > 0 }
    private var connecting: Bool {
        if case .launching = app.phase { return true }
        return false
    }
    private var uploadIssue: Bool { up.failed > 0 || up.lastError != nil || up.unreadableCount > 0 }
    private var downloadIssue: Bool { down.failed > 0 || down.historyError }
    private var failure: ActivityTab? {
        if uploadIssue { return .uploads }
        if downloadIssue { return .downloads }
        if sync?.indicator == .warning { return .index }
        return nil
    }
    private var initialTab: ActivityTab {
        if offline { return .index }
        if let failure { return failure }
        if uploading { return .uploads }
        if downloading { return .downloads }
        if sync?.active == true { return .index }
        if up.paused { return .uploads }
        if down.paused { return .downloads }
        return .index
    }
    private var summary: String {
        if offline { return String(localized: "Offline") }
        var states: [String] = []
        if uploading { states.append(String(localized: "Uploading")) }
        if downloading { states.append(String(localized: "Downloading")) }
        if sync?.active == true { states.append(String(localized: "Indexing")) }
        if uploadIssue { states.append(String(localized: "Uploads need attention")) }
        if downloadIssue { states.append(String(localized: "Downloads need attention")) }
        if sync?.indicator == .warning { states.append(String(localized: "Index needs attention")) }
        if up.paused && !uploading { states.append(String(localized: "Uploads paused")) }
        if down.paused { states.append(String(localized: "Downloads paused")) }
        if sync?.indicator == .paused { states.append(String(localized: "Index paused")) }
        return states.isEmpty ? String(localized: "No active tasks") : states.joined(separator: " · ")
    }

    private var badge: String? {
        if offline { return "wifi.slash" }
        if failure != nil { return "exclamationmark.triangle.fill" }
        if up.paused || down.paused || sync?.indicator == .paused { return "pause.fill" }
        return nil
    }

    var body: some View {
        Button {
            if !presented { tab = initialTab }
            presented.toggle()
        } label: {
            ActiveChannels(upload: uploading, download: downloading, index: sync?.active == true,
                           uploadCompletions: up.successfulRuns, downloadCompletions: down.successfulRuns,
                           motion: !reduceMotion && visible && phase == .active)
                .frame(width: MimichChromeMetrics.primaryPillHeight, height: MimichChromeMetrics.primaryPillHeight)
                .overlay(alignment: .bottomTrailing) {
                    if let badge {
                        Image(systemName: badge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(!offline && failure != nil ? Color.orange : .primary)
                            .frame(width: 14, height: 14)
                            .background(.regularMaterial, in: Circle())
                            .id(badge).transition(.opacity)
                            .accessibilityHidden(true)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: badge)
                .contentShape(Circle())
        }
        .buttonStyle(MimichControlStyle(selected: presented))
        .adaptiveGlass(in: Circle(), interactive: true)
        .help(Text(summary))
        .accessibilityLabel("Activity")
        .accessibilityValue(Text(summary))
        .popover(isPresented: $presented, arrowEdge: .top) {
            ActivityPopoverLayout { panel }
                .alert("Couldn’t Open Download Folder", isPresented: $openFailed) {
                    Button("OK") {}
                } message: {
                    Text("Check that the folder is available or choose another folder.")
                }
        }
    }

    private var panel: some View {
        ActivityPages(selection: tab) { page($0) }
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .frame(width: 410)
            .clipped()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: PopoverMetrics.spacing) {
            Text("Activity").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 22)
                .overlay(alignment: .trailing) { headerAction }
            MimichTabStrip(options: ActivityTab.allCases, selection: tab, spacing: 3) { destination in
                Button { tab = destination } label: {
                    HStack(spacing: 4) {
                        Image(systemName: destination.symbol).foregroundStyle(destination.color(in: scheme))
                        Text(destination.title)
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity)
                    .frame(height: MimichChromeMetrics.primaryControlHeight)
                    .contentShape(Capsule())
                }
                .buttonStyle(MimichControlStyle(selected: tab == destination))
                .accessibilityAddTraits(tab == destination ? .isSelected : [])
            }
            .mimichTabCapsule(height: MimichChromeMetrics.primaryPillHeight)
        }
        .padding([.horizontal, .top], PopoverMetrics.inset)
        .padding(.bottom, 16)
        .background {
            Rectangle().fill(.regularMaterial)
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 12)
                    }
                }
        }
    }

    private var headerAction: some View {
        ZStack(alignment: .trailing) {
            Group {
                if !offline && tab == .downloads {
                    Button("Open Folder", systemImage: "folder") {
                        let key = services.libraryIndex?.store.downloadFolderKey
                        openFailed = !DownloadFolder.open(DownloadFolder.preferred(key))
                    }
                    .help("Open the default download folder in Finder")
                } else if !offline && tab == .uploads {
                    Button("Choose Files…", systemImage: "plus") {
                        MimichUITrace.action(.importAction, "chooseFiles")
                        up.chooseFiles(destinations: writableAlbums.map { ($0.id, $0.albumName) })
                    }
                    .disabled(up.discovering).traceMimichElement(.importAction)
                }
            }
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .buttonStyle(.borderless).controlSize(.small)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: tab)
    }

    private var writableAlbums: [Album] { services.albums.filter { $0.canEdit(services.user?.id) } }

    @ViewBuilder private func page(_ selection: ActivityTab) -> some View {
        if let catalog = services.catalog {
            VStack(alignment: .leading, spacing: 10) {
                if connecting { ProgressView("Connecting…").controlSize(.small) }
                else {
                    Label("Offline", systemImage: "wifi.slash")
                    Button("Reconnect") { Task { await app.retryOfflineValidation() } }
                }
                if selection == .index {
                    LibraryIndexCoverageRows(saved: catalog.launch.coverage)
                    if let synced = catalog.launch.coverage.lastSync {
                        Text("Synced \(synced, format: .dateTime.month().day().hour().minute())")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else { Text("Reconnect to manage transfers.").foregroundStyle(.secondary) }
            }
        } else {
            switch selection {
            case .uploads:
                UploadProgressView(queue: up, albums: writableAlbums, embedded: true)
            case .downloads:
                DownloadProgressView(services: services)
            case .index:
                if let sync { ActivityIndexView(sync: sync, presented: $presented) }
                else { Text("Library Index unavailable.").foregroundStyle(.secondary) }
            }
        }
    }
}

// AppKit proposes the old popover height for one layout pass and centers the new
// content inside it. Report the page's ideal size, but place it at the top of that
// proposal so the header and tabs never inherit the transient vertical offset.
private struct ActivityPopoverLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(.unspecified)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let offered = proposal.height ?? bounds.height
        let top = offered > 0 && offered.isFinite ? bounds.midY - offered / 2 : bounds.minY
        subviews[0].place(at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading,
                          proposal: ProposedViewSize(bounds.size))
    }
}

private let activityPageLimit: CGFloat = 474 + PopoverMetrics.inset

/// Keep visited scroll views alive for the lifetime of this popover. The top safe
/// area reserves the header. The bottom inset scrolls with the last row.
private struct ActivityPages<Page: View>: View {
    let selection: ActivityTab
    @ViewBuilder let page: (ActivityTab) -> Page
    @State private var heights: [ActivityTab: CGFloat] = [:]
    @State private var lastHeight: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // While a new page measures, keep the previous height instead of collapsing to the empty state.
        let height = heights[selection] ?? lastHeight ?? (116 + PopoverMetrics.inset)
        let motion: Animation? = reduceMotion ? nil : .easeOut(duration: 0.24)
        ZStack(alignment: .topLeading) {
            ForEach(ActivityTab.allCases, id: \.self) { tab in
                if selection == tab || heights[tab] != nil {
                    let visible = selection == tab
                    ScrollView {
                        page(tab).frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding([.horizontal, .bottom], PopoverMetrics.inset)
                    }
                    .modifier(ActivityScrollEnd(visible: visible))
                    .onScrollGeometryChange(for: CGFloat.self) {
                        min(activityPageLimit, max(44 + PopoverMetrics.inset, ceil($0.contentSize.height)))
                    } action: { _, measured in
                        heights[tab] = measured
                    }
                    .frame(height: heights[tab] ?? height)
                    .opacity(visible ? 1 : 0)
                    .offset(x: visible || reduceMotion ? 0 : (tab.rawValue > selection.rawValue ? 7 : -7))
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
                    .disabled(!visible)
                    .transition(.opacity)
                }
            }
        }
        .modifier(ActivityViewport(animatableData: height))
        .animation(motion, value: selection)
        .animation(lastHeight == nil ? nil : motion, value: height)
        .onChange(of: heights[selection]) {
            if let measured = heights[selection] { lastHeight = measured }
        }
    }
}

// AppKit changes the scroll view's bottom inset while the popover resizes.
// Preserve the end position through that change, leaving other offsets alone.
private struct ActivityScrollEnd: ViewModifier {
    let visible: Bool
    @State private var atEnd = false
    @State private var position = ScrollPosition()

    func body(content: Content) -> some View {
        content.scrollPosition($position)
            .onScrollGeometryChange(for: Bool?.self) { geometry in
                guard visible, geometry.contentInsets.bottom > 0 else { return nil }
                return geometry.contentSize.height > activityPageLimit &&
                    geometry.visibleRect.maxY >= geometry.contentSize.height + geometry.contentInsets.bottom - 0.5
            } action: { previous, current in
                guard let current else { return }
                if previous == nil && atEnd && !current { position.scrollTo(edge: .bottom) }
                else { atEnd = current }
            }
    }
}

// Interpolate the intrinsic height itself so the native popover follows the page transition.
private struct ActivityViewport: ViewModifier, Animatable {
    nonisolated var animatableData: CGFloat

    func body(content: Content) -> some View {
        // Clip the whole panel above the safe-area inset so rows can pass under the material.
        content.frame(height: animatableData.rounded(), alignment: .topLeading)
    }
}

private struct ActiveChannels: View {
    let upload: Bool
    let download: Bool
    let index: Bool
    let uploadCompletions: Int
    let downloadCompletions: Int
    let motion: Bool

    var body: some View {
        ZStack {
            IndexArrows(running: motion && index)
            TransferArrow(channel: .uploads, running: motion && upload, completions: motion ? uploadCompletions : 0)
                .rotationEffect(.degrees(180)).scaleEffect(0.63).offset(x: -3.3)
            TransferArrow(channel: .downloads, running: motion && download, completions: motion ? downloadCompletions : 0,
                          stagger: upload)
                .scaleEffect(0.63).offset(x: 3.3)
        }
        .frame(width: 26, height: 26)
        .id(motion) // Discard in-flight animations when hidden or Reduce Motion is enabled.
    }
}

private struct IndexArrows: View {
    let running: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var spin: IndexSpin?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: spin == nil)) { _ in
            let angle = spin?.sample(at: ProcessInfo.processInfo.systemUptime).angle ?? 0
            Image(systemName: ActivityTab.index.symbol)
                .resizable().scaledToFit()
                .foregroundStyle(ActivityTab.index.color(in: scheme))
                .frame(width: 26, height: 26)
                .rotationEffect(.degrees(angle))
        }
        .task(id: running) {
            let now = ProcessInfo.processInfo.systemUptime
            if running {
                spin = IndexSpin(start: now, previous: spin)
            } else if var ending = spin {
                let delay = ending.stop(at: now)
                spin = ending
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                spin = nil
            }
        }
    }
}

// Carry angular velocity through a restart. The two arrows look identical every 180°.
private struct IndexSpin {
    private static let speed = 360.0 / 1.3
    private static let ramp = 0.22
    private static let brake = 0.65
    private let start: Double
    private let initial: (angle: Double, speed: Double)
    private var finish: (time: Double, angle: Double)?

    init(start: Double, previous: Self?) {
        self.start = start
        initial = previous?.sample(at: start) ?? (0, 0)
    }

    func sample(at now: Double) -> (angle: Double, speed: Double) {
        if let finish, now >= finish.time - Self.brake {
            let remaining = max(0, finish.time - now)
            let speed = Self.speed * remaining / Self.brake
            return (finish.angle - speed * remaining / 2, speed)
        }
        let elapsed = max(0, now - start)
        let ramp = min(elapsed, Self.ramp)
        let speed = initial.speed + (Self.speed - initial.speed) * ramp / Self.ramp
        let angle = initial.angle + (initial.speed + speed) * ramp / 2 + Self.speed * (elapsed - ramp)
        return (angle, speed)
    }

    mutating func stop(at now: Double) -> Double {
        // Finish accelerating even on a very short sync. Reserve the final quarter
        // turn for a uniform slowdown, coasting only as far as the next aligned stop.
        let coast = max(now, start + Self.ramp)
        let angle = sample(at: coast).angle
        let brakingDistance = Self.speed * Self.brake / 2
        let target = ceil((angle + brakingDistance) / 180) * 180
        let end = coast + (target - angle - brakingDistance) / Self.speed + Self.brake
        finish = (end, target)
        return end - now
    }
}

private struct TransferArrow: View {
    let channel: ActivityTab
    let running: Bool
    let completions: Int
    var stagger = false
    @State private var pass = 0.0
    @State private var availableAt: ContinuousClock.Instant?
    @State private var lastCompletion: Int?
    @State private var breathing = false

    private struct StateKey: Equatable {
        let running: Bool
        let completions: Int
    }

    var body: some View {
        ActivityStroke(channel: channel, breathing: breathing, animatableData: pass)
            .task(id: StateKey(running: running, completions: completions)) {
                let finished = lastCompletion.map { completions > $0 } ?? false
                lastCompletion = completions
                guard running || finished else { return }

                // Finish the current stroke before switching to or from a completion breath.
                let cycle = Duration.milliseconds(2800)
                let first = ContinuousClock.now + (running && stagger ? cycle / 2 : .zero)
                try? await Task.sleep(until: max(first, availableAt ?? first), clock: .continuous)
                while !Task.isCancelled {
                    let start = ContinuousClock.now
                    let duration = running ? 1.08 : 0.56
                    breathing = !running
                    availableAt = start + .seconds(duration)
                    withAnimation(.linear(duration: duration)) { pass += 1 }
                    guard running else { return }
                    try? await Task.sleep(until: start + cycle, clock: .continuous)
                }
            }
    }
}

private struct ActivityStroke: View, Animatable {
    @Environment(\.colorScheme) private var scheme
    let channel: ActivityTab
    let breathing: Bool
    nonisolated var animatableData: Double

    var body: some View {
        Canvas { context, _ in
            let color = channel.color(in: scheme)
            let phase = animatableData.truncatingRemainder(dividingBy: 1)
            let tip = CGPoint(x: 13, y: 19)
            let tail = CGPoint(x: 13, y: 7)
            let left = CGPoint(x: 9.5, y: 15.5)
            let right = CGPoint(x: 16.5, y: 15.5)
            var path = Path()
            path.move(to: tail)
            path.addLine(to: tip)
            path.move(to: left)
            path.addLine(to: tip)
            path.addLine(to: right)
            let width = breathing ? 2.25 + 0.55 * (1 - cos(2 * .pi * phase)) : 2.25
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            guard !breathing, phase > 0 else { return }

            // Measure from the tip so both wings peak together. Ease the shaft
            // back to normal as the wave enters the head to keep the V open.
            let radius = 3.1
            let shaft = tip.y - tail.y
            let remaining = shaft + radius - (shaft + 2 * radius) * phase
            for start in [tail, left, right] {
                let dx = tip.x - start.x, dy = tip.y - start.y
                let length = hypot(dx, dy)
                let x = dx / length, y = dy / length
                swell(&context, color: color, center: length - remaining, radius: radius,
                      length: length, taper: start == tail ? 5 : 1.8) { s, w in
                    CGPoint(x: start.x + s * x - w * y, y: start.y + s * y + w * x)
                }
            }
        }
    }

    // Thicken both sides of a fixed centerline, tapering at the rounded ends.
    private func swell(_ context: inout GraphicsContext, color: Color, center: Double, radius: Double, length: Double,
                       taper: Double, point: (Double, Double) -> CGPoint) {
        let start = max(0, center - radius), end = min(length, center + radius)
        guard end > start else { return }
        var shape = Path()
        for i in 0...49 {
            let s = start + (end - start) * Double(min(i, 49 - i)) / 24
            let wave = (1 + cos(.pi * (s - center) / radius)) / 2
            let w = 1.125 * (1 + 0.65 * wave * min(1, s / 1.8, (length - s) / taper))
            let p = point(s, i <= 24 ? w : -w)
            if i == 0 { shape.move(to: p) } else { shape.addLine(to: p) }
        }
        shape.closeSubpath()
        context.fill(shape, with: .color(color))
    }
}
