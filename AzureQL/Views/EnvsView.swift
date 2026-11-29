import SwiftUI

struct EnvsView: View {
    @EnvironmentObject var appState: AppState
    @State private var envs: [EnvItem] = []
    @State private var search = ""
    @State private var errorText: String? = nil
    @State private var isLoading = false
    @State private var showNew = false
    @State private var editing: EnvItem? = nil
    @State private var selection = Set<Int>()
    @State private var editMode: EditMode = .inactive
    @State private var showImport = false
    @State private var importText = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let errorText {
                    Text(errorText).foregroundColor(.red).font(.subheadline).padding(.horizontal)
                }
                List(selection: $selection) {
                    ForEach(filtered) { env in
                        // A Button row (not onTapGesture) so taps track the
                        // finger reliably and don't fight List selection:
                        // in edit mode a tap toggles selection, otherwise
                        // it opens the editor.
                        Button {
                            if editMode == .active {
                                if selection.contains(env.id) { selection.remove(env.id) }
                                else { selection.insert(env.id) }
                            } else {
                                editing = env
                            }
                        } label: {
                            EnvRow(env: env)
                        }
                        .buttonStyle(.plain)
                        .tag(env.id)
                        .listRowBackground(env.isEnabled ? Color(.systemBackground) : Color(.secondarySystemBackground))
                        .swipeActions(edge: .leading) {
                                if env.isEnabled {
                                    Button {
                                        Task { await act(ids: [env.id], op: { try await $0.disableEnvs([env.id]) }, apply: { $0.status = 1 }) }
                                    } label: { Label("禁用", systemImage: "pause.circle") }.tint(.orange)
                                } else {
                                    Button {
                                        Task { await act(ids: [env.id], op: { try await $0.enableEnvs([env.id]) }, apply: { $0.status = 0 }) }
                                    } label: { Label("启用", systemImage: "checkmark.circle") }.tint(.green)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task { await deleteEnvsLocally([env.id]) }
                                } label: { Label("删除", systemImage: "trash") }
                                Button {
                                    editing = env
                                } label: { Label("编辑", systemImage: "pencil") }
                            }
                    }
                    .onMove { from, to in
                        Task { await move(from: from, to: to) }
                    }
                }
                .listStyle(.plain)
                .environment(\.editMode, $editMode)

