import SwiftUI

private extension LibraryIndexSync {
    var statusTitle: LocalizedStringKey {
        switch phase {
        case .idle: "Waiting"
        case .checking: "Checking for updates…"
        case .indexing: "Indexing…"
        case .paused: "Paused"
        case .current: "Up to date"
        case .incomplete: collectionFailures > 0 ? "Some collections need a retry" : "Some months skipped"
        case .failed: "Couldn’t update the index"
        }
    }

    var fraction: Double? {
        guard let total, total > 0, phase != .checking else { return nil }
        return min(1, Double(coverage.assets) / Double(total))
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
                    ProgressView(value: sync.fraction)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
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

    var body: some View {
        if let sync = session.libraryIndex?.background {
            Section {
                LibraryIndexSummary(sync: sync)
                LabeledContent("Last Synced") {
                    if let date = sync.coverage.lastSync {
                        Text(date, format: .dateTime.year().month().day().hour().minute())
                    } else {
                        Text("Never")
                    }
                }
                LibraryIndexAction(sync: sync).mimichLabelHover()
                Button("Clear Cached Details and Places") {
                    Task {
                        clearError = nil
                        do { try await session.clearCachedDetails() }
                        catch { clearError = error.localizedDescription }
                    }
                }
                if let clearError { Text(clearError).foregroundStyle(.secondary) }
            } header: {
                SettingsHeading.libraryIndex
            } footer: {
                Text("Mimich automatically shows previously visible photos from this account, even offline. Photos hidden or locked on another device may remain visible until the next sync. Media availability depends on what’s saved on this Mac.")
            }
        }
    }
}

private struct LibraryIndexSummary: View {
    let sync: LibraryIndexSync
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let saved = sync.coverage
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(sync.statusTitle)
                Spacer()
                if let fraction = sync.fraction {
                    Text(fraction, format: .percent.precision(.fractionLength(0)))
                }
            }
            if sync.active || sync.fraction != nil {
                ProgressView(value: sync.fraction)
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Library indexing progress")
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: sync.fraction)
            }
            Group {
                if let total = sync.total {
                    Text("\(saved.assets.formatted()) of \(total.formatted()) assets indexed")
                } else {
                    Text("\(saved.assets.formatted()) assets indexed")
                }
                if sync.skipped > 0 {
                    LabeledContent("Skipped Months", value: sync.skipped.formatted())
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            LibraryIndexCoverageRows(saved: saved)
            if sync.albumsTotal > 0 {
                LabeledContent("Albums", value: "\(sync.albumsIndexed.formatted()) / \(sync.albumsTotal.formatted())")
            }
            if sync.cardsTotal > 0 {
                LabeledContent("Library Collections", value: "\(sync.cardsCompleted.formatted()) / \(sync.cardsTotal.formatted())")
            }
            if let card = sync.checkingCard {
                LabeledContent("Checking", value: String(localized: card.title))
            }
            if !sync.failedCards.isEmpty {
                LabeledContent("Retry Needed", value: sync.failedCards.map { String(localized: $0.title) }.sorted().formatted())
            }
            LabeledContent("With Location", value: saved.locations.formatted())
            LabeledContent("Stacks", value: saved.stacks.formatted())
            LabeledContent("Database", value: ImmichByteCount.format(saved.bytes))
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
            LabeledContent("Months by Date Taken", value: "\(saved.checked.count.formatted()) / \(saved.knownMonths.formatted())")
            LabeledContent("Months by Date Added", value: saved.uploadMonths.formatted())
        }
    }
}

private struct LibraryIndexAction: View {
    let sync: LibraryIndexSync

    var body: some View {
        switch sync.phase {
        case .checking, .indexing: Button("Pause") { sync.pause() }
        case .paused: Button("Resume") { sync.sync() }
        case .incomplete, .failed: Button("Retry") { sync.sync() }
        case .idle: EmptyView()
        case .current: Button("Check All Months") { sync.sync(recheckAll: true) }
        }
    }
}
