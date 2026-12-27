import SwiftUI

/// The two trailing buttons occupy the same slots throughout verification and reconnect.
struct CatalogToolbarActions: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let launch: AppModel.CatalogLaunch
    @State private var savedOnly = false
    @State private var showingIndex = false
    @State private var showingAccount = false

    private var connecting: Bool {
        if case .launching = app.phase { return true }
        return false
    }

    var body: some View {
        let height = MimichChromeMetrics.primaryPillHeight
        let account = app.entries.first { $0.id == app.currentAccountID }
        HStack(spacing: MimichChromeMetrics.pillClusterInset) {
            Button { showingIndex.toggle() } label: {
                Group {
                    if connecting { ProgressView().controlSize(.small) }
                    else { Image(systemName: "wifi.slash").mimichIcon(.toolbar) }
                }
                .transition(.opacity)
                .frame(width: height, height: height)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: connecting)
                .contentShape(Circle())
            }
            .buttonStyle(MimichControlStyle(selected: showingIndex))
            .adaptiveGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Library Index")
            .accessibilityValue(connecting ? Text("Connecting…") : Text("Offline"))
            .help("Library Index")
            .popover(isPresented: $showingIndex) {
                ViewOptionsPanel(title: "Library Index") {
                    if connecting { Text("Connecting…") }
                    else { Label("Offline", systemImage: "wifi.slash") }
                    if !connecting {
                        Button("Reconnect") { Task { await app.retryOfflineValidation() } }
                    }
                    LibraryIndexCoverageRows(saved: launch.coverage)
                    if let synced = launch.coverage.lastSync {
                        Text("Synced \(synced, format: .dateTime.month().day().hour().minute())")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            Button { showingAccount.toggle() } label: {
                UserInitials(name: account?.name ?? "", email: account?.email ?? "", avatarColor: nil,
                             size: MimichChromeMetrics.primaryControlHeight)
                    .frame(width: height, height: height)
                    .contentShape(Circle())
            }
            .buttonStyle(MimichControlStyle(selected: showingAccount))
            .adaptiveGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Account")
            .help("Account")
            .popover(isPresented: $showingAccount) {
                ViewOptionsPanel(title: "Account") {
                    if let account {
                        Text(account.name)
                        Text(account.email).foregroundStyle(.secondary)
                    }
                    if !launch.snapshotOnly, app.offlineLaunch != nil {
                        Button("Saved Media") { showingAccount = false; savedOnly = true }
                    }
                }
            }
        }
        .sheet(isPresented: $savedOnly) {
            if let saved = app.offlineLaunch {
                SavedMediaView(launch: launch, saved: saved)
                    .frame(minWidth: 760, minHeight: 480)
                    .toolbar { Button("Done") { savedOnly = false } }
            }
        }
    }
}
