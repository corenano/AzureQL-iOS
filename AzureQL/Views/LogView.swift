import SwiftUI

/// Shared log viewer: monospace, searchable.
/// Static mode loads the whole log once (system logs, subscription logs).
/// Follow mode mirrors the web UI: it reads the tail, then polls the
/// chunk endpoint with offset/cursor and appends new bytes while the
/// task is running, stopping when the panel reports completion.
struct LogView: View {
    var title: String
    var loader: (() async throws -> String)? = nil
    var chunkLoader: ((Int?, String?, String?) async throws -> LogChunk)? = nil
    var stillRunning: (() async -> Bool)? = nil

    init(title: String, loader: @escaping () async throws -> String) {
        self.title = title
        self.loader = loader
    }

    init(title: String,
         chunkLoader: @escaping (Int?, String?, String?) async throws -> LogChunk,
         stillRunning: (() async -> Bool)? = nil) {
        self.title = title
        self.chunkLoader = chunkLoader
        self.stillRunning = stillRunning
    }

    @State private var text: String = ""
    @State private var errorText: String? = nil
    @State private var isLoading = false
    @State private var search = ""
    @State private var autoRefresh = false

    // Follow-mode state
    @State private var nextOffset: Int? = nil
    @State private var cursor: String? = nil
    @State private var logPath: String? = nil
    @State private var following = false
    @State private var followPaused = false
    @State private var isCompleted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("搜索日志", text: $search)
                    .textFieldStyle(.roundedBorder)
                if chunkLoader != nil {
                    if following && !followPaused {
                        Label("实时", systemImage: "dot.radiowaves.left.and.right")
                            .font(.caption).foregroundColor(.green)
                    } else if isCompleted {
                        Text("已完成").font(.caption).foregroundColor(.secondary)
                    }
                } else {
                    Toggle("自动刷新", isOn: $autoRefresh)
                        .labelsHidden()
                    Text("自动刷新").font(.caption)
                }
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
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if chunkLoader != nil && following {
                    Button {
                        followPaused.toggle()
                    } label: {
                        Image(systemName: followPaused ? "play.circle" : "pause.circle")
                    }
                }
                Button {
                    Task { await loadInitial() }
                } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .task { await loadInitial() }
        .task(id: autoRefresh) {
            // Static-mode auto refresh.
            guard autoRefresh, loader != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { break }
                await loadStatic()
            }
        }
        .task(id: following) {
            // Follow-mode polling loop (web-style incremental reads).
            guard following, chunkLoader != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                if followPaused { continue }
                await pollOnce()
                if isCompleted { break }
            }
        }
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

    private func loadInitial() async {
        isLoading = true
        defer { isLoading = false }
        following = false
        isCompleted = false
        nextOffset = nil
        cursor = nil
        logPath = nil
        do {
            if let chunkLoader {
                let chunk = try await chunkLoader(nil, nil, nil)
                text = chunk.content
                applyMeta(chunk)
                if chunk.status == "running" {
                    following = true
                } else if chunk.status == nil {
                    // Older panel: no status in the response; follow only
                    // while the caller reports the task is still running.
                    if let stillRunning, await stillRunning() {
                        following = true
                    } else {
                        isCompleted = true
                    }
                } else {
                    isCompleted = true
                }
            } else if let loader {
                text = try await loader()
            }
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func loadStatic() async {
        guard let loader else { return }
        do {
            text = try await loader()
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func pollOnce() async {
        guard let chunkLoader else { return }
        do {
            let chunk = try await chunkLoader(nextOffset, cursor, logPath)
            if chunk.fullContent {
                if chunk.content != text { text = chunk.content }
            } else if chunk.reset {
                text = chunk.content
            } else if !chunk.content.isEmpty {
                text += chunk.content
                // Keep memory bounded on very long runs; display is capped anyway.
                if text.count > 600_000 { text = String(text.suffix(400_000)) }
            }
            applyMeta(chunk)
            errorText = nil
            if chunk.status == "completed" || chunk.status == "notFound" || chunk.status == "ignored" {
                isCompleted = true
            } else if chunk.status == nil, let stillRunning {
                if await !stillRunning() { isCompleted = true }
            }
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func applyMeta(_ chunk: LogChunk) {
        if let c = chunk.cursor { cursor = c }
        if !chunk.fullContent { nextOffset = chunk.nextOffset }
        if let p = chunk.logPath { logPath = p }
    }
}
