import SwiftUI

/// Runs a script via PUT /scripts/run (which executes a .swap copy of
/// the supplied content) and streams its output from the panel's
/// SockJS broadcast channel, like the web panel's run modal. The
/// server sends no end-of-run signal, so the user stops or closes
/// manually; 停止 calls /scripts/stop with the pid.
struct ScriptRunView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    var node: ScriptNode
    /// Supplies the code to run: editor content, or the saved file.
    var contentProvider: () async throws -> String

    @State private var output = ""
    @State private var statusText = "连接中…"
    @State private var pid: Int? = nil
    @State private var isRunning = false
    @State private var sock: SockJSClient? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text(statusText).font(.caption).foregroundColor(.secondary)
                    Spacer()
                    if let pid {
                        Text("PID \(pid)").font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(8)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(output.isEmpty ? "（等待输出…）" : output)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .textSelection(.enabled)
                        Color.clear.frame(height: 1).id("runBottom")
                    }
                    .onChange(of: output) { _ in
                        proxy.scrollTo("runBottom", anchor: .bottom)
                    }
                }
            }
            .navigationTitle("运行：\(node.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isRunning {
                        Button("停止", role: .destructive) { Task { await stop() } }
                    }
                }
            }
            .task { await start() }
            .onDisappear { sock?.disconnect() }
        }
    }

    private func start() async {
        guard let api = appState.api else {
            statusText = "尚未登录"
            return
        }
        // Connect first so early output isn't missed.
        var connected = false
        if let token = try? await api.currentToken(), let url = api.webSocketURL(token: token) {
            let client = SockJSClient()
            client.onMessage = { raw in
                guard let data = raw.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (obj["type"] as? String) == "manuallyRunScript",
                      let msg = obj["message"] as? String else { return }
                DispatchQueue.main.async {
                    output += msg
                    if output.count > 600_000 { output = String(output.suffix(600_000)) }
                }
            }
            client.onClose = { _ in
                DispatchQueue.main.async {
                    if isRunning { statusText = "输出连接已断开" }
                }
            }
            client.connect(url: url, session: api.urlSession)
            sock = client
            connected = true
        }
        do {
            let content = try await contentProvider()
            let newPid = try await api.runScript(
                ScriptRefPayload(filename: node.filename, path: node.path, content: content))
            pid = newPid
            isRunning = true
            statusText = connected
                ? "运行中，输出实时推送（跑完不会自动提示，可手动停止或关闭）"
                : "已启动，但输出连接失败（当前登录方式可能不支持实时输出）"
        } catch {
            if !error.isCancellation {
                statusText = "启动失败：\(error.localizedDescription)"
            }
        }
    }

    private func stop() async {
        guard let api = appState.api else { return }
        do {
            try await api.stopScript(
                ScriptRefPayload(filename: node.filename, path: node.path, pid: pid))
            isRunning = false
            statusText = "已停止"
        } catch {
            if !error.isCancellation {
                statusText = "停止失败：\(error.localizedDescription)"
            }
        }
    }
}
