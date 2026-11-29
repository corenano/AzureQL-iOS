import SwiftUI

struct CronsView: View {
    @EnvironmentObject var appState: AppState
    @State private var crons: [CronItem] = []
    @State private var search = ""
    @State private var errorText: String? = nil
    @State private var isLoading = false
    @State private var showNew = false
    @State private var editing: CronItem? = nil
    @State private var filterStatus: Int? = nil   // nil all, 0 running, 1 idle, 2 disabled
    @State private var selection = Set<Int>()
    @State private var editMode: EditMode = .inactive

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("状态", selection: $filterStatus) {
                    Text("全部").tag(Int?.none)
                    Text("运行中").tag(Int?.some(0))
                    Text("空闲").tag(Int?.some(1))
                    Text("已禁用").tag(Int?.some(2))
                }
                .pickerStyle(.segmented)
                .padding(8)

                if let errorText {
                    Text(errorText).foregroundColor(.red).font(.subheadline).padding(.horizontal)
                }

                List(selection: $selection) {
                    ForEach(filtered) { cron in
                        NavigationLink {
                            CronDetailView(cron: cron) { await load() }
                        } label: {
                            CronRow(cron: cron)
                        }
                        .tag(cron.id)
                        .listRowBackground(cron.isEnabled ? Color(.systemBackground) : Color(.secondarySystemBackground))
                        .swipeActions(edge: .leading) {
                            if cron.isRunning {
                                Button {
                                    Task { await act(ids: [cron.id], op: { try await $0.stopCrons([cron.id]) }, apply: { $0.status = 1 }) }
                                } label: { Label("停止", systemImage: "stop.circle") }
                                .tint(.orange)
                            } else {
                                Button {
                                    Task { await act(ids: [cron.id], op: { try await $0.runCrons([cron.id]) }, apply: { $0.status = 0 }) }
                                } label: { Label("运行", systemImage: "play.circle") }
                                .tint(.green)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await deleteCronsLocally([cron.id]) }
                            } label: { Label("删除", systemImage: "trash") }
                            Button {
                                editing = cron
                            } label: { Label("编辑", systemImage: "pencil") }
                            if cron.isEnabled {
                                Button {
                                    Task { await act(ids: [cron.id], op: { try await $0.disableCrons([cron.id]) }, apply: { $0.status = 2; $0.isDisabled = 1 }) }
                                } label: { Label("禁用", systemImage: "pause.circle") }
                            } else {
                                Button {
                                    Task { await act(ids: [cron.id], op: { try await $0.enableCrons([cron.id]) }, apply: { $0.status = 1; $0.isDisabled = 0 }) }
                                } label: { Label("启用", systemImage: "checkmark.circle") }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .environment(\.editMode, $editMode)

                if editMode == .active && !selection.isEmpty {
                    batchBar
                }
            }
            .navigationTitle("定时任务")
            .searchable(text: $search, prompt: "搜索任务")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showNew = true
                    } label: { Image(systemName: "plus") }
                }
            }
            .refreshable { await load() }
            .task { await load() }
            .sheet(item: $editing) { item in
                CronEditView(cron: item) { await load() }
            }
            .sheet(isPresented: $showNew) {
                CronEditView(cron: nil) { await load() }
            }
            .overlay {
                if isLoading && crons.isEmpty { ProgressView() }
            }
        }
    }

    private var batchBar: some View {
        HStack(spacing: 16) {
            Button("运行") { Task { await act(ids: Array(selection), op: { try await $0.runCrons(Array(selection)) }, apply: { $0.status = 0 }) } }
            Button("停止") { Task { await act(ids: Array(selection), op: { try await $0.stopCrons(Array(selection)) }, apply: { $0.status = 1 }) } }
            Button("启用") { Task { await act(ids: Array(selection), op: { try await $0.enableCrons(Array(selection)) }, apply: { $0.status = 1; $0.isDisabled = 0 }) } }
            Button("禁用") { Task { await act(ids: Array(selection), op: { try await $0.disableCrons(Array(selection)) }, apply: { $0.status = 2; $0.isDisabled = 1 }) } }
            Button("删除", role: .destructive) { Task { await deleteCronsLocally(Array(selection)) } }
        }
        .font(.subheadline)
        .padding(10)
        .background(Color(.secondarySystemBackground))
    }

    private var filtered: [CronItem] {
        crons.filter { c in
            let statusOK: Bool
            switch filterStatus {
            case .none: statusOK = true
            case .some(0): statusOK = c.status == 0
            case .some(1): statusOK = c.status == 1 && c.isEnabled
            case .some(2): statusOK = !c.isEnabled
            default: statusOK = true
            }
            return statusOK &&
            (search.isEmpty || c.name.localizedCaseInsensitiveContains(search) || c.command.localizedCaseInsensitiveContains(search))
        }
        .sorted { ($0.isPinned > $1.isPinned) || ($0.isPinned == $1.isPinned && $0.name < $1.name) }
    }

    private func load() async {
        guard let api = appState.api else { return }
        if crons.isEmpty, let pid = appState.currentProfileID,
           let cached = CacheStore.load([CronItem].self, profileID: pid, key: "crons") {
            crons = cached
        }
        isLoading = true
        defer { isLoading = false }
        do {
            crons = try await api.listCrons().dedupedByID
            if let pid = appState.currentProfileID { CacheStore.save(crons, profileID: pid, key: "crons") }
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    /// Remove locally first, inside the swipe transaction, then delete on
    /// the server. Awaiting the network first lets other reloads change the
    /// row count mid-animation, which crashes SwiftUI's list diffing
    /// ("attempt to delete item N from section 0").
    private func deleteCronsLocally(_ ids: [Int]) async {
        guard let api = appState.api else { return }
        let idSet = Set(ids)
        crons.removeAll { idSet.contains($0.id) }
        selection.subtract(idSet)
        if let pid = appState.currentProfileID { CacheStore.save(crons, profileID: pid, key: "crons") }
        do {
            try await api.deleteCrons(ids)
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
            await load()
        }
    }

    /// Run the operation, then mutate the affected rows locally instead of
    /// reloading the whole list (a reload racing swipe animations crashes).
    private func act(ids: [Int], op: (APIClient) async throws -> Void, apply: (inout CronItem) -> Void) async {
        guard let api = appState.api else { return }
        do {
            try await op(api)
            let idSet = Set(ids)
            for i in crons.indices where idSet.contains(crons[i].id) { apply(&crons[i]) }
            if let pid = appState.currentProfileID { CacheStore.save(crons, profileID: pid, key: "crons") }
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}

struct CronRow: View {
    var cron: CronItem
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if cron.isPinned == 1 {
                    Image(systemName: "pin.fill").font(.caption).foregroundColor(.orange)
                }
                Text(cron.name.isEmpty ? cron.command : cron.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(cron.isEnabled ? .primary : .secondary)
                    .lineLimit(1)
                Spacer()
                Text(cron.statusText)
                    .font(.caption2)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(statusColor.opacity(0.15))
                    .foregroundColor(statusColor)
                    .cornerRadius(6)
            }
            Text(cron.command).font(.caption).foregroundColor(.secondary).lineLimit(1)
            HStack(spacing: 10) {
                Label(cron.schedule, systemImage: "clock").font(.caption2).foregroundColor(.secondary)
                if let t = cron.lastStartTime {
                    Text("上次：\(formatDateTime(t))").font(.caption2).foregroundColor(.secondary)
                }
                if let d = cron.lastDuration {
                    Text("耗时：\(formatDuration(d))").font(.caption2).foregroundColor(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
    private var statusColor: Color {
        switch cron.status {
        case 0: return .green
        case 2: return .red
        case 3: return .orange
        default: return cron.isDisabled == 1 ? .red : .gray
        }
    }
}

struct CronDetailView: View {
    @EnvironmentObject var appState: AppState
    @State var cron: CronItem
    var onChanged: () async -> Void = {}
    @State private var errorText: String? = nil
    @State private var isWorking = false

    init(cron: CronItem, onChanged: @escaping () async -> Void = {}) {
        _cron = State(initialValue: cron)
        self.onChanged = onChanged
    }

    var body: some View {
        List {
            Section("任务") {
                LabeledContent("名称", value: cron.name)
                LabeledContent("命令", value: cron.command)
                LabeledContent("定时规则", value: cron.schedule)
                if !cron.extraSchedules.isEmpty {
                    LabeledContent("附加规则", value: cron.extraSchedules.map(\.schedule).joined(separator: ", "))
                }
                LabeledContent("状态", value: cron.statusText)
                if !cron.labels.isEmpty {
                    LabeledContent("标签", value: cron.labels.joined(separator: ", "))
                }
                if !cron.taskBefore.isEmpty { LabeledContent("前置任务", value: cron.taskBefore) }
                if !cron.taskAfter.isEmpty { LabeledContent("后置任务", value: cron.taskAfter) }
                if let t = cron.lastStartTime { LabeledContent("上次运行", value: formatDateTime(t)) }
                if let d = cron.lastDuration { LabeledContent("上次耗时", value: formatDuration(d)) }
            }
            Section("操作") {
                if cron.isRunning {
                    Button("停止", role: .destructive) { Task { await act({ try await $0.stopCrons([cron.id]) }, apply: { cron.status = 1 }) } }
                } else {
                    Button("立即运行") { Task { await act({ try await $0.runCrons([cron.id]) }, apply: { cron.status = 0 }) } }
                }
                if cron.isEnabled {
                    Button("禁用") { Task { await act({ try await $0.disableCrons([cron.id]) }, apply: { cron.status = 2; cron.isDisabled = 1 }) } }
                } else {
                    Button("启用") { Task { await act({ try await $0.enableCrons([cron.id]) }, apply: { cron.status = 1; cron.isDisabled = 0 }) } }
                }
                if cron.isPinned == 1 {
                    Button("取消置顶") { Task { await act({ try await $0.unpinCrons([cron.id]) }, apply: { cron.isPinned = 0 }) } }
                } else {
                    Button("置顶") { Task { await act({ try await $0.pinCrons([cron.id]) }, apply: { cron.isPinned = 1 }) } }
                }
            }
            Section {
                NavigationLink("查看日志") {
                    LogView(title: "任务日志", chunkLoader: { offset, cursor, prev in
                        guard let api = appState.api else { throw APIError.notLoggedIn }
                        return try await api.cronLogChunk(cron.id, offset: offset, cursor: cursor, previousPath: prev)
                    }, stillRunning: {
                        guard let api = appState.api else { return false }
                        let detail = try? await api.cronDetail(cron.id)
                        return detail?.isRunning ?? cron.isRunning
                    })
                }
            }
            if let errorText {
                Section { Text(errorText).foregroundColor(.red) }
            }
        }
        .navigationTitle(cron.name.isEmpty ? "任务详情" : cron.name)
        .disabled(isWorking)
    }

    /// Run the action, then update the local copy immediately so the page
    /// reflects the change without going back to the list, and ask the list
    /// to refresh in the background.
    private func act(_ op: (APIClient) async throws -> Void, apply: () -> Void) async {
        guard let api = appState.api else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await op(api)
            apply()
            errorText = nil
            await onChanged()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}

struct CronEditView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    var cron: CronItem?
    var onSaved: () async -> Void

    @State private var name = ""
    @State private var command = ""
    @State private var schedule = ""
    @State private var labelsText = ""
    @State private var taskBefore = ""
    @State private var taskAfter = ""
    @State private var extraSchedulesText = ""
    @State private var errorText: String? = nil
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("基本") {
                    TextField("名称", text: $name)
                    TextField("命令，如 task sign.js", text: $command)
                        .autocapitalization(.none).disableAutocorrection(true)
                    TextField("定时规则，如 0 8 * * *", text: $schedule)
                        .autocapitalization(.none).disableAutocorrection(true)
                }
                Section("高级") {
                    TextField("标签（逗号分隔）", text: $labelsText)
                    TextField("附加定时规则（每行一条）", text: $extraSchedulesText, axis: .vertical)
                        .autocapitalization(.none).disableAutocorrection(true)
                    TextField("前置任务命令", text: $taskBefore)
                        .autocapitalization(.none).disableAutocorrection(true)
                    TextField("后置任务命令", text: $taskAfter)
                        .autocapitalization(.none).disableAutocorrection(true)
                }
                if let errorText {
                    Section { Text(errorText).foregroundColor(.red) }
                }
            }
            .navigationTitle(cron == nil ? "新建任务" : "编辑任务")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") { Task { await save() } }.disabled(isSaving)
                }
            }
            .onAppear {
                if let c = cron {
                    name = c.name
                    command = c.command
                    schedule = c.schedule
                    labelsText = c.labels.joined(separator: ",")
                    taskBefore = c.taskBefore
                    taskAfter = c.taskAfter
                    extraSchedulesText = c.extraSchedules.map(\.schedule).joined(separator: "\n")
                }
            }
        }
    }

    private func save() async {
        guard let api = appState.api else { return }
        isSaving = true
        defer { isSaving = false }
        let labels = labelsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let extras = extraSchedulesText.split(separator: "\n").map { ExtraSchedule(schedule: $0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.schedule.isEmpty }
        let payload = CronPayload(id: cron?.id, name: name, command: command, schedule: schedule,
                                  labels: labels, extraSchedules: extras,
                                  taskBefore: taskBefore, taskAfter: taskAfter)
        do {
            if cron == nil { _ = try await api.createCron(payload) }
            else { _ = try await api.updateCron(payload) }
            await onSaved()
            dismiss()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}
