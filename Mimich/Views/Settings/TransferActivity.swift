import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

private enum TransferLayout {
    static let gap: CGFloat = 12
    static let iconWidth: CGFloat = 16
    static let trailingInset = gap + iconWidth
}

// LazyVStack reuses a row across sibling ForEach blocks if their IDs match.
private enum TransferRowID<ID: Hashable>: Hashable {
    case active(ID), waiting(ID)
}

private extension Identifiable {
    var activeTransferID: TransferRowID<ID> { .active(id) }
    var waitingTransferID: TransferRowID<ID> { .waiting(id) }
}

/// A single stack lets Activity and Import Progress each own one scroll view.
struct TransferActivity<Item: Identifiable, Row: View, HistoryActions: View>: View {
    let active: [Item]
    let waiting: [Item]
    let history: [Item]
    let status: LocalizedStringKey
    let channel: ActivityTab
    let paused: Bool
    let togglePause: () -> Void
    let clearQueue: () -> Void
    let cancelAll: () -> Void
    let removeHistory: (Item.ID) -> Void
    @ViewBuilder let row: (Item, Bool) -> Row
    @ViewBuilder let historyActions: () -> HistoryActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredID: Item.ID?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            if !active.isEmpty || paused {
                header(status, count: active.isEmpty ? waiting.count : active.count, separated: false) {
                    if active.isEmpty {
                        Button("Clear Queue", action: clearQueue).buttonStyle(.borderless)
                    }
                    Button(action: togglePause) {
                        Image(systemName: paused ? "play.fill" : "pause.fill")
                            .frame(width: TransferLayout.iconWidth, height: 22)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(pauseHelp)
                    .help(pauseHelp)
                }
                ForEach(active, id: \.activeTransferID) { row($0, true) }
            }
            if !waiting.isEmpty && (!paused || !active.isEmpty) {
                header("Up Next", count: waiting.count, separated: !active.isEmpty, hasMenu: !active.isEmpty) {
                    Button("Clear Queue", action: clearQueue).buttonStyle(.borderless)
                        .help("Cancel waiting files and keep active transfers running.")
                    if !active.isEmpty {
                        Menu {
                            Button("Cancel All", role: .destructive, action: cancelAll)
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .frame(width: TransferLayout.iconWidth)
                            .accessibilityLabel("More transfer actions")
                    }
                }
            }
            ForEach(waiting, id: \.waitingTransferID) { row($0, false) }
            if !history.isEmpty {
                header("History", count: history.count, separated: !active.isEmpty || !waiting.isEmpty,
                       actions: historyActions)
                ForEach(history) { item in
                    row(item, false)
                        .contentShape(Rectangle())
                        .overlay(alignment: .topLeading) {
                            if hoveredID == item.id {
                                Button { removeHistory(item.id) } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.75))
                                        .font(.system(size: 16)).frame(width: 22, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove from History")
                                .help("Remove from History")
                                .transition(.opacity)
                            }
                        }
                        .onHover { inside in
                            if inside { hoveredID = item.id }
                            else if hoveredID == item.id { hoveredID = nil }
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: hoveredID == item.id)
                        .contextMenu {
                            Button("Remove from History", systemImage: "xmark.circle") { removeHistory(item.id) }
                        }
                        .accessibilityAction(named: "Remove from History") { removeHistory(item.id) }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: active.first?.id)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: history.count)
    }

    private var pauseHelp: LocalizedStringKey {
        if channel == .uploads { return paused ? "Resume uploads" : "Pause after active uploads finish" }
        return paused ? "Resume downloads. Files without saved progress start over."
            : "Pause downloads. ZIP parts and files without range support start over."
    }

    private func header<Actions: View>(_ title: LocalizedStringKey, count: Int, separated: Bool, hasMenu: Bool = false,
                                       @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 0) {
            if separated { Divider().frame(height: 12, alignment: .top).padding(.top, 8) }
            HStack(spacing: 6) {
                Text(title).font(.headline)
                Text(count, format: .number).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                HStack(spacing: TransferLayout.gap) { actions() }
                    .buttonStyle(.borderless)
                    .padding(.trailing, hasMenu ? 0 : TransferLayout.trailingInset)
            }
            .controlSize(.small)
            .frame(minHeight: 22)
        }
    }
}

struct TransferProgress {
    let channel: ActivityTab
    let bytes: Int64
    let total: Int64
    var quality: String?
    var destination: String?
    var downloadRate: TransferRate?
    var paused = false
    var fraction: Double? { total > 0 ? min(1, max(0, Double(bytes) / Double(total))) : nil }
}

struct TransferRow<Detail: View, Actions: View>: View {
    let name: String
    let progress: TransferProgress?
    let finishedAt: Date?
    let error: String?
    var localFile: URL?
    var pipeline: ImagePipeline?
    var assetID: String?
    var retryTitle: LocalizedStringKey = "Retry"
    var retry: (() -> Void)?
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let actions: () -> Actions
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rate = TransferRate()

