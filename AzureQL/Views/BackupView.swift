import SwiftUI
import UniformTypeIdentifiers

struct BackupView: View {
    @EnvironmentObject var appState: AppState
    @State private var destination = "local"   // local / webdav / s3
    @State private var localBackups: [BackupMeta] = []
    @State private var remoteBackups: [BackupMeta] = []
    @State private var message: String? = nil
    @State private var errorText: String? = nil
    @State private var isWorking = false
    @State private var showImportPicker = false

    @AppStorage("backup.webdav.url") private var webdavURL = ""
    @AppStorage("backup.webdav.username") private var webdavUsername = ""
    @AppStorage("backup.webdav.path") private var webdavPath = "/qinglong-backup"
    @State private var webdavPassword = ""

    @AppStorage("backup.s3.endpoint") private var s3Endpoint = ""
    @AppStorage("backup.s3.region") private var s3Region = "us-east-1"
    @AppStorage("backup.s3.bucket") private var s3Bucket = ""
    @AppStorage("backup.s3.accessKey") private var s3AccessKey = ""
    @AppStorage("backup.s3.prefix") private var s3Prefix = "qinglong-backup/"
    @AppStorage("backup.s3.pathStyle") private var s3PathStyle = false
    @State private var s3Secret = ""

    var body: some View {
        Form {
            Section("备份目标") {
                Picker("目标", selection: $destination) {
                    Text("本机").tag("local")
                    Text("WebDAV").tag("webdav")
                    Text("S3").tag("s3")
                }
                .pickerStyle(.segmented)
                Button("立即备份面板数据") { Task { await backup() } }
                    .disabled(isWorking)
                Button("从文件导入恢复") { showImportPicker = true }
                    .disabled(isWorking)
            }

            if destination == "webdav" {
                Section("WebDAV 设置") {
                    TextField("地址，如 https://dav.example.com", text: $webdavURL)
                        .autocapitalization(.none).keyboardType(.URL)
                    TextField("用户名", text: $webdavUsername).autocapitalization(.none)
                    SecureField("密码（留空用已保存）", text: $webdavPassword)
                    TextField("目录", text: $webdavPath).autocapitalization(.none)
                    Button("刷新远程列表") { Task { await listRemote() } }
                }
            }
            if destination == "s3" {
                Section("S3 设置") {
                    TextField("Endpoint（留空用 AWS）", text: $s3Endpoint)
                        .autocapitalization(.none).keyboardType(.URL)
                    TextField("Region", text: $s3Region).autocapitalization(.none)
                    TextField("Bucket", text: $s3Bucket).autocapitalization(.none)
                    TextField("Access Key", text: $s3AccessKey).autocapitalization(.none)
                    SecureField("Secret Key（留空用已保存）", text: $s3Secret)
                    TextField("前缀", text: $s3Prefix).autocapitalization(.none)
                    Toggle("Path-Style 寻址", isOn: $s3PathStyle)
                    Button("刷新远程列表") { Task { await listRemote() } }
                }
            }

            Section("本机备份") {
                if localBackups.isEmpty {
                    Text("暂无本机备份").foregroundColor(.secondary)
                }
                ForEach(localBackups) { b in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(b.name).font(.subheadline).lineLimit(1)
                            Text("\(b.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(formatBytes(Double(b.size)))")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("恢复") { Task { await restoreLocal(b) } }
                            .font(.caption)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            LocalBackupStore.delete(name: b.name)
                            refreshLocal()
                        } label: { Label("删除", systemImage: "trash") }
                    }
                }
            }

            if destination != "local" {
                Section("远程备份") {
                    if remoteBackups.isEmpty {
                        Text("暂无（点上方刷新）").foregroundColor(.secondary)
                    }
                    ForEach(remoteBackups) { b in
                        HStack {
                            Text(b.name).font(.subheadline).lineLimit(1)
                            Spacer()
                            Button("恢复") { Task { await restoreRemote(b) } }
                                .font(.caption)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await deleteRemote(b) }
                            } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                }
            }

