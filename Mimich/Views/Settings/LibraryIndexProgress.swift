import SwiftUI

private extension LibraryIndexSync {
    var statusTitle: LocalizedStringKey {
        switch phase {
        case .idle: "Waiting"
        case .checking where monthCheck != nil: "Checking months…"
        case .checking where detailCheck != nil: "Indexing asset details…"
        case .checking where membershipsCompleted < membershipsTotal: "Checking collection contents…"
        case .checking: "Checking for updates…"
        case .indexing: "Indexing…"
        case .paused: "Paused"
        case .current: "Up to date"
        case .incomplete where detailFailure: "Some asset details need a retry"
        case .incomplete: collectionFailures > 0 || membershipFailures > 0 ? "Some collections need a retry" : "Some months skipped"
        case .failed: "Couldn’t update the index"
        }
    }
}

struct LibraryIndexButton: View {
    let sync: LibraryIndexSync
    @Binding var presented: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openSettings) private var openSettings
    @AppStorage(AccountSettingsTabs.selectionKey) private var settingsTab = "general"

    var body: some View {
        Button { presented.toggle() } label: {
            Group {
                switch sync.indicator {
                case .waiting: Image(systemName: "circle.dashed")
                case .paused: Image(systemName: "pause.circle")
                case .warning: Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                case .complete: Image(systemName: "checkmark.circle").foregroundStyle(.green)
                case .progress:
                    // Keep fractional toolbar transforms away from AppKit's fixed-size progress control.
                    if let fraction = sync.progressFraction {
                        Circle()
                            .stroke(.primary.opacity(0.2), lineWidth: 2)
                            .overlay {
                                Circle()
                                    .trim(from: 0, to: fraction)
                                    .stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                    .animation(reduceMotion ? nil : .linear(duration: 0.12), value: fraction)
                            }
                            .frame(width: 14, height: 14)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .symbolEffect(.rotate, options: .repeating, isActive: !reduceMotion)
                    }
                }
            }
            .id(sync.indicator)
            .transition(.opacity)
            .font(MimichIconSize.toolbar.font)
            .frame(width: MimichChromeMetrics.primaryPillHeight, height: MimichChromeMetrics.primaryPillHeight)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: sync.indicator)
            .contentShape(Circle())
        }
        .buttonStyle(MimichControlStyle(selected: presented))
        .adaptiveGlass(in: Circle(), interactive: true)
        .help("Library Index")
        .accessibilityLabel("Library Index")
        .accessibilityValue(Text(sync.statusTitle))
        .popover(isPresented: $presented) {
            ViewOptionsPanel(title: "Library Index") {
                LibraryIndexSummary(sync: sync)
                Divider()
                HStack {
                    LibraryIndexAction(sync: sync)
                    Spacer(minLength: PopoverMetrics.spacing)
                    Button("Details…") {
                        presented = false
                        settingsTab = SettingsHeading.libraryIndex.rawValue
                        openSettings()
                    }
                    .mimichLabelHover()
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: sync.phase)
        }
    }
}

struct LibraryIndexSettings: View {
    let session: AccountServices
    @State private var clearError: String?
    @State private var detailBytes: Int64?

    var body: some View {
        if let index = session.libraryIndex {
            let sync = index.background
            Section {
                LibraryIndexSummary(sync: sync)
                LabeledContent("Last Synced") {
                    if let date = sync.coverage.lastSync {
                        Text(date, format: .dateTime.year().month().day().hour().minute())
                    } else {
                        Text("Never")
                    }
                }
                LibraryIndexAction(sync: sync)
            } header: {
                SettingsHeading.libraryIndex
            } footer: {
                Text("Mimich automatically shows previously visible photos from this account, even offline. Photos hidden or locked on another device may remain visible until the next sync. Media availability depends on what’s saved on this Mac.")
            }

            Section {
                let saved = sync.coverage
                VStack(alignment: .leading, spacing: 8) {
                    StorageProgressHeader(title: Text("Asset Details"),
                                          fraction: saved.assets > 0 ? min(1, Double(saved.details) / Double(saved.assets)) : nil,
                                          active: sync.active)
                    StorageBarCaption(size: detailBytes.map { Text($0, format: .byteCount(style: .decimal)) } ?? Text("—")) {
                        Text("\(saved.details.formatted()) of \(saved.assets.formatted()) assets with saved details")
                    }
                }
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .task(id: StorageSample(sync.coverage.details, updating: sync.active)) {
                    let bytes = try? await index.store.metadataBytes(.detail, lease: index.lease)
                    if !Task.isCancelled { detailBytes = bytes }
                }
                Button("Clear Cached Details and Places") {
                    Task {
                        clearError = nil
                        do { try await session.clearCachedDetails() }
                        catch { clearError = error.localizedDescription }
                    }
                }
                .mimichLabelHover(destructive: true)
                if let clearError { Text(clearError).foregroundStyle(.secondary) }
            } header: {
                SettingsHeading.metadata
            } footer: {
                Text("The Library Index size includes asset details and cached place names. Clearing them leaves cached photos and videos intact.")
            }
        }
    }
}

