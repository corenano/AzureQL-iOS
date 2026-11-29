import SwiftUI

/// Shared log viewer: monospace, searchable, auto-refresh option.
struct LogView: View {
    var title: String
    var loader: () async throws -> String

    @State private var text: String = ""
    @State private var errorText: String? = nil
    @State private var isLoading = false
    @State private var search = ""
    @State private var autoRefresh = false
    @State private var refreshTask: Task<Void, Never>? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("搜索日志", text: $search)
                    .textFieldStyle(.roundedBorder)
                Toggle("自动刷新", isOn: $autoRefresh)
                    .labelsHidden()
                Text("自动刷新").font(.caption)
            }
            .padding(8)
            Divider()
            if let errorText {
                Text(errorText).foregroundColor(.red).padding()
            }
            if isLoading && text.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("加载日志中…").font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(displayText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .textSelection(.enabled)
                        Color.clear.frame(height: 1).id("logBottom")
                    }
                    .onChange(of: text) { _ in
                        // Land at the newest lines once content arrives.
                        if search.isEmpty { proxy.scrollTo("logBottom", anchor: .bottom) }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await load() }
                } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .task { await load() }
        .onChange(of: autoRefresh) { on in
            refreshTask?.cancel()
            if on {
                refreshTask = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        if Task.isCancelled { break }
                        await load()
                    }
                }
            }
        }
        .onDisappear { refreshTask?.cancel() }
    }

    private var displayText: String {
        if search.isEmpty {
            if text.isEmpty { return "（暂无日志）" }
            // Rendering megabytes of monospaced text in one Text view is
            // slow; show the tail with a note.
            let cap = 400_000
            if text.count > cap {
                return "（日志较长，仅显示最后部分）\n" + String(text.suffix(cap))
            }
            return text
        }
        let lines = text.components(separatedBy: .newlines).filter { $0.localizedCaseInsensitiveContains(search) }
        return lines.isEmpty ? "（无匹配行）" : lines.joined(separator: "\n")
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            text = try await loader()
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}
