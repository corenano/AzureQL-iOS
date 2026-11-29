import SwiftUI
import UniformTypeIdentifiers

struct LoginView: View {
    @EnvironmentObject var appState: AppState
    @State private var twoFactorCode = ""
    @State private var isLoggingIn = false
    @State private var showSetup = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()
                Image(systemName: "server.rack")
                    .font(.system(size: 56))
                    .foregroundColor(.accentColor)
                Text("AzureQL")
                    .font(.largeTitle.bold())
                Text("青龙面板客户端")
                    .foregroundColor(.secondary)

                if let p = appState.currentProfile {
                    VStack(spacing: 6) {
                        Text(p.displayName).font(.headline)
                        Text(p.baseURL).font(.subheadline).foregroundColor(.secondary)
                        Text(p.authMode == .password ? "账号密码登录" : "OpenAPI 密钥登录")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }

                if appState.needsTwoFactor {
                    VStack(spacing: 12) {
                        Text("请输入两步验证代码")
                            .font(.subheadline)
                        TextField("6 位验证码", text: $twoFactorCode)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 220)
                    }
                }

                if let err = appState.loginError {
                    Text(err)
                        .font(.subheadline)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                Button {
                    Task { await doLogin() }
                } label: {
                    if isLoggingIn {
                        ProgressView()
                    } else {
                        Text(appState.needsTwoFactor ? "验证并登录" : "登录")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoggingIn)
                .padding(.horizontal, 40)

                if appState.profiles.count > 1 {
                    Menu("切换服务器") {
                        ForEach(appState.profiles) { p in
                            Button(p.displayName) {
                                Task { await appState.switchTo(p) }
                            }
                        }
                    }
                }

                Button("服务器设置") { showSetup = true }
                    .font(.subheadline)

                Spacer()
            }
            .padding()
            .sheet(isPresented: $showSetup) {
                ServerSetupView(isFirstRun: false)
            }
        }
    }

    private func doLogin() async {
        isLoggingIn = true
        defer { isLoggingIn = false }
        await appState.attemptLogin(twoFactorCode: appState.needsTwoFactor ? twoFactorCode : nil)
    }
}

// MARK: - Server setup / profile editor

struct ServerSetupView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    var isFirstRun: Bool

    @State private var editing: ServerProfile? = nil
    @State private var showEditor = false

    var body: some View {
        NavigationStack {
            List {
                if appState.profiles.isEmpty {
                    Text("还没有服务器，点右上角添加。")
                        .foregroundColor(.secondary)
                }
                ForEach(appState.profiles) { p in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.displayName).font(.headline)
                            Text(p.baseURL).font(.caption).foregroundColor(.secondary)
                            Text(p.authMode == .password ? "账号密码" : "OpenAPI 密钥")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        if p.id == appState.currentProfileID {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Task {
                            await appState.switchTo(p)
                            if !isFirstRun { dismiss() }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            appState.deleteProfile(p)
                        } label: { Label("删除", systemImage: "trash") }
                        Button {
                            editing = p
                            showEditor = true
                        } label: { Label("编辑", systemImage: "pencil") }
                    }
                }
            }
            .navigationTitle("服务器")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        editing = ServerProfile()
                        showEditor = true
                    } label: { Image(systemName: "plus") }
                }
                if !isFirstRun {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .sheet(isPresented: $showEditor) {
                if let e = editing {
                    ProfileEditorView(profile: e, isNew: !appState.profiles.contains { $0.id == e.id }) { saved in
                        if saved && isFirstRun {
                            Task { await appState.attemptLogin() }
                        }
                    }
                }
            }
        }
    }
}

struct ProfileEditorView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    var isNew: Bool
    var onDone: (Bool) -> Void

    @State private var profile: ServerProfile
    @State private var password = ""
    @State private var clientSecret = ""
    @State private var certPassword = ""
    @State private var showCertPicker = false
    @State private var showCAPicker = false
    @State private var pendingCertData: Data? = nil
    @State private var pendingCAData: Data? = nil
    @State private var errorText: String? = nil

    init(profile: ServerProfile, isNew: Bool, onDone: @escaping (Bool) -> Void) {
        _profile = State(initialValue: profile)
        self.isNew = isNew
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("名称（可选）", text: $profile.name)
                    TextField("地址，如 https://ql.example.com:5700", text: $profile.baseURL)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                Section("登录方式") {
                    Picker("方式", selection: $profile.authMode) {
                        Text("账号密码").tag(AuthMode.password)
                        Text("OpenAPI 密钥").tag(AuthMode.openAPI)
                    }
                    .pickerStyle(.segmented)
                    if profile.authMode == .password {
                        TextField("用户名", text: $profile.username)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                        SecureField(isNew ? "密码" : "密码（留空不修改）", text: $password)
                    } else {
                        TextField("Client ID", text: $profile.clientID)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                        SecureField(isNew ? "Client Secret" : "Client Secret（留空不修改）", text: $clientSecret)
                    }
                }
                Section("安全（可选）") {
                    Toggle("mTLS 客户端证书", isOn: $profile.useMTLS)
                    if profile.useMTLS {
                        HStack {
                            Text(profile.certName.isEmpty ? "未导入证书" : profile.certName)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("导入 .p12") { showCertPicker = true }
                        }
                        SecureField("证书密码", text: $certPassword)
                    }
                    Toggle("私有 CA", isOn: $profile.usePrivateCA)
                    if profile.usePrivateCA {
                        HStack {
                            Text(profile.caName.isEmpty ? "未导入 CA" : profile.caName)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("导入 CA 证书") { showCAPicker = true }
                        }
                    }
                }
                if let errorText {
                    Section { Text(errorText).foregroundColor(.red) }
                }
            }
            .navigationTitle(isNew ? "添加服务器" : "编辑服务器")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") { save() }
                }
            }
            .fileImporter(isPresented: $showCertPicker, allowedContentTypes: [UTType(filenameExtension: "p12") ?? .data, .data]) { result in
                if case .success(let url) = result, let data = readFile(url) {
                    pendingCertData = data
                    profile.certName = url.lastPathComponent
                }
            }
            .fileImporter(isPresented: $showCAPicker, allowedContentTypes: [.data, UTType(filenameExtension: "pem") ?? .data, UTType(filenameExtension: "crt") ?? .data, UTType(filenameExtension: "cer") ?? .data]) { result in
                if case .success(let url) = result, let data = readFile(url) {
                    pendingCAData = data
                    profile.caName = url.lastPathComponent
                }
            }
        }
    }

    private func readFile(_ url: URL) -> Data? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try? Data(contentsOf: url)
    }

    private func save() {
        if profile.baseURL.trimmingCharacters(in: .whitespaces).isEmpty {
            errorText = "请填写服务器地址"
            return
        }
        if profile.useMTLS, let data = pendingCertData {
            if !TLSManager.validatePKCS12(data: data, password: certPassword) {
                errorText = "证书密码不正确或文件损坏"
                return
            }
            try? TLSManager.shared.importCert(data: data, profileID: profile.id)
        }
        if profile.usePrivateCA, let data = pendingCAData {
            try? TLSManager.shared.importCA(data: data, profileID: profile.id)
        }
        if isNew {
            appState.addProfile(profile, password: password, clientSecret: clientSecret, certPassword: certPassword)
            Task { await appState.switchTo(profile) }
        } else {
            appState.updateProfile(profile,
                                   password: password.isEmpty ? nil : password,
                                   clientSecret: clientSecret.isEmpty ? nil : clientSecret,
                                   certPassword: certPassword.isEmpty ? nil : certPassword)
        }
        onDone(true)
        dismiss()
    }
}
