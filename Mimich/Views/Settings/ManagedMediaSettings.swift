import SwiftUI

struct ManagedMediaSettings: View {
    let cache: ManagedMediaSync
    @State private var confirmClear = false
    @State private var confirmRebuild = false
    @State private var custom = ""
    @State private var editingLimit = false
    private let presets = [1, 5, 10, 20, 50, 100]

    private var status: LocalizedStringKey {
        switch cache.phase {
        case .off: "Off"
        case .checking: "Checking…"
        case .rebuilding: "Checking cached files…"
        case .caching: "Caching thumbnails and posters…"
        case .paused: "Paused"
        case .waiting: "Waiting for Connection"
        case .metered: "Waiting for an Unmetered Network"
        case .lowSpace: "Low Disk Space"
        case .limited: "Storage Limit Reached"
        case .incomplete: "Waiting for Library Index"
        case .current: "Up to Date"
        case .failed: "Incomplete"
        case .clearing: "Clearing…"
        }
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
            Picker("Storage Limit", selection: selection) {
                ForEach(presets, id: \.self) { value in Text("\(value) GB").tag(value) }
                Text("Custom…").tag(-1)
                Text("No Limit").tag(0)
            }
            .mimichPickerHover()
            if selection.wrappedValue == -1 {
                LabeledContent("Custom Limit") {
                    Button("\(cache.limitGB) GB…") { selection.wrappedValue = -1 }
                }
            }
            LabeledContent("Status") {
                if cache.phase == .rebuilding, let shard = cache.rebuildShard {
                    ProgressView(value: Double(shard), total: 256).frame(width: 90)
                        .accessibilityLabel("Checking cached files…")
                }
                Text(status)
            }
            LabeledContent("Photo Thumbnails") { Text("\(usage.photos) of \(usage.eligiblePhotos)") }
            LabeledContent("Video Posters") { Text("\(usage.videos) of \(usage.eligibleVideos)") }
            MediaStorageBar(usage: usage, limit: budget)
            LabeledContent("Free Disk Space") { space(usage.free) }
            LabeledContent("Available for Caching") { space(usage.allowance(limit: budget)) }
            MediaEstimate(title: "Per 1,000 Photo Thumbnails", sample: usage.thumbnails, eligible: usage.eligiblePhotos)
            MediaEstimate(title: "Per 1,000 Video Posters", sample: usage.posters, eligible: usage.eligibleVideos)
            if let date = cache.lastSync {
                LabeledContent("Last Complete Sync") { Text(date, format: .dateTime.month().day().hour().minute()) }
            }
            HStack {
                if cache.enabled {
                    Button(cache.paused ? "Resume" : "Pause") { cache.setPaused(!cache.paused) }
                    Button("Sync Now") { cache.sync() }
                        .disabled(cache.paused || cache.busy)
                    Button("Rebuild…") { confirmRebuild = true }
                        .disabled(!cache.canRebuild)
                }
                #if DEBUG
                if ThumbnailSourceTrace.enabled {
                    Button("Copy Cache Diagnostics") {
                        let report = cache.diagnosticSummary + "\n" + ThumbnailSourceTrace.summary
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report, forType: .string)
                    }
                }
                #endif
                Spacer()
                Button("Clear Media Cache…") { confirmClear = true }
            }
        } header: {
            Text("Media Cache")
        } footer: {
            Text("Save photo thumbnails and video posters, newest first. Mimich leaves 20 GB free and waits on metered networks. Turning Keep Offline off retains saved images. Posters do not include video playback.")
        }
        .disabled(cache.phase == .clearing)
        .task { await cache.refreshUsage() }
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
            Button("Rebuild") { cache.rebuild() }
        } message: {
            Text("Check this account’s thumbnails and video posters and download missing or damaged files within the storage limit. Usable copies and Offline Photos will stay available.")
        }
        .alert("Clear Media Cache?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { Task { await cache.clear() } }
        } message: {
            Text("Turn off Keep Offline and remove this account’s managed thumbnails and video posters from this Mac. Your library index, other downloads and server files will stay intact.")
        }
    }
}

private struct MediaEstimate: View {
    let title: LocalizedStringKey
    let sample: MediaUsage.Breakdown
    let eligible: Int

    var body: some View {
        LabeledContent {
            if let bytes = sample.estimate(for: 1000) {
                Text(bytes, format: .byteCount(style: .decimal))
            } else {
                Text("Estimating…")
            }
        } label: {
            Text(title)
            if sample.current > 0 {
                HStack(spacing: 4) {
                    if sample.current < 1000 {
                        Text("Preliminary · \(sample.current.formatted()) sampled")
                    } else {
                        Text("\(sample.current.formatted()) sampled")
                    }
                    if eligible > sample.current, let missing = sample.estimate(for: eligible - sample.current) {
                        Text("· \(missing, format: .byteCount(style: .decimal)) remaining")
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Kind?
    @FocusState private var focused: Kind?

    private enum Kind: Hashable { case photos, videos, pending, remaining }

    private struct Segment: Identifiable {
        let id: Kind
        let title: LocalizedStringKey
        let color: Color
        let bytes: Int64
        var count: Int?

        var detail: Text {
            if let count {
                Text("\(bytes, format: .byteCount(style: .decimal, includesActualByteCount: true)) · \(Text("\(count) items"))")
            } else {
                Text(bytes, format: .byteCount(style: .decimal, includesActualByteCount: true))
            }
        }
    }

    private var segments: [Segment] {
        var parts = [
            Segment(id: .photos, title: "Photos", color: .blue, bytes: usage.thumbnails.bytes, count: usage.thumbnails.count),
            Segment(id: .videos, title: "Videos", color: .green, bytes: usage.posters.bytes, count: usage.posters.count)
        ]
        if usage.unclassifiedBytes > 0 {
            parts.append(Segment(id: .pending, title: "Pending Index", color: .secondary, bytes: usage.unclassifiedBytes))
        }
        parts.append(Segment(id: .remaining, title: "Remaining", color: .secondary.opacity(0.32),
                             bytes: usage.remaining(limit: limit)))
        return parts
    }

    private var summary: Text {
        if limit == .max {
            Text("\(usage.bytes, format: .byteCount(style: .decimal)) used · \(usage.available, format: .byteCount(style: .decimal)) available")
        } else {
            Text("\(usage.bytes, format: .byteCount(style: .decimal)) of \(limit, format: .byteCount(style: .decimal)) used")
        }
    }

    var body: some View {
        let parts = segments
        let selected = parts.first { $0.id == (hovered ?? focused) }
        let scale = max(1, usage.bytes + usage.remaining(limit: limit))
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Media Cached")
                Spacer()
                summary.foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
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
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: parts.map(\.bytes))
            }
            .frame(height: 14)
            .accessibilityHidden(true)
            HStack(spacing: 14) {
                ForEach(parts) { part in
                    HStack(spacing: 5) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text(part.title)
                    }
                    .contentShape(Rectangle())
                    .onHover { hover(part.id, $0) }
                    .focusable()
                    .focused($focused, equals: part.id)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(part.title))
                    .accessibilityValue(part.detail)
                }
            }
            .font(.caption)
        }
        .padding(.vertical, 3)
    }

    private func hover(_ id: Kind, _ active: Bool) {
        if active { hovered = id }
        else if hovered == id { hovered = nil }
    }
}
