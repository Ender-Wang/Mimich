import SwiftUI

struct ManagedMediaSettings: View {
    let cache: ManagedMediaSync
    @State private var confirmClear = false
    @State private var custom = ""
    @State private var editingLimit = false
    private let presets = [1, 5, 10, 20, 50, 100]

    private var status: LocalizedStringKey {
        switch cache.phase {
        case .off: "Off"
        case .checking: "Checking…"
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
        let budget = cache.limitGB == 0 ? Int64.max : Int64(cache.limitGB) * MediaBudget.gb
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
            LabeledContent("Status") { Text(status) }
            LabeledContent("Photo Thumbnails") { Text("\(usage.photos) of \(usage.eligiblePhotos)") }
            LabeledContent("Video Posters") { Text("\(usage.videos) of \(usage.eligibleVideos)") }
            LabeledContent("Media Cached") { space(usage.bytes) }
            LabeledContent("Free Disk Space") { space(usage.free) }
            LabeledContent("Available for Caching") { space(max(0, min(budget - usage.bytes, usage.available))) }
            if let date = cache.lastSync {
                LabeledContent("Last Complete Sync") { Text(date, format: .dateTime.month().day().hour().minute()) }
            }
            HStack {
                if cache.enabled {
                    Button(cache.paused ? "Resume" : "Pause") { cache.setPaused(!cache.paused) }
                    Button("Sync Now") { cache.sync() }
                        .disabled(cache.paused || cache.phase == .checking || cache.phase == .caching)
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
        .alert("Clear Media Cache?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { Task { await cache.clear() } }
        } message: {
            Text("Turn off Keep Offline and remove this account’s managed thumbnails and video posters from this Mac. Your library index, other downloads and server files will stay intact.")
        }
    }
}
