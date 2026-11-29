import SwiftUI

struct LogsView: View {
    @EnvironmentObject var appState: AppState
    @State private var roots: [LogNode] = []
    @State private var errorText: String? = nil
    @State private var isLoading = false

    var body: some View {
        VStack(spacing: 0) {
            if let errorText {
                Text(errorText).foregroundColor(.red).font(.subheadline).padding(.horizontal)
            }
            List {
                ForEach(roots) { node in
                    LogNodeRow(node: node)
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle("系统日志")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .overlay {
            if isLoading && roots.isEmpty { ProgressView() }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            roots = try await api.listLogs()
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}

struct LogNodeRow: View {
    @EnvironmentObject var appState: AppState
    var node: LogNode

    var body: some View {
        if node.isDirectory {
            DisclosureGroup {
                ForEach(node.children ?? []) { child in
                    LogNodeRow(node: child)
                }
            } label: {
                Label(node.title, systemImage: "folder")
            }
        } else {
            NavigationLink {
                LogView(title: node.title) {
                    guard let api = appState.api else { throw APIError.notLoggedIn }
                    return try await api.logContent(node.fullPath)
                }
            } label: {
                Label(node.title, systemImage: "doc.text")
            }
        }
    }
}
