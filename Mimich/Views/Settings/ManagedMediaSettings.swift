import SwiftUI

extension MediaQuality {
    var label: String {
        switch self {
        case .thumbnail: String(localized: "Thumbnail")
        case .preview: String(localized: "Preview")
        case .full: String(localized: "Full")
        case .original: String(localized: "Original")
        case .poster: String(localized: "Poster Only")
        case .playback: String(localized: "Playback")
        }
    }
}

private extension MediaQuality {
    var coverage: String {
        switch self {
        case .thumbnail: String(localized: "Photo Thumbnails")
        case .preview: String(localized: "Photo Previews")
        case .full: String(localized: "Full Photos")
        case .original: String(localized: "Original Photos")
        case .poster: String(localized: "Video Posters")
        case .playback: String(localized: "Playable Videos")
        }
    }
}

struct ManagedMediaSettings: View {
    let cache: ManagedMediaSync
    @State private var confirmClear = false
    @State private var confirmRebuild = false
    private struct Change {
        let video: Bool
        let quality: MediaQuality
    }

    @State private var change: Change?
    @State private var custom = ""
    @State private var editingLimit = false
    private let presets = [1, 5, 10, 20, 50, 100]

    private var status: LocalizedStringKey {
        switch cache.phase {
        case .off: "Off"
        case .checking: "Checking…"
        case .rebuilding: "Checking cached files…"
        case .caching: "Caching \(photoTitle) and \(videoTitle)…"
        case .paused: "Paused"
        case .waiting: "Waiting for Connection"
        case .metered: "Waiting for an Unmetered Network"
        case .lowSpace: "Low Disk Space"
        case .limited: "Storage Limit Reached"
        case .incomplete: cache.usage.fallbacks > 0 ? "Requested Quality Unavailable" : "Waiting for Library Index"
        case .current: "Up to Date"
        case .failed: "Incomplete"
        case .clearing: "Clearing…"
        }
    }

    private var photoTitle: String { cache.selection.photo.coverage }
    private var videoTitle: String {
        cache.selection.video == .original ? String(localized: "Original Videos") : cache.selection.video.coverage
    }

    private func qualityPicker(video: Bool) -> some View {
        let current = video ? cache.selection.video : cache.selection.photo
        let binding = Binding(get: { current }, set: { next in
            if next != current { change = Change(video: video, quality: next) }
        })
        return Picker(video ? LocalizedStringKey("Video Quality") : "Photo Quality", selection: binding) {
            ForEach(video ? MediaQuality.videos : MediaQuality.photos, id: \.self) { choice in
                Text(choice.label).tag(choice)
            }
        }
        .mimichPickerHover()
    }

    private var selection: Binding<Int> {
        Binding {
            presets.contains(cache.limitGB) || cache.limitGB == 0 ? cache.limitGB : -1
        } set: { value in
            if value == -1 {
                custom = cache.limitGB == 0 ? "" : String(cache.limitGB)
                editingLimit = true
            } else {
                cache.setLimit(value)
            }
        }
    }

    private func space(_ bytes: Int64) -> Text {
        Text(bytes, format: .byteCount(style: .decimal))
    }

