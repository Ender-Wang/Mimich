import SwiftUI

struct PlaceNameAction: View {
    let model: AssetGridModel
    let ids: [String]

    var body: some View {
        if let session = model.session, let sync = session.services.placeSync, sync.available,
           model.source != .locked, model.source != .trash, !model.source.isPartner {
            Button("Adjust Place Name…", systemImage: "mappin.and.ellipse") {
                let ordered = ids.count > 1 ? model.orderedSelection : ids
                session.metadata.present(.placeName, ids: Set(ordered) == Set(ids) ? ordered : ids)
            }
            .disabled(!sync.canAdjust(ids) || session.metadata.busy || !session.services.hiddenAssetIDs.isDisjoint(with: ids)
                      || (!sync.offline && !model.canMutate(ids)))
        }
    }
}

struct PlaceNameEditor: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let ids: [String]
    let sync: PlaceSync

    private enum Choice: Equatable {
        case automatic
        case place(PlaceCandidate)
    }

    @State private var selection: PlaceSelection?
    @State private var choice: Choice?
    @State private var candidates: [PlaceCandidate] = []
    @State private var text = ""
    @State private var query = ""
    @State private var attempt = 0
    @State private var loading = true
    @State private var lookupFailed = false
    @State private var saveFailed = false
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Adjust Place Name").font(.title2.bold())
            if !session.services.hiddenAssetIDs.isDisjoint(with: ids) {
                Text("This selection is no longer available.")
            } else if let selection {
                summary(selection)
                if selection.correctedCount > 0 {
                    row("Reset to Automatic", detail: selection.automatic, value: .automatic)
                }
                if !sync.offline {
                    HStack {
                        TextField("Search for a place", text: $text)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(search)
                            .onChange(of: text) {
                                choice = nil
                                if text.isEmpty && !query.isEmpty { search() }
                            }
                        Button("Search", action: search)
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    results
                } else {
                    Text("Reconnect to find other places. You can still reset the name on this Mac.")
                        .foregroundStyle(.secondary)
                }
                if saveFailed {
                    Text("Couldn’t save the selection. Reopen the picker to check the current locations.")
                        .foregroundStyle(.red)
                }
            } else if !loading {
                Text("Select indexed photos or videos with GPS coordinates.")
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    guard let selection, let choice else { return }
                    save(choice, selection: selection)
                } label: {
                    if ids.count > 1 { Text("Apply to \(ids.count) Items") } else { Text("Apply") }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(choice == nil || saveFailed || !session.services.hiddenAssetIDs.isDisjoint(with: ids))
            }
        }
        .frame(width: 440, alignment: .leading)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: loading)
        .task(id: attempt) { await load() }
    }

    @ViewBuilder private func summary(_ selection: PlaceSelection) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if ids.count == 1, let id = ids.first, let current = sync.location(id) {
                LabeledContent("Current name", value: current.title)
            } else if ids.count > 1 {
                Text("\(ids.count) selected items").font(.headline)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 4) {
                        ForEach(ids, id: \.self) { id in
                            RemoteThumbnail(pipeline: session.pipeline, assetID: id)
                                .frame(width: 48, height: 48)
                                .clipShape(.rect(cornerRadius: 5))
                        }
                    }
                }
                .frame(height: 54)
                if !sync.offline {
                    let radius = distance(selection.radius)
                    Text("Suggestions are near the center of the selection. The farthest item is \(radius) away.")
                        .foregroundStyle(selection.radius > 500 ? Color.orange : .secondary)
                }
                if selection.correctedCount == 1 { Text("One item already has a custom name.") }
                else if selection.correctedCount > 1 { Text("\(selection.correctedCount) items already have a custom name.") }
            }
            Text("Only the name on this Mac changes. GPS coordinates stay the same.")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var results: some View {
        Group {
            if loading {
                ProgressView("Finding places…").controlSize(.small)
            } else if lookupFailed {
                VStack {
                    Text("Couldn’t reach your Photon server.")
                    Button("Try Again", action: search)
                }
            } else if candidates.isEmpty {
                Text("No places found. Try a different name.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(candidates) { candidate in
                            row(candidate.location.title, detail: candidate.location.address,
                                value: .place(candidate), meters: candidate.distance)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 260, maxHeight: 260)
        .transition(.opacity)
    }

    private func row(_ title: String, detail: String?, value: Choice, meters: Double? = nil) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { choice = value }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: choice == value ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(choice == value ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium).lineLimit(1)
                    if let detail, detail != title {
                        let prefix = title + " · "
                        Text(detail.hasPrefix(prefix) ? String(detail.dropFirst(prefix.count)) : detail)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if let meters { Text(distance(meters)).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(8)
            .background(Color.accentColor.opacity(choice == value ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(detail ?? title)
        .accessibilityAddTraits(choice == value ? .isSelected : [])
    }

    private func distance(_ meters: Double) -> String {
        Measurement(value: meters, unit: UnitLength.meters).formatted(.measurement(width: .abbreviated, usage: .road))
    }

    private func search() {
        query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        choice = nil
        attempt += 1
    }

    private func load() async {
        if selection == nil { selection = sync.selection(ids) }
        guard let selection, !sync.offline, session.services.hiddenAssetIDs.isDisjoint(with: ids) else {
            loading = false
            return
        }
        loading = true
        lookupFailed = false
        do {
            let matches = try await sync.candidates(for: selection, search: query)
            guard !Task.isCancelled else { return }
            candidates = matches
        } catch {
            guard !Task.isCancelled else { return }
            lookupFailed = true
        }
        loading = false
    }

    private func save(_ choice: Choice, selection: PlaceSelection) {
        saving = true
        Task {
            defer { saving = false }
            do {
                guard session.services.hiddenAssetIDs.isDisjoint(with: ids) else { throw CancellationError() }
                switch choice {
                case .automatic: try await sync.apply(nil, to: selection)
                case .place(let candidate): try await sync.apply(candidate.location, to: selection)
                }
                dismiss()
            } catch { saveFailed = true }
        }
    }
}