// Sample shared database records in batches during sync and once more when it stops.
enum StorageSample: Equatable {
    case updating(Int), saved(Int)

    init(_ count: Int, updating: Bool) {
        self = updating ? .updating(count / 500) : .saved(count)
    }
}

struct StorageBarCaption<Content: View>: View {
    let size: Text
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            content
            Spacer(minLength: 8)
            size.monospacedDigit().fixedSize()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

struct StorageProgressHeader: View {
    let title: Text
    let fraction: Double?
    var count: String?
    var active = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                title
                Spacer()
                if let count {
                    Text(verbatim: count)
                } else if let fraction {
                    Text(fraction, format: .percent.precision(.fractionLength(0)))
                } else if active {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .symbolEffect(.rotate, options: .repeating, isActive: !reduceMotion)
                        .accessibilityHidden(true)
                }
            }
            if let fraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .accessibilityLabel(title)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: fraction)
            }
        }
    }
}

private struct LibraryIndexSummary: View {
    let sync: LibraryIndexSync

    var body: some View {
        let saved = sync.coverage
        let months = sync.phase == .checking ? sync.monthCheck : nil
        VStack(alignment: .leading, spacing: 8) {
            StorageProgressHeader(title: Text(sync.statusTitle), fraction: sync.progressFraction,
                                  count: months.map { "\($0.completed.formatted()) / \($0.total.formatted())" },
                                  active: sync.active)
                .id(sync.phase)
            StorageBarCaption(size: Text(saved.bytes, format: .byteCount(style: .decimal))) {
                if let total = sync.total {
                    Text("\(saved.assets.formatted()) of \(total.formatted()) assets indexed")
                } else {
                    Text("\(saved.assets.formatted()) assets indexed")
                }
            }
            .help("Library Index database size, including asset details and cached place names.")
            if sync.skipped > 0 {
                LabeledContent("Skipped Months", value: sync.skipped.formatted())
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            LibraryIndexCoverageRows(saved: saved)
            if sync.albumsTotal > 0 {
                LabeledContent("Albums", value: "\(sync.albumsIndexed.formatted()) / \(sync.albumsTotal.formatted())")
            }
            if sync.cardsTotal > 0 {
                LabeledContent("Library Collections", value: "\(sync.cardsCompleted.formatted()) / \(sync.cardsTotal.formatted())")
            }
            if sync.membershipsTotal > 0 {
                LabeledContent("Collection Contents", value: "\(sync.membershipsCompleted.formatted()) / \(sync.membershipsTotal.formatted())")
                let pending = sync.membershipsTotal - sync.membershipsCompleted
                if pending > 0 {
                    LabeledContent("Pending Collections", value: pending.formatted())
                }
            }
            if let card = sync.checkingCard {
                LabeledContent("Checking", value: String(localized: card.title))
            }
            if !sync.failedCards.isEmpty {
                LabeledContent("Retry Needed", value: sync.failedCards.map { String(localized: $0.title) }.sorted().formatted())
            }
            LabeledContent("With Location", value: saved.locations.formatted())
            LabeledContent("Stacks", value: saved.stacks.formatted())
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity)
    }
}

struct LibraryIndexCoverageRows: View {
    let saved: LibraryIndexStore.Coverage

    var body: some View {
        Group {
            LabeledContent("Photos", value: (saved.assets - saved.videos).formatted())
                .padding(.top, 4)
            LabeledContent("Videos", value: saved.videos.formatted())
            LabeledContent("Asset Details", value: "\(saved.details.formatted()) / \(saved.assets.formatted())")
            LabeledContent("Months by Date Taken", value: "\(saved.checked.count.formatted()) / \(saved.knownMonths.formatted())")
            LabeledContent("Months by Date Added", value: saved.uploadMonths.formatted())
        }
    }
}

private struct LibraryIndexAction: View {
    let sync: LibraryIndexSync

    var body: some View {
        switch sync.phase {
        case .checking, .indexing: Button("Pause") { sync.pause() }.mimichLabelHover()
        case .paused: Button("Resume") { sync.sync() }.mimichLabelHover()
        case .incomplete, .failed: Button("Retry") { sync.sync() }.mimichLabelHover()
        case .idle: EmptyView()
        case .current:
            HStack {
                Button("Sync Now") { sync.refresh(.manual) }
                    .mimichLabelHover()
                    .help("Check for library changes and fill missing details.")
                Button("Rebuild Index") { sync.sync(recheckAll: true) }
                    .mimichLabelHover()
                    .help("Recheck every month and refresh metadata while keeping the current index and cached media available.")
            }
        }
    }
}