    var body: some View {
        let usage = cache.usage
        let budget = cache.limit
        Section {
            Toggle("Keep Offline", isOn: Binding(get: { cache.enabled }, set: cache.setEnabled))
                .mimichRowHover()
            qualityPicker(video: false)
            qualityPicker(video: true)
            Picker("Storage Limit", selection: selection) {
                ForEach(presets, id: \.self) { value in Text("\(value) GB").tag(value) }
                Text("Custom…").tag(-1)
                Text("No Limit").tag(0)
            }
            .mimichPickerHover()
            if selection.wrappedValue == -1 {
                LabeledContent("Custom Limit") {
                    Button("\(cache.limitGB) GB…") { selection.wrappedValue = -1 }
                        .mimichLabelHover()
                }
            }
            LabeledContent("Status") {
                if cache.phase == .rebuilding, let shard = cache.rebuildShard {
                    ProgressView(value: Double(shard), total: 256).frame(width: 90)
                        .accessibilityLabel("Checking cached files…")
                }
                Text(status)
            }
            LabeledContent(photoTitle) { Text("\(usage.photos) of \(usage.eligiblePhotos)") }
            LabeledContent(videoTitle) { Text("\(usage.videos) of \(usage.eligibleVideos)") }
            if usage.fallbacks > 0 {
                LabeledContent("Fallback Copies") { Text(usage.fallbacks, format: .number) }
            }
            MediaStorageBar(usage: usage, limit: budget)
            MediaEstimate(title: "Per 1,000 \(photoTitle)", sample: usage.thumbnails, eligible: usage.eligiblePhotos, unit: 1000)
            MediaEstimate(title: "Per 100 \(videoTitle)", sample: usage.posters, eligible: usage.eligibleVideos, unit: 100)
            LabeledContent("Estimated Library Size") {
                if let total = usage.estimatedTotal {
                    space(total)
                } else { Text("Estimating…") }
            }
            .help("Projected storage for all eligible indexed items at the selected qualities, before applying the limit.")
            if let date = cache.lastSync {
                LabeledContent("Last Complete Sync") { Text(date, format: .dateTime.month().day().hour().minute()) }
            }
            HStack {
                if cache.enabled {
                    Button(cache.paused ? "Resume" : "Pause") { cache.setPaused(!cache.paused) }
                        .mimichLabelHover()
                    Button("Sync Now") { cache.sync(retryFallbacks: true) }
                        .mimichLabelHover()
                        .disabled(cache.paused || cache.busy)
                    Button("Rebuild Media Cache") { confirmRebuild = true }
                        .mimichLabelHover()
                        .disabled(!cache.canRebuild)
                }
                Spacer()
                Button("Clear Media Cache…") { confirmClear = true }
                    .mimichLabelHover(destructive: true)
            }
            #if DEBUG
            if MediaSourceTrace.enabled {
                Button("Copy Cache Diagnostics") {
                    let report = cache.diagnosticSummary + "\n" + MediaSourceTrace.summary
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                }
                .mimichLabelHover()
            }
            #endif
        } header: {
            SettingsHeading.mediaCache
        } footer: {
            Text("Saves the newest captures first and leaves 20 GB free. Larger files may reduce coverage. Videos always include a poster. Turning Keep Offline off retains saved files. Automatic caching waits on metered networks.")
        }
        .disabled(cache.phase == .clearing || cache.resetting)
        .task { await cache.refreshUsage() }
        .alert("Change Cache Quality?", isPresented: Binding(get: { change != nil }, set: { if !$0 { change = nil } }),
               presenting: change) { request in
            Button("Cancel", role: .cancel) { MediaSourceTrace.record(.qualityCancelled) }
            Button("Change Quality", role: .destructive) {
                Task { await cache.changeQuality(request.quality, video: request.video) }
            }
        } message: { request in
            let bytes = request.video ? usage.posters.bytes : usage.thumbnails.bytes
            let media = request.video ? String(localized: "Videos") : String(localized: "Photos")
            Text("\(media) will switch to \(request.quality.label). This removes \(space(bytes)) of cached files for this type. Keep Offline will refill them when active. Your server files are unchanged.")
        }
        .alert("Set Storage Limit", isPresented: $editingLimit) {
            TextField("GB", text: $custom)
            Button("Cancel", role: .cancel) {}
            Button("Apply") { if let value = Int(custom) { cache.setLimit(value) } }
                .disabled(!(1...1_000_000).contains(Int(custom) ?? 0))
        } message: {
            Text("Enter a whole number of GB. Lowering the limit can remove older cached images when caching runs.")
        }
        .alert("Rebuild Media Cache?", isPresented: $confirmRebuild) {
            Button("Cancel", role: .cancel) {}
            Button("Rebuild Media Cache") { cache.rebuild() }
        } message: {
            Text("Check this account’s cached media and download missing or damaged files within the storage limit. Usable copies will stay available.")
        }
        .alert("Clear Media Cache?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { Task { await cache.clear() } }
        } message: {
            Text("Turn off Keep Offline and remove this account’s managed media from this Mac. Your browsing cache, library index, other downloads and server files will stay intact.")
        }
    }
}

private struct MediaEstimate: View {
    let title: LocalizedStringKey
    let sample: MediaUsage.Breakdown
    let eligible: Int
    let unit: Int

