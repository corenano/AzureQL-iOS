import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var theme: ThemeSettings
    @State private var userInfo: UserInfo? = nil
    @State private var systemInfo: SystemInfo? = nil
    @State private var showServers = false

    var body: some View {
        List {
            Section("服务器") {
                if let p = appState.currentProfile {
                    HStack {
                        Image(systemName: "server.rack")
                        VStack(alignment: .leading) {
                            Text(p.displayName).font(.subheadline)
                            Text(p.baseURL).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                Button("管理服务器 / 切换账户") { showServers = true }
            }

            Section("账户") {
                NavigationLink("用户信息与密码") { UserSettingsView() }
                NavigationLink("两步验证") { TwoFactorView() }
                NavigationLink("登录日志") { LoginLogsView() }
            }

            Section("通知") {
                NavigationLink("通知渠道") { NotificationSettingsView() }
                NavigationLink("发送测试通知") { NotifyTestView() }
            }

            Section("系统") {
                NavigationLink("系统设置") { SystemConfigView() }
                NavigationLink("命令执行") { CommandView() }
                if let info = systemInfo {
                    LabeledContent("面板版本", value: info.version ?? "-")
                }
            }

            Section("外观") {
                Picker("主题色", selection: $theme.accentName) {
                    ForEach(accentOptions, id: \.key) { opt in
                        Text(opt.label).tag(opt.key)
                    }
                }
                Picker("深色模式", selection: $theme.schemeName) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
            }

            Section {
                Button("退出登录", role: .destructive) {
                    Task { await appState.logout() }
                }
            }
        }
        .navigationTitle("设置")
        .sheet(isPresented: $showServers) {
            ServerSetupView(isFirstRun: false)
        }
        .task {
            if let api = appState.api {
                userInfo = try? await api.userInfo()
                systemInfo = try? await api.systemInfo()
            }
        }
    }
}

// MARK: - User settings

struct UserSettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var info: UserInfo? = nil
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var message: String? = nil
    @State private var errorText: String? = nil

    var body: some View {
        Form {
            Section("用户信息") {
                LabeledContent("用户名", value: info?.username ?? "-")
                LabeledContent("两步验证", value: (info?.twoFactorActivated ?? false) ? "已开启" : "未开启")
            }
            Section("修改密码") {
                SecureField("新密码", text: $newPassword)
                SecureField("确认新密码", text: $confirmPassword)
                Button("修改密码") { Task { await changePassword() } }
            }
            if let message {
                Section { Text(message).foregroundColor(.green) }
            }
            if let errorText {
                Section { Text(errorText).foregroundColor(.red) }
            }
        }
        .navigationTitle("用户信息")
        .task {
            if let api = appState.api { info = try? await api.userInfo() }
        }
    }

    private func changePassword() async {
        guard let api = appState.api else { return }
        if newPassword.isEmpty || newPassword != confirmPassword {
            errorText = "两次输入的密码不一致"
            return
        }
        do {
            try await api.updatePassword(newPassword: newPassword)
            if let pid = appState.currentProfileID {
                KeychainStore.set(newPassword, for: KeychainStore.passwordKey(pid))
            }
            message = "密码已修改"
            errorText = nil
            newPassword = ""
            confirmPassword = ""
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Two-factor management

struct TwoFactorView: View {
    @EnvironmentObject var appState: AppState
    @State private var info: UserInfo? = nil
    @State private var initInfo: TwoFactorInit? = nil
    @State private var code = ""
    @State private var message: String? = nil
    @State private var errorText: String? = nil

    var body: some View {
        Form {
            Section("状态") {
                LabeledContent("两步验证", value: (info?.twoFactorActivated ?? false) ? "已开启" : "未开启")
            }
            if info?.twoFactorActivated == true {
                Section("关闭两步验证") {
                    TextField("6 位验证码", text: $code).keyboardType(.numberPad)
                    Button("关闭", role: .destructive) { Task { await deactivate() } }
                }
            } else {
                Section("开启两步验证") {
                    if let initInfo {
                        if let secret = initInfo.secret {
                            Text("密钥：\(secret)").font(.caption).textSelection(.enabled)
                        }
                        if let url = initInfo.url {
                            Text(url).font(.caption2).foregroundColor(.secondary).textSelection(.enabled)
                        }
                        Text("用验证器 App 扫描/输入密钥后，填入验证码确认。").font(.caption).foregroundColor(.secondary)
                    } else {
                        Button("生成密钥") { Task { await generate() } }
                    }
                    TextField("6 位验证码", text: $code).keyboardType(.numberPad)
                    Button("确认开启") { Task { await activate() } }
                }
            }
            if let message {
                Section { Text(message).foregroundColor(.green) }
            }
            if let errorText {
                Section { Text(errorText).foregroundColor(.red) }
            }
        }
        .navigationTitle("两步验证")
        .task {
            if let api = appState.api { info = try? await api.userInfo() }
        }
    }

    private func generate() async {
        guard let api = appState.api else { return }
        do {
            initInfo = try await api.twoFactorInit()
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func activate() async {
        guard let api = appState.api else { return }
        do {
            try await api.twoFactorActive(code: code)
            message = "两步验证已开启"
            info = try? await api.userInfo()
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func deactivate() async {
        guard let api = appState.api else { return }
        do {
            try await api.twoFactorDeactive(code: code)
            message = "两步验证已关闭"
            info = try? await api.userInfo()
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Login logs

struct LoginLogsView: View {
    @EnvironmentObject var appState: AppState
    @State private var logs: [LoginLogItem] = []
    @State private var errorText: String? = nil

    var body: some View {
        List {
            if let errorText {
                Text(errorText).foregroundColor(.red)
            }
            ForEach(logs, id: \.uniqueID) { log in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(log.ip ?? "-").font(.subheadline)
                        Spacer()
                        Text(log.status == 1 ? "成功" : "失败")
                            .font(.caption2)
                            .foregroundColor(log.status == 1 ? .green : .red)
                    }
                    Text([log.address, log.platform, log.createdAt].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("登录日志")
        .task {
            guard let api = appState.api else { return }
            do {
                logs = try await api.loginLogs()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

// MARK: - Notification settings

struct NotificationSettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var config = NotificationConfig()
    @State private var message: String? = nil
    @State private var errorText: String? = nil
    @State private var isLoading = true

    var body: some View {
        Form {
            Section("通知渠道") {
                Picker("类型", selection: $config.type) {
                    ForEach(notificationTypes, id: \.key) { t in
                        Text(t.label).tag(t.key)
                    }
                }
            }
            channelFields
            Section {
                Button("保存") { Task { await save() } }
            }
            if let message {
                Section { Text(message).foregroundColor(.green) }
            }
            if let errorText {
                Section { Text(errorText).foregroundColor(.red) }
            }
        }
        .navigationTitle("通知渠道")
        .overlay {
            if isLoading { ProgressView() }
        }
        .task {
            guard let api = appState.api else { return }
            do {
                config = try await api.notificationConfig()
            } catch {
                errorText = error.localizedDescription
            }
            isLoading = false
        }
    }

    @ViewBuilder
    private var channelFields: some View {
        switch config.type {
        case "gotify":
            Section("Gotify") {
                TextField("服务器地址", text: binding(\.gotifyUrl)).autocapitalization(.none)
                TextField("Token", text: binding(\.gotifyToken)).autocapitalization(.none)
            }
        case "goCqHttpBot":
            Section("go-cqhttp") {
                TextField("地址", text: binding(\.goCqHttpBotUrl)).autocapitalization(.none)
                TextField("Token", text: binding(\.goCqHttpBotToken)).autocapitalization(.none)
                TextField("QQ 号", text: binding(\.goCqHttpBotQq)).keyboardType(.numberPad)
            }
        case "serverChan":
            Section("Server酱") {
                TextField("SendKey", text: binding(\.serverChanKey)).autocapitalization(.none)
            }
        case "pushDeer":
            Section("PushDeer") {
                TextField("PushKey", text: binding(\.pushDeerKey)).autocapitalization(.none)
                TextField("自建地址（可选）", text: binding(\.pushDeerUrl)).autocapitalization(.none)
            }
        case "bark":
            Section("Bark") {
                TextField("推送地址（含 Key）", text: binding(\.barkPush)).autocapitalization(.none)
                TextField("图标 URL", text: binding(\.barkIcon)).autocapitalization(.none)
                TextField("分组", text: binding(\.barkGroup))
                TextField("级别", text: binding(\.barkLevel))
            }
        case "chat":
            Section("Chat") {
                TextField("地址", text: binding(\.chatUrl)).autocapitalization(.none)
                TextField("Token", text: binding(\.chatToken)).autocapitalization(.none)
            }
        case "telegramBot":
            Section("Telegram") {
                TextField("Bot Token", text: binding(\.telegramBotToken)).autocapitalization(.none)
                TextField("User ID", text: binding(\.telegramBotUserId))
                TextField("代理（可选）", text: binding(\.telegramBotProxy)).autocapitalization(.none)
                TextField("API Host（可选）", text: binding(\.telegramBotApiHost)).autocapitalization(.none)
            }
        case "dingtalkBot":
            Section("钉钉机器人") {
                TextField("Token", text: binding(\.dingtalkBotToken)).autocapitalization(.none)
                TextField("Secret", text: binding(\.dingtalkBotSecret)).autocapitalization(.none)
            }
        case "weWorkBot":
            Section("企业微信机器人") {
                TextField("Key", text: binding(\.weWorkBotKey)).autocapitalization(.none)
            }
        case "weWorkApp":
            Section("企业微信应用") {
                TextField("Key（corpid,corpsecret,touser,agentid,msgtype）", text: binding(\.weWorkAppKey)).autocapitalization(.none)
            }
        case "aibotk":
            Section("智能微秘书") {
                TextField("Key", text: binding(\.aibotkKey)).autocapitalization(.none)
                TextField("类型", text: binding(\.aibotkType))
                TextField("名称", text: binding(\.aibotkName))
            }
        default:
            EmptyView()
        }
    }

    private func binding(_ keyPath: WritableKeyPath<NotificationConfig, String?>) -> Binding<String> {
        Binding(get: { config[keyPath: keyPath] ?? "" }, set: { config[keyPath: keyPath] = $0 })
    }

    private func save() async {
        guard let api = appState.api else { return }
        do {
            try await api.updateNotificationConfig(config)
            message = "已保存"
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}

struct NotifyTestView: View {
    @EnvironmentObject var appState: AppState
    @State private var title = "AzureQL 测试通知"
    @State private var content = "这是一条测试通知"
    @State private var message: String? = nil
    @State private var errorText: String? = nil

    var body: some View {
        Form {
            Section("通知内容") {
                TextField("标题", text: $title)
                TextField("内容", text: $content, axis: .vertical).lineLimit(2...5)
            }
            Section {
                Button("发送") { Task { await send() } }
            }
            if let message {
                Section { Text(message).foregroundColor(.green) }
            }
            if let errorText {
                Section { Text(errorText).foregroundColor(.red) }
            }
        }
        .navigationTitle("发送测试通知")
    }

    private func send() async {
        guard let api = appState.api else { return }
        do {
            try await api.sendNotify(title: title, content: content)
            message = "发送成功"
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - System config & command

struct SystemConfigView: View {
    @EnvironmentObject var appState: AppState
    @State private var config = SystemConfig()
    @State private var message: String? = nil
    @State private var errorText: String? = nil
    @State private var isLoading = true

    var body: some View {
        Form {
            Section("面板") {
                TextField("面板标题", text: binding(\.panelTitle))
                TextField("语言", text: binding(\.lang))
                TextField("时区", text: binding(\.timezone)).autocapitalization(.none)
            }
            Section("并发与保留") {
                intField("最大并发", \.maxConcurrent)
                intField("任务并发", \.cronConcurrency)
                intField("日志清理频率（天）", \.logRemoveFrequency)
                intField("运行实例保留（天）", \.runningInstanceRetentionDays)
            }
            Section("SSH") {
                TextField("全局 SSH Key", text: binding(\.globalSshKey), axis: .vertical)
                    .autocapitalization(.none).disableAutocorrection(true)
                    .lineLimit(2...5)
            }
            Section {
                Button("保存") { Task { await save() } }
            }
            if let message {
                Section { Text(message).foregroundColor(.green) }
            }
            if let errorText {
                Section { Text(errorText).foregroundColor(.red) }
            }
        }
        .navigationTitle("系统设置")
        .overlay {
            if isLoading { ProgressView() }
        }
        .task {
            guard let api = appState.api else { return }
            do {
                config = try await api.systemConfig()
            } catch {
                errorText = error.localizedDescription
            }
            isLoading = false
        }
    }

    private func binding(_ keyPath: WritableKeyPath<SystemConfig, String?>) -> Binding<String> {
        Binding(get: { config[keyPath: keyPath] ?? "" }, set: { config[keyPath: keyPath] = $0 })
    }

    private func intField(_ label: String, _ keyPath: WritableKeyPath<SystemConfig, Int?>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("", text: Binding(
                get: { config[keyPath: keyPath].map(String.init) ?? "" },
                set: { config[keyPath: keyPath] = Int($0) }))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
        }
    }

    private func save() async {
        guard let api = appState.api else { return }
        do {
            try await api.updateSystemConfig(config)
            message = "已保存"
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}

struct CommandView: View {
    @EnvironmentObject var appState: AppState
    @State private var command = ""
    @State private var output = ""
    @State private var isRunning = false
    @State private var errorText: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("输入命令，如 ql repo ...", text: $command)
                    .textFieldStyle(.roundedBorder)
                    .autocapitalization(.none).disableAutocorrection(true)
                Button("执行") { Task { await run() } }
                    .disabled(isRunning || command.isEmpty)
            }
            .padding(8)
            Divider()
            if let errorText {
                Text(errorText).foregroundColor(.red).padding(.horizontal)
            }
            ScrollView {
                Text(output.isEmpty ? "（无输出）" : output)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("命令执行")
    }

    private func run() async {
        guard let api = appState.api else { return }
        isRunning = true
        defer { isRunning = false }
        do {
            output = try await api.runCommand(command)
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}
