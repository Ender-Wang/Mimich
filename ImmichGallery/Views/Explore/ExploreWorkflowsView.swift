import SwiftUI

struct ImmichWorkflowSummary: Decodable, Identifiable, Sendable {
    let id: UUID
    let name: String?
    let description: String?
    let enabled: Bool
}

struct ExploreWorkflowsView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.openURL) private var openURL
    let workflows: [ImmichWorkflowSummary]

    var body: some View {
        Group {
            if workflows.isEmpty {
                ContentUnavailableView("No Workflows", systemImage: "arrow.triangle.branch",
                                       description: Text("Create workflows in Immich Web."))
            } else {
                List(workflows) { workflow in
                    Button { openWeb(workflow.id) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(workflow.name ?? String(localized: "Untitled Workflow")).font(.headline)
                                if let details = workflow.description, !details.isEmpty {
                                    Text(details).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(workflow.enabled ? "Enabled" : "Disabled").foregroundStyle(.secondary)
                            Image(systemName: "arrow.up.right.square").foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(MimmichControlStyle(row: true))
                    .browseListRow(workflow.id.uuidString)
                }
                .rememberListPosition(session.browsing.workflows, ids: workflows.map { $0.id.uuidString })
            }
        }
        .catalogPageTitle(String(localized: "Workflows"))
        .navigationTitle("Workflows")
        .mimmichPageToolbar {
            MimmichToolbarButtonGroup {
                Button { openWeb(nil) } label: {
                    MimmichToolbarIcon(title: "Open in Immich Web", symbol: "arrow.up.right.square")
                }
            }
        }
    }

    private func openWeb(_ workflow: UUID?) {
        let root = session.client.serverURL.appending(path: "workflows")
        openURL(workflow.map { root.appending(path: $0.uuidString.lowercased()) } ?? root)
    }
}