    var body: some View {
        LabeledContent {
            if eligible == 0 { Text("No items") }
            else if let bytes = sample.estimate(for: unit) {
                Text(bytes, format: .byteCount(style: .decimal))
            } else {
                Text("Estimating…")
            }
        } label: {
            Text(title)
            if sample.current > 0 {
                HStack(spacing: 4) {
                    if sample.current < min(unit, eligible) {
                        Text("Preliminary · \(sample.current.formatted()) sampled")
                    } else {
                        Text("\(sample.current.formatted()) sampled")
                    }
                    if let projected = sample.estimate(for: eligible) {
                        Text("· \(projected, format: .byteCount(style: .decimal)) total")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

private struct MediaStorageBar: View {
    let usage: MediaUsage
    let limit: Int64

    private enum Kind: Hashable { case photos, videos, remaining }

    private struct Segment: Identifiable {
        let id: Kind
        let title: LocalizedStringKey
        let color: Color
        let bytes: Int64
        var count: Int?
        var breakdown: [MediaQuality: Int64] = [:]
        var available: Int64?

        var detail: Text {
            if let count {
                let sizes = MediaQuality.allCases.compactMap { quality -> String? in
                    guard let amount = breakdown[quality] else { return nil }
                    let label = quality == .poster ? String(localized: "Posters") : quality.label
                    return "\(label) \(amount.formatted(.byteCount(style: .decimal)))"
                }.joined(separator: " · ")
                return Text("\(Text("\(count) items")) · \(sizes)")
            } else if let available, available < bytes {
                return Text("\(bytes, format: .byteCount(style: .decimal)) remaining · \(available, format: .byteCount(style: .decimal)) available now")
            } else {
                return Text(bytes, format: .byteCount(style: .decimal, includesActualByteCount: true))
            }
        }
    }

    private var segments: [Segment] {
        [
            Segment(id: .photos, title: "Photos", color: .blue, bytes: usage.thumbnails.bytes,
                    count: usage.thumbnails.count, breakdown: usage.thumbnails.byQuality),
            Segment(id: .videos, title: "Videos", color: .green, bytes: usage.posters.bytes,
                    count: usage.posters.count, breakdown: usage.posters.byQuality),
            Segment(id: .remaining, title: "Remaining", color: .secondary.opacity(0.32),
                    bytes: usage.remaining(limit: limit), available: usage.allowance(limit: limit))
        ]
    }

    private var summary: Text {
        if limit == .max {
            Text("\(usage.bytes, format: .byteCount(style: .decimal)) used · \(usage.available, format: .byteCount(style: .decimal)) available")
        } else {
            Text("\(usage.bytes, format: .byteCount(style: .decimal)) of \(limit, format: .byteCount(style: .decimal)) used")
        }
    }

    var body: some View {
        StorageBar<Kind>(title: "Media Cached", summary: summary, parts: segments.map {
            .init(id: $0.id, title: $0.title, color: $0.color, bytes: $0.bytes, detail: $0.detail)
        })
    }
}

struct StorageBar<Kind: Hashable>: View {
    struct Part: Identifiable {
        let id: Kind
        let title: LocalizedStringKey
        let color: Color
        let bytes: Int64
        let detail: Text
    }

    let title: LocalizedStringKey
    let summary: Text
    let parts: [Part]
    var navigate: ((Kind) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Kind?
    @FocusState private var focused: Kind?

    var body: some View {
        let selected = parts.first { $0.id == (hovered ?? focused) }
        let scale = max(1, parts.reduce(0) { $0 + $1.bytes })
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(selected == nil ? 1 : 0)
                .overlay {
                    if let selected {
                        HStack(spacing: 6) {
                            Text(selected.title).fontWeight(.medium)
                            selected.detail
                        }
                        .font(.caption)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule())
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: selected?.id)
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(parts) { part in
                        part.color
                            .frame(width: proxy.size.width * CGFloat(part.bytes) / CGFloat(scale))
                            .onHover { hover(part.id, $0) }
                            .onTapGesture { navigate?(part.id) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: parts.map(\.bytes))
            }
            .frame(height: 14)
            .accessibilityHidden(true)
            StorageBarCaption(size: summary) {
                HStack(spacing: navigate == nil ? 14 : 10) {
                    ForEach(parts) { part in
                        Group {
                            if let navigate {
                                Button { navigate(part.id) } label: { legend(part) }
                                    .buttonStyle(.plain)
                            } else {
                                legend(part).focusable()
                            }
                        }
                        .onHover { hover(part.id, $0) }
                        .focused($focused, equals: part.id)
                        .accessibilityLabel(Text(part.title))
                        .accessibilityValue(part.detail)
                    }
                }
                .font(.caption)
                .foregroundStyle(.primary)
            }
        }
        .padding(.vertical, 3)
    }

    private func legend(_ part: Part) -> some View {
        HStack(spacing: 5) {
            Circle().fill(part.color).frame(width: 8, height: 8)
            Text(part.title)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func hover(_ id: Kind, _ active: Bool) {
        if active { hovered = id }
        else if hovered == id { hovered = nil }
    }
}
