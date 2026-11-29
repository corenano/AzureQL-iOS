import SwiftUI

struct SubscriptionsView: View {
    @EnvironmentObject var appState: AppState
    @State private var subs: [SubscriptionItem] = []
    @State private var errorText: String? = nil
    @State private var isLoading = false
    @State private var showNew = false
    @State private var editing: SubscriptionItem? = nil

    var body: some View {
        VStack(spacing: 0) {
            if let errorText {
                Text(errorText).foregroundColor(.red).font(.subheadline).padding(.horizontal)
            }
            List {
                ForEach(subs) { sub in
                    NavigationLink {
                        SubscriptionDetailView(sub: sub) { await load() }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(sub.name.isEmpty ? sub.alias : sub.name)
                                    .font(.subheadline.weight(.medium)).lineLimit(1)
                                Spacer()
                                Text(sub.isRunning ? "运行中" : (sub.isEnabled ? "已启用" : "已禁用"))
                                    .font(.caption2)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background((sub.isRunning ? Color.green : (sub.isEnabled ? Color.blue : Color.red)).opacity(0.15))
                                    .foregroundColor(sub.isRunning ? .green : (sub.isEnabled ? .blue : .red))
                                    .cornerRadius(6)
                            }
                            Text(sub.url).font(.caption).foregroundColor(.secondary).lineLimit(1)
                            HStack(spacing: 10) {
                                Text(sub.typeText).font(.caption2).foregroundColor(.secondary)
                                if !sub.branch.isEmpty { Text("分支：\(sub.branch)").font(.caption2).foregroundColor(.secondary) }
                                Text(sub.scheduleType == "interval" ? "间隔执行" : sub.schedule).font(.caption2).foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .leading) {
                        if sub.isRunning {
                            Button {
                                Task { await act(ids: [sub.id], op: { try await $0.stopSubscriptions([sub.id]) }, apply: { $0.status = 1 }) }
                            } label: { Label("停止", systemImage: "stop.circle") }.tint(.orange)
                        } else {
                            Button {
                                Task { await act(ids: [sub.id], op: { try await $0.runSubscriptions([sub.id]) }, apply: { $0.status = 0 }) }
                            } label: { Label("运行", systemImage: "play.circle") }.tint(.green)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await deleteSubsLocally([sub.id]) }
                        } label: { Label("删除", systemImage: "trash") }
                        Button {
                            editing = sub
                        } label: { Label("编辑", systemImage: "pencil") }
                        if sub.isEnabled {
                            Button {
                                Task { await act(ids: [sub.id], op: { try await $0.disableSubscriptions([sub.id]) }, apply: { $0.status = 2; $0.isDisabled = 1 }) }
                            } label: { Label("禁用", systemImage: "pause.circle") }
                        } else {
                            Button {
                                Task { await act(ids: [sub.id], op: { try await $0.enableSubscriptions([sub.id]) }, apply: { $0.status = 1; $0.isDisabled = 0 }) }
                            } label: { Label("启用", systemImage: "checkmark.circle") }
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle("订阅管理")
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
            SubscriptionEditView(sub: item) { await load() }
        }
        .sheet(isPresented: $showNew) {
            SubscriptionEditView(sub: nil) { await load() }
        }
        .overlay {
            if isLoading && subs.isEmpty { ProgressView() }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        if subs.isEmpty, let pid = appState.currentProfileID,
           let cached = CacheStore.load([SubscriptionItem].self, profileID: pid, key: "subscriptions") {
            subs = cached
        }
        isLoading = true
        defer { isLoading = false }
        do {
            subs = try await api.listSubscriptions().dedupedByID
            if let pid = appState.currentProfileID { CacheStore.save(subs, profileID: pid, key: "subscriptions") }
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    /// Remove locally first, inside the swipe transaction, then delete on
    /// the server. Awaiting the network first lets other reloads change the
    /// row count mid-animation, which crashes SwiftUI's list diffing.
    private func deleteSubsLocally(_ ids: [Int]) async {
        guard let api = appState.api else { return }
        let idSet = Set(ids)
        subs.removeAll { idSet.contains($0.id) }
        if let pid = appState.currentProfileID { CacheStore.save(subs, profileID: pid, key: "subscriptions") }
        do {
            try await api.deleteSubscriptions(ids)
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
            await load()
        }
    }

    /// Run the operation, then mutate the affected rows locally instead of
    /// reloading the whole list (a reload racing swipe animations crashes).
    private func act(ids: [Int], op: (APIClient) async throws -> Void, apply: (inout SubscriptionItem) -> Void) async {
        guard let api = appState.api else { return }
        do {
            try await op(api)
            let idSet = Set(ids)
            for i in subs.indices where idSet.contains(subs[i].id) { apply(&subs[i]) }
            if let pid = appState.currentProfileID { CacheStore.save(subs, profileID: pid, key: "subscriptions") }
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}

struct SubscriptionDetailView: View {
    @EnvironmentObject var appState: AppState
    @State var sub: SubscriptionItem
    var onChanged: () async -> Void = {}
    @State private var errorText: String? = nil
    @State private var isWorking = false

    init(sub: SubscriptionItem, onChanged: @escaping () async -> Void = {}) {
        _sub = State(initialValue: sub)
        self.onChanged = onChanged
    }

    var body: some View {
        List {
            Section("订阅") {
                LabeledContent("名称", value: sub.name)
                LabeledContent("别名", value: sub.alias)
                LabeledContent("类型", value: sub.typeText)
                LabeledContent("地址", value: sub.url)
                if !sub.branch.isEmpty { LabeledContent("分支", value: sub.branch) }
                LabeledContent("定时规则", value: sub.scheduleType == "interval" ? "间隔：\(sub.intervalSchedule?.value ?? 0) \(sub.intervalSchedule?.type ?? "")" : sub.schedule)
                if !sub.whitelist.isEmpty { LabeledContent("白名单", value: sub.whitelist) }
                if !sub.blacklist.isEmpty { LabeledContent("黑名单", value: sub.blacklist) }
                if !sub.dependences.isEmpty { LabeledContent("依赖文件", value: sub.dependences) }
                if !sub.extensions.isEmpty { LabeledContent("文件后缀", value: sub.extensions) }
                if !sub.subBefore.isEmpty { LabeledContent("前置命令", value: sub.subBefore) }
                if !sub.subAfter.isEmpty { LabeledContent("后置命令", value: sub.subAfter) }
            }
            Section("操作") {
                if sub.isRunning {
                    Button("停止", role: .destructive) { Task { await act({ try await $0.stopSubscriptions([sub.id]) }, apply: { sub.status = 1 }) } }
                } else {
                    Button("立即运行") { Task { await act({ try await $0.runSubscriptions([sub.id]) }, apply: { sub.status = 0 }) } }
                }
                if sub.isEnabled {
                    Button("禁用") { Task { await act({ try await $0.disableSubscriptions([sub.id]) }, apply: { sub.status = 2; sub.isDisabled = 1 }) } }
                } else {
                    Button("启用") { Task { await act({ try await $0.enableSubscriptions([sub.id]) }, apply: { sub.status = 1; sub.isDisabled = 0 }) } }
                }
            }
            Section {
                NavigationLink("查看日志") {
                    LogView(title: "订阅日志") {
                        guard let api = appState.api else { throw APIError.notLoggedIn }
                        return try await api.subscriptionLog(sub.id)
                    }
                }
            }
            if let errorText {
                Section { Text(errorText).foregroundColor(.red) }
            }
        }
        .navigationTitle(sub.name.isEmpty ? "订阅详情" : sub.name)
        .disabled(isWorking)
    }

    /// Run the action, then update the local copy immediately so the page
    /// reflects the change without going back to the list.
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

struct SubscriptionEditView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    var sub: SubscriptionItem?
    var onSaved: () async -> Void

    @State private var name = ""
    @State private var alias = ""
    @State private var url = ""
    @State private var type = "public-repo"
    @State private var branch = ""
    @State private var scheduleType = "crontab"
    @State private var schedule = "0 0 * * *"
    @State private var intervalType = "days"
    @State private var intervalValue = "1"
    @State private var whitelist = ""
    @State private var blacklist = ""
    @State private var dependences = ""
    @State private var extensions = ""
    @State private var subBefore = ""
    @State private var subAfter = ""
    @State private var pullType = "user-pwd"
    @State private var pullUsername = ""
    @State private var pullPassword = ""
    @State private var pullPrivateKey = ""
    @State private var autoAddCron = true
    @State private var autoDelCron = true
    @State private var errorText: String? = nil
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("基本") {
                    TextField("名称", text: $name)
                    TextField("别名", text: $alias)
                        .autocapitalization(.none).disableAutocorrection(true)
                    Picker("类型", selection: $type) {
                        Text("公开仓库").tag("public-repo")
                        Text("私有仓库").tag("private-repo")
                        Text("单文件").tag("file")
                    }
                    TextField("仓库地址 / 文件地址", text: $url)
                        .autocapitalization(.none).disableAutocorrection(true)
                        .keyboardType(.URL)
                    if type != "file" {
                        TextField("分支", text: $branch)
                            .autocapitalization(.none).disableAutocorrection(true)
                    }
                }
                if type == "private-repo" {
                    Section("拉取凭据") {
                        Picker("方式", selection: $pullType) {
                            Text("账号密码").tag("user-pwd")
                            Text("SSH 密钥").tag("ssh-key")
                        }
                        if pullType == "user-pwd" {
                            TextField("用户名", text: $pullUsername)
                                .autocapitalization(.none).disableAutocorrection(true)
                            SecureField("密码 / Token", text: $pullPassword)
                        } else {
                            TextField("私钥", text: $pullPrivateKey, axis: .vertical)
                                .autocapitalization(.none).disableAutocorrection(true)
                                .lineLimit(3...6)
                        }
                    }
                }
                Section("定时") {
                    Picker("方式", selection: $scheduleType) {
                        Text("Cron 表达式").tag("crontab")
                        Text("间隔").tag("interval")
                    }
                    .pickerStyle(.segmented)
                    if scheduleType == "crontab" {
                        TextField("定时规则，如 0 0 * * *", text: $schedule)
                            .autocapitalization(.none).disableAutocorrection(true)
                    } else {
                        HStack {
                            TextField("数值", text: $intervalValue).keyboardType(.numberPad)
                            Picker("单位", selection: $intervalType) {
                                Text("天").tag("days")
                                Text("小时").tag("hours")
                                Text("分钟").tag("minutes")
                                Text("秒").tag("seconds")
                            }
                        }
                    }
                }
                Section("过滤与文件") {
                    TextField("白名单（正则）", text: $whitelist)
                        .autocapitalization(.none).disableAutocorrection(true)
                    TextField("黑名单（正则）", text: $blacklist)
                        .autocapitalization(.none).disableAutocorrection(true)
                    TextField("依赖文件", text: $dependences)
                        .autocapitalization(.none).disableAutocorrection(true)
                    TextField("文件后缀，如 js|py", text: $extensions)
                        .autocapitalization(.none).disableAutocorrection(true)
                }
                Section("钩子") {
                    TextField("拉取前命令", text: $subBefore)
                        .autocapitalization(.none).disableAutocorrection(true)
                    TextField("拉取后命令", text: $subAfter)
                        .autocapitalization(.none).disableAutocorrection(true)
                    Toggle("自动添加任务", isOn: $autoAddCron)
                    Toggle("自动删除任务", isOn: $autoDelCron)
                }
                if let errorText {
                    Section { Text(errorText).foregroundColor(.red) }
                }
            }
            .navigationTitle(sub == nil ? "新建订阅" : "编辑订阅")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") { Task { await save() } }.disabled(isSaving)
                }
            }
            .onAppear {
                if let s = sub {
                    name = s.name; alias = s.alias; url = s.url; type = s.type; branch = s.branch
                    scheduleType = s.scheduleType; schedule = s.schedule
                    intervalType = s.intervalSchedule?.type ?? "days"
                    intervalValue = String(s.intervalSchedule?.value ?? 1)
                    whitelist = s.whitelist; blacklist = s.blacklist
                    dependences = s.dependences; extensions = s.extensions
                    subBefore = s.subBefore; subAfter = s.subAfter
                    pullType = s.pullType ?? "user-pwd"
                    pullUsername = s.pullOption?.username ?? ""
                    pullPassword = s.pullOption?.password ?? ""
                    pullPrivateKey = s.pullOption?.privateKey ?? ""
                    autoAddCron = s.autoAddCron ?? true
                    autoDelCron = s.autoDelCron ?? true
                }
            }
        }
    }

    private func save() async {
        guard let api = appState.api else { return }
        isSaving = true
        defer { isSaving = false }
        var pullOption: PullOption? = nil
        if type == "private-repo" {
            pullOption = PullOption(username: pullUsername, password: pullPassword, privateKey: pullPrivateKey)
        }
        let payload = SubscriptionPayload(
            id: sub?.id, name: name, url: url, schedule: schedule,
            scheduleType: scheduleType,
            intervalSchedule: scheduleType == "interval" ? IntervalSchedule(type: intervalType, value: Int(intervalValue) ?? 1) : nil,
            type: type, branch: branch, whitelist: whitelist, blacklist: blacklist,
            dependences: dependences, extensions: extensions,
            subBefore: subBefore, subAfter: subAfter,
            pullType: type == "private-repo" ? pullType : nil,
            pullOption: pullOption, alias: alias,
            autoAddCron: autoAddCron, autoDelCron: autoDelCron)
        do {
            if sub == nil { try await api.createSubscription(payload) }
            else { try await api.updateSubscription(payload) }
            await onSaved()
            dismiss()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}