    var body: some View {
        HStack(alignment: .center, spacing: TransferLayout.gap) {
            artwork
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle).help(name)
                    if let destination = progress?.destination {
                        Text(destination).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).layoutPriority(-1).help(destination)
                    }
                    if let fraction = progress?.fraction {
                        Spacer(minLength: 0)
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(.callout.weight(.semibold)).monospacedDigit().fixedSize()
                    }
                }
                if let progress { meter(progress) }
                else { detail().font(.caption).foregroundStyle(.secondary) }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .center, spacing: TransferLayout.gap) {
                if let finishedAt {
                    Text(finishedAt, format: Calendar.current.isDateInToday(finishedAt)
                         ? .dateTime.hour().minute() : .dateTime.month().day())
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .help(finishedAt.formatted()).fixedSize()
                }
                if let retry { Button(retryTitle, action: retry).buttonStyle(.borderless) }
                actions().frame(width: TransferLayout.iconWidth)
            }
            .controlSize(.small)
            .fixedSize()
        }
        .frame(minHeight: progress == nil ? 44 : 64)
    }

    private var artwork: some View {
        let ext = (name as NSString).pathExtension
        let movie = UTType(filenameExtension: ext)?.conforms(to: .movie) == true
        let symbol = movie ? "film" : (ext.lowercased() == "pvt" ? "livephoto" : "photo")
        return Group {
            if let pipeline, let assetID {
                RemoteThumbnail(pipeline: pipeline, assetID: assetID, placeholderSystemImage: symbol)
            } else if let localFile {
                UploadThumbnail(url: localFile, symbol: symbol)
            } else if ext.lowercased() == "zip" {
                Rectangle().fill(.quaternary).overlay {
                    Image(systemName: "doc.zipper").font(.title2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 56, height: progress == nil ? 44 : 56)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .bottomTrailing) {
            if movie {
                Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(.white)
                    .shadow(radius: 2).padding(4)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func meter(_ value: TransferProgress) -> some View {
        let tint = value.channel.color(in: scheme)
        Group {
            if let fraction = value.fraction {
                GeometryReader { bounds in
                    Capsule().fill(.quaternary).overlay(alignment: .leading) {
                        Capsule().fill(tint).frame(width: bounds.size.width * fraction)
                            .animation(reduceMotion ? nil : .linear(duration: 0.1), value: fraction)
                    }
                }
                .accessibilityRepresentation { ProgressView(value: fraction) }
            } else if value.paused {
                Capsule().fill(.quaternary)
            } else {
                ProgressView().progressViewStyle(.linear).tint(tint)
            }
        }
        .frame(height: 5).padding(.vertical, 4)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                byteCount(value)
                Spacer(minLength: 0)
                speed(value)
            }
            VStack(alignment: .leading, spacing: 2) {
                byteCount(value)
                speed(value)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .lineLimit(1).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        .onChange(of: value.bytes, initial: true) {
            if let downloadRate = value.downloadRate { rate = downloadRate }
            else { rate.record(value.bytes) }
        }
        .onChange(of: value.paused) { rate = value.downloadRate ?? TransferRate() }
        .task(id: value.paused ? nil : rate.time) {
            guard !value.paused, let time = rate.time else { return }
            do { try await ContinuousClock().sleep(until: time + .seconds(5)) } catch { return }
            rate = TransferRate()
        }
    }

    private func byteCount(_ value: TransferProgress) -> some View {
        HStack(spacing: 4) {
            if let quality = value.quality { Text(quality); Text("·") }
            if value.total > 0 {
                Text("\(value.bytes, format: .byteCount(style: .decimal)) of \(value.total, format: .byteCount(style: .decimal))")
            } else if value.bytes > 0 {
                Text(value.bytes, format: .byteCount(style: .decimal))
            } else { Text(value.paused ? "Paused" : "Preparing…") }
        }
    }

    @ViewBuilder private func speed(_ value: TransferProgress) -> some View {
        if let speed = rate.perSecond, value.total <= 0 || value.bytes < value.total {
            HStack(spacing: 4) {
                Text("\(Int64(max(1, speed.rounded())), format: .byteCount(style: .decimal))/s")
                if value.total > 0 {
                    let remaining = Duration.seconds(max(1, (Double(value.total - value.bytes) / speed).rounded()))
                    Text("·")
                    Text("\(remaining, format: .units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2)) left")
                }
            }
        }
    }
}

private struct UploadThumbnail: View {
    let url: URL
    let symbol: String
    @State private var image: CGImage?

    var body: some View {
        TimelineTilePlaceholder().overlay {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            else { Image(systemName: symbol).foregroundStyle(.secondary) }
        }
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 112, height: 112),
                                                       scale: 1, representationTypes: .thumbnail)
            let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            if !Task.isCancelled { image = result?.cgImage }
        }
    }
}
