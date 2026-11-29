import SwiftUI

struct DependenciesView: View {
    @EnvironmentObject var appState: AppState
    @State private var deps: [DependencyItem] = []
    @State private var typeFilter: Int = 0
    @State private var search = ""
    @State private var errorText: String? = nil
    @State private var isLoading = false
    @State private var showAdd = false
    @State private var newNames = ""
    @State private var newRemark = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker("类型", selection: $typeFilter) {
                Text("Node.js").tag(0)
                Text("Python").tag(1)
                Text("Linux").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(8)
            .onChange(of: typeFilter) { _ in Task { await load() } }

            if let errorText {
                Text(errorText).foregroundColor(.red).font(.subheadline).padding(.horizontal)
            }

            List {
                ForEach(filtered) { dep in
                    NavigationLink {
                        LogView(title: "\(dep.name) 安装日志") {
                            guard let api = appState.api else { throw APIError.notLoggedIn }
                            if let log = try? await api.dependencyLog(dep.id) { return log }
                            return (dep.log ?? []).joined(separator: "\n")
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(dep.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                Spacer()
                                Text(dep.statusText)
                                    .font(.caption2)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(statusColor(dep.status).opacity(0.15))
                                    .foregroundColor(statusColor(dep.status))
                                    .cornerRadius(6)
                            }
                            if !dep.remark.isEmpty {
                                Text(dep.remark).font(.caption).foregroundColor(.secondary).lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await deleteDepsLocally([dep.id], force: false) }
                        } label: { Label("卸载", systemImage: "trash") }
                        Button {
                            Task { await act { try await $0.reinstallDependencies([dep.id]) } }
                        } label: { Label("重装", systemImage: "arrow.clockwise") }
                        Button(role: .destructive) {
                            Task { await deleteDepsLocally([dep.id], force: true) }
                        } label: { Label("强制删除", systemImage: "exclamationmark.trash") }
                    }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle("依赖管理")
        .searchable(text: $search, prompt: "搜索依赖")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showAdd = true } label: { Image(systemName: "plus") }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $showAdd) {
            NavigationStack {
                Form {
                    Section("依赖名称（每行一个）") {
                        TextField("如 axios\nrequests", text: $newNames, axis: .vertical)
                            .autocapitalization(.none).disableAutocorrection(true)
                            .lineLimit(3...8)
                    }
                    Section("备注") {
                        TextField("备注（可选）", text: $newRemark)
                    }
                }
                .navigationTitle("安装依赖")
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) { Button("取消") { showAdd = false } }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("安装") { Task { await addDeps() } }
                    }
                }
            }
        }
        .overlay {
            if isLoading && deps.isEmpty { ProgressView() }
        }
    }

    private var filtered: [DependencyItem] {
        deps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    private func statusColor(_ s: Int) -> Color {
        switch s {
        case 1: return .green
        case 2: return .red
        case 0, 3: return .orange
        default: return .gray
        }
    }

    private func addDeps() async {
        guard let api = appState.api else { return }
        let names = newNames.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if names.isEmpty { return }
        let payloads = names.map { DependencyPayload(name: $0, type: typeFilter, remark: newRemark) }
        do {
            try await api.createDependencies(payloads)
            newNames = ""
            newRemark = ""
            showAdd = false
            await load()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        if deps.isEmpty, let pid = appState.currentProfileID,
           let cached = CacheStore.load([DependencyItem].self, profileID: pid, key: "dependencies-\(typeFilter)") {
            deps = cached
        }
        isLoading = true
        defer { isLoading = false }
        do {
            deps = try await api.listDependencies(type: typeFilter).dedupedByID
            if let pid = appState.currentProfileID { CacheStore.save(deps, profileID: pid, key: "dependencies-\(typeFilter)") }
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    /// Remove locally first, inside the swipe transaction, then delete on
    /// the server. Awaiting the network first lets other reloads change the
    /// row count mid-animation, which crashes SwiftUI's list diffing.
    private func deleteDepsLocally(_ ids: [Int], force: Bool) async {
        guard let api = appState.api else { return }
        let idSet = Set(ids)
        deps.removeAll { idSet.contains($0.id) }
        if let pid = appState.currentProfileID { CacheStore.save(deps, profileID: pid, key: "dependencies-\(typeFilter)") }
        do {
            if force { try await api.forceDeleteDependencies(ids) } else { try await api.deleteDependencies(ids) }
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
