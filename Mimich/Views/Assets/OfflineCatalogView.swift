import SwiftUI

struct CatalogToolbarActions: View {
    @Environment(AppModel.self) private var app
    @State private var showingAccount = false

    var body: some View {
        let height = MimichChromeMetrics.primaryPillHeight
        let account = app.entries.first { $0.id == app.currentAccountID }
        HStack(spacing: MimichChromeMetrics.pillClusterInset) {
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
                }
            }
        }
    }
}