            if let message {
                Section { Text(message).foregroundColor(.green) }
            }
            if let errorText {
                Section { Text(errorText).foregroundColor(.red) }
            }
        }
        .navigationTitle("备份与恢复")
        .overlay {
            if isWorking { ProgressView() }
        }
        .onAppear { refreshLocal() }
        .fileImporter(isPresented: $showImportPicker, allowedContentTypes: [.gzip, .zip, .data]) { result in
            if case .success(let url) = result {
                Task { await importFile(url) }
            }
        }
    }

    private func refreshLocal() {
        localBackups = LocalBackupStore.list()
    }

    private func backupName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "qinglong-backup-\(f.string(from: Date())).tgz"
    }

    private func webdavClient() -> WebDAVClient {
        if !webdavPassword.isEmpty {
            KeychainStore.set(webdavPassword, for: KeychainStore.webdavPasswordKey())
        }
        let pwd = webdavPassword.isEmpty ? (KeychainStore.get(KeychainStore.webdavPasswordKey()) ?? "") : webdavPassword
        return WebDAVClient(config: WebDAVConfig(url: webdavURL, username: webdavUsername, password: "", path: webdavPath), password: pwd)
    }

    private func s3Client() -> S3Client {
        if !s3Secret.isEmpty {
            KeychainStore.set(s3Secret, for: KeychainStore.s3SecretKey())
        }
        let secret = s3Secret.isEmpty ? (KeychainStore.get(KeychainStore.s3SecretKey()) ?? "") : s3Secret
        return S3Client(config: S3Config(endpoint: s3Endpoint, region: s3Region, bucket: s3Bucket,
                                         accessKey: s3AccessKey, secretKey: "", prefix: s3Prefix,
                                         usePathStyle: s3PathStyle), secretKey: secret)
    }

    private func backup() async {
        guard let api = appState.api else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let data = try await api.exportData()
            let name = backupName()
            switch destination {
            case "webdav":
                try await webdavClient().upload(data: data, filename: name)
                message = "已备份到 WebDAV：\(name)"
                await listRemote()
            case "s3":
                try await s3Client().upload(data: data, filename: name)
                message = "已备份到 S3：\(name)"
                await listRemote()
            default:
                _ = try LocalBackupStore.save(data: data, name: name)
                message = "已备份到本机：\(name)"
                refreshLocal()
            }
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func listRemote() async {
        do {
            if destination == "webdav" {
                remoteBackups = try await webdavClient().list()
            } else if destination == "s3" {
                remoteBackups = try await s3Client().list()
            }
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func restoreLocal(_ b: BackupMeta) async {
        guard let api = appState.api else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let data = try LocalBackupStore.read(name: b.name)
            try await api.importData(data, filename: b.name)
            await api.reloadData()
            message = "已从 \(b.name) 恢复，面板正在重启，稍后重新进入"
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func restoreRemote(_ b: BackupMeta) async {
        guard let api = appState.api else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let data: Data
            if destination == "webdav" {
                data = try await webdavClient().download(filename: b.name)
            } else {
                data = try await s3Client().download(filename: b.name)
            }
            try await api.importData(data, filename: b.name)
            await api.reloadData()
            message = "已从 \(b.name) 恢复，面板正在重启，稍后重新进入"
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func deleteRemote(_ b: BackupMeta) async {
        do {
            if destination == "webdav" {
                try await webdavClient().delete(filename: b.name)
            } else {
                try await s3Client().delete(filename: b.name)
            }
            await listRemote()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }

    private func importFile(_ url: URL) async {
        guard let api = appState.api else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        isWorking = true
        defer { isWorking = false }
        do {
            let data = try Data(contentsOf: url)
            try await api.importData(data, filename: url.lastPathComponent)
            await api.reloadData()
            message = "已从文件恢复，面板正在重启，稍后重新进入"
            errorText = nil
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
    }
}
