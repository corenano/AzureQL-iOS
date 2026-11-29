import SwiftUI

struct AppsView: View {
    @EnvironmentObject var appState: AppState
    @State private var apps: [AppItem] = []
    @State private var errorText: String? = nil
    @State private var isLoading = false
    @State private var showNew = false
    @State private var editing: AppItem? = nil

    var body: some View {
        VStack(spacing: 0) {
            if let errorText {
                Text(errorText).foregroundColor(.red).font(.subheadline).padding(.horizontal)
            }
            List {
                ForEach(apps) { app in
                    NavigationLink {
                        AppDetailView(app: app) { await load() }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name).font(.subheadline.weight(.medium))
                            Text("Client ID：\(app.clientID)").font(.caption).foregroundColor(.secondary).lineLimit(1)
                            Text("权限：\(app.scopes.joined(separator: ", "))").font(.caption2).foregroundColor(.secondary).lineLimit(2)
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await deleteAppsLocally([app.id]) }
                        } label: { Label("删除", systemImage: "trash") }
                        Button {
                            editing = app
                        } label: { Label("编辑", systemImage: "pencil") }
                    }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle("应用管理")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showNew = true
                } label: { Image(systemName: "plus") }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $editing) { item in
            AppEditView(app: item) { await load() }
        }
        .sheet(isPresented: $showNew) {
            AppEditView(app: nil) { await load() }
        }
        .overlay {
            if isLoading && apps.isEmpty { ProgressView() }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            apps = try await api.listApps().dedupedByID
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    /// Remove locally first, inside the swipe transaction, then delete on
    /// the server. Awaiting the network first lets other reloads change the
    /// row count mid-animation, which crashes SwiftUI's list diffing.
    private func deleteAppsLocally(_ ids: [Int]) async {
        guard let api = appState.api else { return }
        let idSet = Set(ids)
        apps.removeAll { idSet.contains($0.id) }
        do {
            try await api.deleteApps(ids)
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
            await load()
        }
    }

    private func act(_ op: (APIClient) async throws -> Void) async {
        guard let api = appState.api else { return }
        do {
            try await op(api)
            await load()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}

struct AppDetailView: View {
    @EnvironmentObject var appState: AppState
    var app: AppItem
    var onChanged: () async -> Void
    @State private var current: AppItem
    @State private var errorText: String? = nil
    @State private var showSecret = false

    init(app: AppItem, onChanged: @escaping () async -> Void) {
        self.app = app
        self.onChanged = onChanged
        _current = State(initialValue: app)
    }

    var body: some View {
        List {
            Section("应用") {
                LabeledContent("名称", value: current.name)
                LabeledContent("Client ID", value: current.clientID)
                HStack {
                    Text("Client Secret")
                    Spacer()
                    Text(showSecret ? current.clientSecret : "••••••••")
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Button(showSecret ? "隐藏" : "显示") { showSecret.toggle() }
                        .font(.caption)
                }
                LabeledContent("权限", value: current.scopes.joined(separator: ", "))
            }
            Section("操作") {
                Button("重置密钥") {
                    Task {
                        guard let api = appState.api else { return }
                        do {
                            current = try await api.resetAppSecret(current.id)
                            showSecret = true
                            await onChanged()
                        } catch {
                            if !error.isCancellation { errorText = error.localizedDescription }
                        }
                    }
                }
                Button("复制 Client ID") {
                    UIPasteboard.general.string = current.clientID
                }
                Button("复制 Client Secret") {
                    UIPasteboard.general.string = current.clientSecret
                }
            }
            if let errorText {
                Section { Text(errorText).foregroundColor(.red) }
            }
        }
        .navigationTitle(current.name)
    }
}

struct AppEditView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    var app: AppItem?
    var onSaved: () async -> Void

    @State private var name = ""
    @State private var selectedScopes = Set<String>()
    @State private var errorText: String? = nil
    @State private var isSaving = false
    @State private var created: AppItem? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section("应用名称") {
                    TextField("名称", text: $name)
                }
                Section("权限范围") {
                    ForEach(allScopes, id: \.key) { scope in
                        Toggle(scope.label, isOn: Binding(
                            get: { selectedScopes.contains(scope.key) },
                            set: { on in
                                if on { selectedScopes.insert(scope.key) }
                                else { selectedScopes.remove(scope.key) }
                            }))
                    }
                }
                if let created {
                    Section("已创建（请保存密钥）") {
                        LabeledContent("Client ID", value: created.clientID)
                        LabeledContent("Client Secret", value: created.clientSecret)
                    }
                }
                if let errorText {
                    Section { Text(errorText).foregroundColor(.red) }
                }
            }
            .navigationTitle(app == nil ? "新建应用" : "编辑应用")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") { Task { await save() } }.disabled(isSaving)
                }
            }
            .onAppear {
                if let a = app {
                    name = a.name
                    selectedScopes = Set(a.scopes)
                } else {
                    selectedScopes = Set(allScopes.map(\.key))
                }
            }
        }
    }

    private func save() async {
        guard let api = appState.api else { return }
        isSaving = true
        defer { isSaving = false }
        let payload = AppPayload(id: app?.id, name: name, scopes: Array(selectedScopes))
        do {
            if app == nil {
                created = try await api.createApp(payload)
                await onSaved()
            } else {
                try await api.updateApp(payload)
                await onSaved()
                dismiss()
            }
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}
