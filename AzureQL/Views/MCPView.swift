import SwiftUI

struct MCPView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var server = MCPServer.shared
    @State private var showAddAgent = false
    @State private var newAgentName = ""
    @State private var newAgentReadOnly = true
    @State private var portText = "8765"
    @State private var createdToken: String? = nil

    var body: some View {
        Form {
            Section("服务") {
                HStack {
                    Text("状态")
                    Spacer()
                    Text(server.isRunning ? "运行中" : "已停止")
                        .foregroundColor(server.isRunning ? .green : .secondary)
                }
                HStack {
                    Text("端口")
                    Spacer()
                    TextField("端口", text: $portText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                }
                Toggle("允许局域网访问（默认仅本机回环）", isOn: $server.lanEnabled)
                if server.isRunning {
                    Button("停止服务", role: .destructive) { server.stop() }
                } else {
                    Button("启动服务") {
                        server.port = Int(portText) ?? 8765
                        server.api = appState.api
                        server.start()
                    }
                }
                Text("Agent 通过 POST /mcp 调用（JSON-RPC 2.0），需在请求头带 Authorization: Bearer <令牌>。令牌仅存 SHA-256 哈希、创建时只显示一次；写入操作需两步确认。iOS 上服务仅在 App 前台存活，请勿暴露到公网。")
                    .font(.caption).foregroundColor(.secondary)
                if let err = server.lastError {
                    Text(err).foregroundColor(.red).font(.caption)
                }
            }

            Section("Agent 授权") {
                if server.agents.isEmpty {
                    Text("暂无 Agent，点右上角添加。").foregroundColor(.secondary)
                }
                ForEach(server.agents) { agent in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(agent.name).font(.subheadline.weight(.medium))
                            Spacer()
                            Text(agent.readOnly ? "只读" : "可写")
                                .font(.caption2)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background((agent.readOnly ? Color.blue : Color.orange).opacity(0.15))
                                .foregroundColor(agent.readOnly ? .blue : .orange)
                                .cornerRadius(6)
                        }
                        Text("令牌哈希：\(String(agent.tokenHash.prefix(12)))…").font(.caption2).foregroundColor(.secondary).lineLimit(1)
                        HStack(spacing: 16) {
                            Toggle("启用", isOn: Binding(
                                get: { agent.enabled },
                                set: { var a = agent; a.enabled = $0; server.updateAgent(a) }))
                                .font(.caption)
                            Toggle("只读", isOn: Binding(
                                get: { agent.readOnly },
                                set: { var a = agent; a.readOnly = $0; server.updateAgent(a) }))
                                .font(.caption)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            server.removeAgent(agent)
                        } label: { Label("删除", systemImage: "trash") }
                    }
                }
            }

            Section("审计日志") {
                if server.auditLog.isEmpty {
                    Text("暂无记录").foregroundColor(.secondary)
                }
                ForEach(server.auditLog.prefix(50)) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(entry.agent).font(.subheadline)
                            Spacer()
                            Text(entry.allowed ? "允许" : "拒绝")
                                .font(.caption2)
                                .foregroundColor(entry.allowed ? .green : .red)
                        }
                        Text("\(entry.tool) · \(entry.detail)").font(.caption).foregroundColor(.secondary).lineLimit(2)
                        Text(entry.time.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2).foregroundColor(.secondary)
                    }
                }
                if !server.auditLog.isEmpty {
                    Button("清空日志", role: .destructive) { server.clearAudit() }
                }
            }
        }
        .navigationTitle("MCP 服务")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showAddAgent = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showAddAgent) {
            NavigationStack {
                Form {
                    Section("新 Agent") {
                        TextField("名称", text: $newAgentName)
                        Toggle("只读权限", isOn: $newAgentReadOnly)
                    }
                }
                .navigationTitle("添加 Agent")
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) { Button("取消") { showAddAgent = false } }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("添加") {
                            createdToken = server.addAgent(
                                name: newAgentName.isEmpty ? "Agent" : newAgentName,
                                readOnly: newAgentReadOnly,
                                profileID: appState.currentProfileID ?? "")
                            newAgentName = ""
                            showAddAgent = false
                        }
                    }
                }
            }
        }
        .alert("令牌（只显示一次）", isPresented: Binding(get: { createdToken != nil }, set: { if !$0 { createdToken = nil } })) {
            Button("复制") {
                UIPasteboard.general.string = createdToken
                createdToken = nil
            }
            Button("关闭", role: .cancel) { createdToken = nil }
        } message: {
            Text(createdToken ?? "")
        }
        .onAppear {
            portText = String(server.port)
            server.api = appState.api
        }
    }
}
