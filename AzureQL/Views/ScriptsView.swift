import SwiftUI

struct ScriptsView: View {
    @EnvironmentObject var appState: AppState
    @State private var roots: [ScriptNode] = []
    @State private var errorText: String? = nil
    @State private var isLoading = false
    @State private var search = ""
    @State private var showNew = false
    @State private var newFilename = ""
    @State private var newPath = ""
    @State private var showBatchImport = false
    @State private var runTarget: ScriptNode? = nil
    @State private var importMessage: String? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let errorText {
                    Text(errorText).foregroundColor(.red).font(.subheadline).padding(.horizontal)
                }
                List {
                    ForEach(displayRoots) { node in
                        ScriptNodeRow(node: node, onChanged: { Task { await load() } }, onRemove: { removeNodeLocally($0) }, onRun: { runTarget = $0 })
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("脚本管理")
            .searchable(text: $search, prompt: "搜索脚本")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { showNew = true } label: { Label("新建脚本", systemImage: "plus") }
                        Button { showBatchImport = true } label: { Label("批量导入", systemImage: "square.and.arrow.down") }
                    } label: { Image(systemName: "plus") }
                }
            }
            .fileImporter(isPresented: $showBatchImport, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result {
                    Task { await batchImport(urls) }
                }
            }
            .alert("导入结果", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
                Button("好") { importMessage = nil }
            } message: {
                Text(importMessage ?? "")
            }
            .refreshable { await load() }
            .task { await load() }
            .sheet(isPresented: $showNew) {
                NavigationStack {
                    Form {
                        Section("新脚本") {
                            TextField("文件名，如 test.js", text: $newFilename)
                                .autocapitalization(.none).disableAutocorrection(true)
                            TextField("目录（留空为根目录）", text: $newPath)
                                .autocapitalization(.none).disableAutocorrection(true)
                        }
                    }
                    .navigationTitle("新建脚本")
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) { Button("取消") { showNew = false } }
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("创建") { Task { await createScript() } }
                        }
                    }
                }
            }
            .sheet(item: $runTarget) { node in
                ScriptRunView(node: node) {
                    guard let api = appState.api else { throw APIError.notLoggedIn }
                    return try await api.scriptContent(filename: node.filename, path: node.path)
                }
            }
            .overlay {
                if isLoading && roots.isEmpty { ProgressView() }
            }
        }
    }

    private var displayRoots: [ScriptNode] {
        if search.isEmpty { return roots }
        return filterNodes(roots)
    }

    private func filterNodes(_ nodes: [ScriptNode]) -> [ScriptNode] {
        nodes.compactMap { n in
            if n.isDirectory {
                let kids = filterNodes(n.children ?? [])
                if kids.isEmpty && !n.title.localizedCaseInsensitiveContains(search) { return nil }
                var copy = n
                copy.children = kids
                return copy
            }
            return n.title.localizedCaseInsensitiveContains(search) ? n : nil
        }
    }

    /// Remove a node from the local tree immediately (inside the swipe
    /// transaction); a full reload racing the delete animation crashes
    /// SwiftUI's list diffing.
    private func removeNodeLocally(_ target: ScriptNode) {
        func strip(_ nodes: [ScriptNode]) -> [ScriptNode] {
            nodes.compactMap { n in
                if n.id == target.id { return nil }
                var copy = n
                if let kids = n.children { copy.children = strip(kids) }
                return copy
            }
        }
        roots = strip(roots)
    }

    private func batchImport(_ urls: [URL]) async {
        guard let api = appState.api else { return }
        var ok = 0
        var failed: [String] = []
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                guard let text = String(data: data, encoding: .utf8) else {
                    failed.append(url.lastPathComponent)
                    continue
                }
                try await api.saveScript(ScriptSavePayload(filename: url.lastPathComponent, content: text, path: ""))
                ok += 1
            } catch {
                failed.append(url.lastPathComponent)
            }
        }
        importMessage = failed.isEmpty ? "成功导入 \(ok) 个脚本" : "成功 \(ok) 个，失败：\(failed.joined(separator: ", "))"
        await load()
    }

    private func createScript() async {
        guard let api = appState.api, !newFilename.isEmpty else { return }
        do {
            try await api.saveScript(ScriptSavePayload(filename: newFilename, content: "", path: newPath))
            newFilename = ""
            newPath = ""
            showNew = false
            await load()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            roots = try await api.listScripts()
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}

struct ScriptNodeRow: View {
    @EnvironmentObject var appState: AppState
    var node: ScriptNode
    var onChanged: () -> Void
    var onRemove: (ScriptNode) -> Void = { _ in }
    var onRun: (ScriptNode) -> Void = { _ in }
    @State private var showRename = false
    @State private var newName = ""
    @State private var errorText: String? = nil

    var body: some View {
        if node.isDirectory {
            DisclosureGroup {
                ForEach(node.children ?? []) { child in
                    ScriptNodeRow(node: child, onChanged: onChanged, onRemove: onRemove, onRun: onRun)
                }
            } label: {
                Label(node.title, systemImage: "folder")
            }
        } else {
            NavigationLink {
                ScriptEditorView(node: node)
            } label: {
                Label(node.title, systemImage: "doc.text")
            }
            .swipeActions(edge: .leading) {
                Button {
                    onRun(node)
                } label: { Label("运行", systemImage: "play.circle") }.tint(.green)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    Task { await delete() }
                } label: { Label("删除", systemImage: "trash") }
                Button {
                    newName = node.title
                    showRename = true
                } label: { Label("重命名", systemImage: "pencil") }
            }
            .alert("重命名", isPresented: $showRename) {
                TextField("新文件名", text: $newName)
                Button("取消", role: .cancel) {}
                Button("确定") { Task { await rename() } }
            }
            .alert("错误", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("好") { errorText = nil }
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private func delete() async {
        guard let api = appState.api else { return }
        // Remove locally first, inside the swipe transaction.
        onRemove(node)
        do {
            try await api.deleteScript(ScriptRefPayload(filename: node.filename, path: node.path))
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
            onChanged()
        }
    }

    private func rename() async {
        guard let api = appState.api, !newName.isEmpty else { return }
        do {
            try await api.renameScript(ScriptRenamePayload(filename: node.filename, path: node.path, newFilename: newName))
            onChanged()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}

struct ScriptEditorView: View {
    @EnvironmentObject var appState: AppState
    var node: ScriptNode

    @State private var content = ""
    @State private var original = ""
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorText: String? = nil
    @State private var showHistory = false
    @State private var showRun = false
    @State private var findToken = 0
    @State private var showDraftRestore = false
    @State private var draftContent: String? = nil
    @State private var chunkedPreview = false
    @State private var previewChunks: [String] = []
    @State private var chunkIndex = 0

    private let chunkSize = 20000

    var body: some View {
        VStack(spacing: 0) {
            if let errorText {
                Text(errorText).foregroundColor(.red).font(.subheadline).padding(.horizontal)
            }
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if chunkedPreview {
                chunkPreview
            } else {
                CodeEditor(text: $content, language: languageForFile(node.filename), findToken: findToken)
                    .onChange(of: content) { newValue in
                        if let pid = appState.currentProfileID {
                            ScriptHistory.saveDraft(profileID: pid, filename: node.filename, path: node.path, content: newValue)
                        }
                    }
            }
        }
        .navigationTitle(node.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    showHistory = true
                } label: { Image(systemName: "clock.arrow.circlepath") }
                Button {
                    chunkedPreview = false
                    findToken += 1
                } label: { Image(systemName: "magnifyingglass") }
                Button {
                    showRun = true
                } label: { Image(systemName: "play.fill") }
                Button {
                    Task { await save() }
                } label: {
                    if isSaving { ProgressView() } else { Text("保存") }
                }
                .disabled(isSaving || content == original)
            }
        }
        .task { await load() }
        .sheet(isPresented: $showRun) {
            ScriptRunView(node: node) { content }
        }
        .sheet(isPresented: $showHistory) {
            ScriptHistoryView(node: node, current: content) { restored in
                content = restored
            }
        }
        .alert("发现未保存草稿", isPresented: $showDraftRestore) {
            Button("恢复草稿") {
                if let d = draftContent { content = d }
            }
            Button("丢弃", role: .destructive) {
                if let pid = appState.currentProfileID {
                    ScriptHistory.clearDraft(profileID: pid, filename: node.filename, path: node.path)
                }
            }
        } message: {
            Text("上次编辑未保存，是否恢复草稿？")
        }
    }

    private var chunkPreview: some View {
        VStack(spacing: 0) {
            HStack {
                Text("大文件分段预览：第 \(chunkIndex + 1) / \(previewChunks.count) 段")
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Button("上一段") { if chunkIndex > 0 { chunkIndex -= 1 } }.disabled(chunkIndex == 0)
                Button("下一段") { if chunkIndex < previewChunks.count - 1 { chunkIndex += 1 } }
                    .disabled(chunkIndex >= previewChunks.count - 1)
                Button("编辑") { chunkedPreview = false }
            }
            .padding(8)
            Divider()
            ScrollView {
                Text(previewChunks.indices.contains(chunkIndex) ? previewChunks[chunkIndex] : "")
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .textSelection(.enabled)
            }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let text = try await api.scriptContent(filename: node.filename, path: node.path)
            original = text
            content = text
            if text.count > chunkSize * 2 {
                previewChunks = stride(from: 0, to: text.count, by: chunkSize).map { start in
                    let s = text.index(text.startIndex, offsetBy: start)
                    let e = text.index(s, offsetBy: min(chunkSize, text.count - start))
                    return String(text[s..<e])
                }
                chunkedPreview = true
            }
            if let pid = appState.currentProfileID,
               let draft = ScriptHistory.draft(profileID: pid, filename: node.filename, path: node.path),
               draft != text {
                draftContent = draft
                showDraftRestore = true
            }
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func save() async {
        guard let api = appState.api else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await api.saveScript(ScriptSavePayload(filename: node.filename, content: content, path: node.path))
            original = content
            // Server records a history version on save (scripts/history).
            if let pid = appState.currentProfileID {
                ScriptHistory.clearDraft(profileID: pid, filename: node.filename, path: node.path)
            }
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

}

struct ScriptHistoryView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    var node: ScriptNode
    var current: String
    var onRestore: (String) -> Void

    @State private var versions: [ScriptHistoryVersion] = []
    @State private var currentHash: String? = nil
    @State private var isLoading = true
    @State private var errorText: String? = nil
    @State private var selected: ScriptHistoryVersion? = nil
    @State private var detail: ScriptHistoryDetail? = nil

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText {
                    Text(errorText).foregroundColor(.red).padding()
                } else {
                    List {
                        if versions.isEmpty {
                            Text("暂无历史版本（保存后自动记录）").foregroundColor(.secondary)
                        }
                        ForEach(versions) { v in
                            Button {
                                selected = v
                                detail = nil
                                Task { await loadDetail(v) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(formatHistoryDate(v.createdAt)).font(.subheadline)
                                        if v.identical == true {
                                            Text("当前").font(.caption2).foregroundColor(.green)
                                        }
                                    }
                                    Text("\(sourceLabel(v.source)) · \(formatBytes(Double(v.size ?? 0)))")
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("历史版本")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("关闭") { dismiss() } }
            }
            .task { await load() }
            .sheet(item: $selected) { v in
                if let detail, let content = detail.version?.content {
                    DiffView(old: content, new: detail.current ?? current) {
                        await restore(v, expectedHash: detail.currentHash ?? currentHash)
                    }
                } else if let errorText {
                    Text(errorText).foregroundColor(.red).padding()
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let list = try await api.scriptHistoryList(filename: node.filename, path: node.path)
            versions = list.versions
            currentHash = list.currentHash
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func loadDetail(_ v: ScriptHistoryVersion) async {
        guard let api = appState.api else { return }
        do {
            detail = try await api.scriptHistoryDetail(filename: node.filename, path: node.path, id: v.id)
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func restore(_ v: ScriptHistoryVersion, expectedHash: String?) async {
        guard let api = appState.api, let expectedHash else { return }
        do {
            let r = try await api.scriptHistoryRestore(
                filename: node.filename, path: node.path, id: v.id, expectedHash: expectedHash)
            if let c = r.content { onRestore(c) }
            dismiss()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func sourceLabel(_ s: String?) -> String {
        switch s {
        case "save": return "保存"
        case "restore": return "恢复"
        case "baseline": return "基线"
        case "external": return "外部修改"
        default: return s ?? "-"
        }
    }

    private func formatHistoryDate(_ iso: String?) -> String {
        guard let iso else { return "-" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let d = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
        guard let d else { return iso }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

struct DiffView: View {
    @Environment(\.dismiss) var dismiss
    var old: String
    var new: String
    var onRestore: () async -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diffLines(old: old, new: new).enumerated()), id: \.offset) { _, line in
                        Text((line.kind == 1 ? "- " : line.kind == 2 ? "+ " : "  ") + line.text)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundColor(line.kind == 1 ? .red : line.kind == 2 ? .green : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(line.kind == 1 ? Color.red.opacity(0.08) : line.kind == 2 ? Color.green.opacity(0.08) : Color.clear)
                    }
                }
                .padding(8)
            }
            .navigationTitle("版本对比")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("恢复此版本") {
                        Task { await onRestore() }
                    }
                }
            }
        }
    }
}