                if editMode == .active && !selection.isEmpty {
                    HStack(spacing: 16) {
                        Button("启用") { Task { await act(ids: Array(selection), op: { try await $0.enableEnvs(Array(selection)) }, apply: { $0.status = 0 }) } }
                        Button("禁用") { Task { await act(ids: Array(selection), op: { try await $0.disableEnvs(Array(selection)) }, apply: { $0.status = 1 }) } }
                        Button("删除", role: .destructive) { Task { await deleteEnvsLocally(Array(selection)) } }
                    }
                    .font(.subheadline)
                    .padding(10)
                    .background(Color(.secondarySystemBackground))
                }
            }
            .navigationTitle("环境变量")
            .searchable(text: $search, prompt: "搜索变量")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { EditButton() }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            showNew = true
                        } label: { Label("新建", systemImage: "plus") }
                        Button {
                            showImport = true
                        } label: { Label("批量导入", systemImage: "square.and.arrow.down") }
                    } label: { Image(systemName: "plus") }
                }
            }
            .refreshable { await load() }
            .task { await load() }
            .sheet(item: $editing) { item in
                EnvEditView(env: item) { await load() }
            }
            .sheet(isPresented: $showNew) {
                EnvEditView(env: nil) { await load() }
            }
            .sheet(isPresented: $showImport) {
                EnvImportView(text: $importText) { await load() }
            }
            .overlay {
                if isLoading && envs.isEmpty { ProgressView() }
            }
        }
    }

    private var filtered: [EnvItem] {
        envs.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.remarks.localizedCaseInsensitiveContains(search) }
    }

    private func move(from: IndexSet, to: Int) async {
        guard let api = appState.api, let first = from.first else { return }
        let item = filtered[first]
        let dest = to > first ? to - 1 : to
        // Reorder locally first so the drag animation and data stay in sync;
        // reload only if the server call fails.
        if let fromIdx = envs.firstIndex(where: { $0.id == item.id }) {
            let moved = envs.remove(at: fromIdx)
            envs.insert(moved, at: min(max(dest, 0), envs.count))
        }
        do {
            try await api.moveEnv(id: item.id, fromIndex: first, toIndex: dest)
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
            await load()
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        if envs.isEmpty, let pid = appState.currentProfileID,
           let cached = CacheStore.load([EnvItem].self, profileID: pid, key: "envs") {
            envs = cached
        }
        isLoading = true
        defer { isLoading = false }
        do {
            envs = try await api.listEnvs().dedupedByID
            if let pid = appState.currentProfileID { CacheStore.save(envs, profileID: pid, key: "envs") }
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    /// Remove locally first, inside the swipe transaction, then delete on
    /// the server. Awaiting the network first lets other reloads change the
    /// row count mid-animation, which crashes SwiftUI's list diffing.
    private func deleteEnvsLocally(_ ids: [Int]) async {
        guard let api = appState.api else { return }
        let idSet = Set(ids)
        envs.removeAll { idSet.contains($0.id) }
        selection.subtract(idSet)
        if let pid = appState.currentProfileID { CacheStore.save(envs, profileID: pid, key: "envs") }
        do {
            try await api.deleteEnvs(ids)
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
            await load()
        }
    }

    /// Run the operation, then mutate the affected rows locally instead of
    /// reloading the whole list (a reload racing swipe animations crashes).
    private func act(ids: [Int], op: (APIClient) async throws -> Void, apply: (inout EnvItem) -> Void) async {
        guard let api = appState.api else { return }
        do {
            try await op(api)
            let idSet = Set(ids)
            for i in envs.indices where idSet.contains(envs[i].id) { apply(&envs[i]) }
            if let pid = appState.currentProfileID { CacheStore.save(envs, profileID: pid, key: "envs") }
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}

struct EnvRow: View {
    var env: EnvItem
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(env.name).font(.subheadline.weight(.medium))
                    .foregroundColor(env.isEnabled ? .primary : .secondary)
                    .lineLimit(1)
                Spacer()
                Text(env.isEnabled ? "已启用" : "已禁用")
                    .font(.caption2)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background((env.isEnabled ? Color.green : Color.red).opacity(0.15))
                    .foregroundColor(env.isEnabled ? .green : .red)
                    .cornerRadius(6)
            }
            Text(env.value).font(.caption).foregroundColor(.secondary).lineLimit(2)
            if !env.remarks.isEmpty {
                Text(env.remarks).font(.caption2).foregroundColor(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct EnvEditView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    var env: EnvItem?
    var onSaved: () async -> Void

    @State private var name = ""
    @State private var value = ""
    @State private var remarks = ""
    @State private var errorText: String? = nil
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("变量") {
                    TextField("名称", text: $name)
                        .autocapitalization(.none).disableAutocorrection(true)
                    TextField("值", text: $value, axis: .vertical)
                        .autocapitalization(.none).disableAutocorrection(true)
                        .lineLimit(3...8)
                    TextField("备注", text: $remarks)
                }
                if let errorText {
                    Section { Text(errorText).foregroundColor(.red) }
                }
            }
            .navigationTitle(env == nil ? "新建变量" : "编辑变量")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") { Task { await save() } }.disabled(isSaving)
                }
            }
            .onAppear {
                if let e = env {
                    name = e.name
                    value = e.value
                    remarks = e.remarks
                }
            }
        }
    }

    private func save() async {
        guard let api = appState.api else { return }
        isSaving = true
        defer { isSaving = false }
        let payload = EnvPayload(id: env?.id, name: name, value: value, remarks: remarks)
        do {
            if env == nil { try await api.createEnvs([payload]) }
            else { try await api.updateEnv(payload) }
            await onSaved()
            dismiss()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}

struct EnvImportView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    @Binding var text: String
    var onSaved: () async -> Void
    @State private var errorText: String? = nil
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                Text("每行一条，格式：名称=值（备注）或 名称=值")
                    .font(.caption).foregroundColor(.secondary)
                TextEditor(text: $text)
                    .font(.system(.caption, design: .monospaced))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
                if let errorText {
                    Text(errorText).foregroundColor(.red).font(.subheadline)
                }
            }
            .padding()
            .navigationTitle("批量导入")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("导入") { Task { await doImport() } }.disabled(isSaving)
                }
            }
        }
    }

    private func doImport() async {
        guard let api = appState.api else { return }
        isSaving = true
        defer { isSaving = false }
        var payloads: [EnvPayload] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            var rest = String(trimmed[trimmed.index(after: eq)...])
            var remarks = ""
            if let open = rest.lastIndex(of: "（"), rest.hasSuffix("）") {
                remarks = String(rest[rest.index(after: open)..<rest.index(before: rest.endIndex)])
                rest = String(rest[..<open])
            } else if let open = rest.lastIndex(of: "("), rest.hasSuffix(")") {
                remarks = String(rest[rest.index(after: open)..<rest.index(before: rest.endIndex)])
                rest = String(rest[..<open])
            }
            if !name.isEmpty {
                payloads.append(EnvPayload(id: nil, name: name, value: rest, remarks: remarks))
            }
        }
        if payloads.isEmpty {
            errorText = "没有可导入的变量"
            return
        }
        do {
            try await api.createEnvs(payloads)
            await onSaved()
            dismiss()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}
