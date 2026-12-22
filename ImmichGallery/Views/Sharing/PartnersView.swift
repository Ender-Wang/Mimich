import SwiftUI

/// A partner can stop sharing while the window is on a different tab.
/// Check access before mounting a previously cached grid.
struct PartnerTimeline: View {
    @Environment(LibrarySession.self) private var session
    let id: String
    @State private var partner: SharingPartner?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let partner {
                AssetGridContainer(source: .partner(id), title: partner.name)
            } else if let error {
                CatalogLoadFailure(title: "Partner Library", message: error) { retry += 1 }
            } else {
                ProgressView()
            }
        }
        .task(id: retry) {
            error = nil
            do {
                let current = try await session.client.sharingPartners(direction: "shared-with")
                guard !Task.isCancelled else { return }
                session.sharing.receivedPartners = current
                guard let match = current.first(where: { $0.id == id }) else {
                    session.discardGrid(.partner(id))
                    error = String(localized: "This library is no longer shared with you.")
                    return
                }
                partner = match
            } catch {
                guard !Task.isCancelled else { return }
                session.handle(error)
                self.error = error.localizedDescription
            }
        }
    }
}

struct PartnersView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @State private var users: [User] = []
    @State private var selectedUserID: String?
    @State private var loaded = false
    @State private var loadingUsers = false
    @State private var picking = false
    @State private var removing: SharingPartner?

    private var sharing: SharingModel { session.sharing }
    private var canAddPartner: Bool { sharing.partnersAvailable && !sharing.busy && !loadingUsers }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                pageHeader
                if loaded && !sharing.partnersAvailable {
                    ContentUnavailableView("Partner Sharing Unavailable", systemImage: "person.2",
                                           description: Text("This server doesn’t offer partner sharing."))
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else if !loaded && sharing.receivedPartners.isEmpty && sharing.outgoingPartners.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                        .accessibilityLabel("Loading partners")
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) { sharingPanels }
                        VStack(alignment: .leading, spacing: 16) { sharingPanels }
                    }
                }
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, MimmichChromeMetrics.catalogTopInset)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .suppressHoverWhileScrolling()
        .rememberPosition(session.browsing.partners, ids: sharing.receivedPartners.map { "in." + $0.id }
                          + sharing.outgoingPartners.map { "out." + $0.id })
        .catalogPageTitle(String(localized: "Partner Sharing"))
        .navigationTitle("Partner Sharing")
        .mimmichPageToolbar {
            MimmichToolbarButtonGroup {
                Button(action: choosePartner) {
                    MimmichToolbarIcon(title: "Add Partner…", symbol: "person.badge.plus")
                }
                .disabled(!canAddPartner)
            }
        }
        .sheet(isPresented: $picking) { partnerPicker }
        .confirmationDialog("Stop sharing your library?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove Partner", role: .destructive) {
                if let partner = removing { remove(partner) }
            }
        }
        .sharingError()
        .task {
            await sharing.reload()
            if !Task.isCancelled { loaded = true }
        }
    }

    private var pageHeader: some View {
        HStack(spacing: 14) {
            Image(systemName: "person.2.badge.plus")
                .font(.title2.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 54, height: 54)
                .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 16))
                .accessibilityHidden(true)
            Text("Partner sharing gives another user access to your library and its metadata, including locations. Sharing is one-way.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 540, alignment: .leading)
        }
    }

    @ViewBuilder private var sharingPanels: some View {
        PartnerSharingPanel("Shared with Me", symbol: "arrow.down.to.line") {
            if sharing.receivedPartners.isEmpty {
                Text("No partners are sharing with you.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sharing.receivedPartners) { partner in receivedRow(partner).browseItem("in." + partner.id) }
            }
        }
        PartnerSharingPanel("Sharing My Library With", symbol: "arrow.up.to.line") {
            if sharing.outgoingPartners.isEmpty {
                Text("You aren't sharing your library with anyone.")
                    .foregroundStyle(.secondary)
                Button(action: choosePartner) {
                    Label("Add Partner…", systemImage: "person.badge.plus")
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .contentShape(Capsule())
                }
                .buttonStyle(MimmichControlStyle())
                .adaptiveGlass(in: Capsule(), interactive: true)
                .disabled(!canAddPartner)
            } else {
                ForEach(sharing.outgoingPartners) { partner in outgoingRow(partner).browseItem("out." + partner.id) }
            }
        }
    }

    private func receivedRow(_ partner: SharingPartner) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { navigation.openPage(.partner(partner.id)) } label: {
                HStack(spacing: 10) {
                    PartnerIdentity(name: partner.name, email: partner.email)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(MimmichControlStyle(row: true))
            .help("Open Partner Library")
            Divider()
            HStack {
                Text("Show in timeline").accessibilityHidden(true)
                Spacer(minLength: 8)
                Toggle("Show in timeline", isOn: Binding(get: {
                    sharing.receivedPartners.first { $0.id == partner.id }?.inTimeline ?? false
                }, set: { value in
                    Task {
                        if await sharing.perform({ try await session.client.updateSharingPartner(partner.id, inTimeline: value) }) {
                            session.invalidateGrids()
                        }
                    }
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .mimmichRowHover()
                .disabled(sharing.busy)
            }
        }
        .padding(10)
        .background(.primary.opacity(0.045), in: .rect(cornerRadius: 12))
    }

    private func outgoingRow(_ partner: SharingPartner) -> some View {
        HStack(spacing: 10) {
            PartnerIdentity(name: partner.name, email: partner.email)
            Spacer(minLength: 6)
            Button("Remove…", role: .destructive) { removing = partner }
                .buttonStyle(.borderless)
                .mimmichLabelHover(destructive: true)
                .disabled(sharing.busy)
        }
        .padding(10)
        .background(.primary.opacity(0.045), in: .rect(cornerRadius: 12))
    }

    private var partnerPicker: some View {
        let eligible = users.filter { user in user.id != session.user?.id && !sharing.outgoingPartners.contains { $0.id == user.id } }
        let selection = eligible.first { $0.id == selectedUserID }
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Share Your Library").font(.title2.bold())
                Text("The selected user will be able to view and download your photos and their metadata, including locations.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if eligible.isEmpty {
                ContentUnavailableView("No Eligible Partners", systemImage: "person.crop.circle.badge.plus")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selectedUserID) {
                    ForEach(eligible) { user in
                        PartnerIdentity(name: user.name, email: user.email, avatarColor: user.avatarColor)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .mimmichRowHover(selected: selectedUserID == user.id)
                            .tag(user.id)
                    }
                }
                .listStyle(.inset)
                .suppressHoverWhileScrolling()
                .scrollContentBackground(.hidden)
                .background(.primary.opacity(0.045), in: .rect(cornerRadius: 12))
                .accessibilityLabel("Eligible partners")
                .disabled(sharing.busy)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { picking = false }
                    .keyboardShortcut(.cancelAction)
                Button("Share Library") {
                    guard let selection else { return }
                    Task {
                        if await sharing.perform({ try await session.client.addSharingPartner(selection.id) }) { picking = false }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil || sharing.busy)
            }
        }
        .padding(24)
        .frame(width: 440, height: 380)
        .sharingError()
    }

    private func choosePartner() {
        guard canAddPartner else { return }
        loadingUsers = true
        Task {
            defer { loadingUsers = false }
            do {
                users = try await session.client.sharingUsers()
                selectedUserID = nil
                picking = true
            } catch { sharing.error = error.localizedDescription }
        }
    }

    private func remove(_ partner: SharingPartner) {
        Task {
            if await sharing.perform({ try await session.client.removeSharingPartner(partner.id) }) { session.invalidateGrids() }
        }
    }
}

private struct PartnerSharingPanel<Content: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    let content: Content

    init(_ title: LocalizedStringKey, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        VStack(alignment: .leading, spacing: 15) {
            Label(title, systemImage: symbol)
                .labelStyle(MimmichIconLabelStyle(size: .compact))
                .font(.headline)
                .frame(minHeight: 22, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) { content }
                .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        }
        .padding(18)
        .frame(minWidth: 300, maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.035), in: shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false) }
    }
}

private struct PartnerIdentity: View {
    let name: String
    let email: String
    var avatarColor: String? = nil

    var body: some View {
        HStack(spacing: 9) {
            UserInitials(name: name, email: email, avatarColor: avatarColor, size: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name.isEmpty ? email : name).font(.subheadline.weight(.semibold))
                if !name.isEmpty { Text(email).font(.caption).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
        }
    }
}
