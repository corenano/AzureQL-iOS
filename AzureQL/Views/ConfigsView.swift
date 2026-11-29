import SwiftUI

struct ConfigsView: View {
    @EnvironmentObject var appState: AppState
    @State private var files: [String] = []
    @State private var errorText: String? = nil
    @State private var isLoading = false

    private let fallbackFiles = ["config.sh", "crontab.list", "extra.sh", "task_before.sh", "task_before.py", "task_before.js", "task_after.sh"]

    var body: some View {
        VStack(spacing: 0) {
            if let errorText {
                Text(errorText).foregroundColor(.red).font(.subheadline).padding(.horizontal)
            }
            List {
                ForEach(files, id: \.self) { name in
                    NavigationLink {
                        ConfigEditorView(name: name)
                    } label: {
                        Label(name, systemImage: "doc.text")
                    }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle("配置文件")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .overlay {
            if isLoading && files.isEmpty { ProgressView() }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let list = try await api.listConfigs()
            files = list.isEmpty ? fallbackFiles : list
            errorText = nil
        } catch {
            files = fallbackFiles
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}

struct ConfigEditorView: View {
    @EnvironmentObject var appState: AppState
    var name: String
    @State private var content = ""
    @State private var original = ""
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorText: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            if let errorText {
                Text(errorText).foregroundColor(.red).font(.subheadline).padding(.horizontal)
            }
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CodeEditor(text: $content, language: languageForFile(name))
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await save() }
                } label: {
                    if isSaving { ProgressView() } else { Text("保存") }
                }
                .disabled(isSaving || content == original)
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            content = try await api.configContent(name)
            original = content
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
            try await api.saveConfig(ConfigSavePayload(name: name, content: content))
            original = content
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}
