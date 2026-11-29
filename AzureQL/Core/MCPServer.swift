import Foundation
import Network
import CryptoKit

/// Minimal MCP (Model Context Protocol) server over HTTP, mirroring AzureQL's
/// in-app MCP service: read-only queries by default, controlled operations
/// per agent, local audit log with desensitization.
///
/// Transport: JSON-RPC 2.0 via POST /mcp (streamable-HTTP style, non-streaming).
/// Auth: Authorization: Bearer <agent token>.
final class MCPServer: ObservableObject {
    static let shared = MCPServer()

    @Published var isRunning = false
    @Published var port: Int = 8765
    @Published var lanEnabled: Bool = false     // default: loopback only
    @Published var agents: [MCPAgent] = []
    @Published var auditLog: [MCPAuditEntry] = []
    @Published var lastError: String? = nil

    // Write-confirmation state: token -> (tool, argsJSON, expiry)
    private var pendingConfirmations: [String: (tool: String, args: [String: Any], expiry: Date)] = [:]
    // Idempotency: key -> (result, expiry)
    private var idempotencyCache: [String: (result: String, expiry: Date)] = [:]

    static func hashToken(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "mcp.server")
    weak var api: APIClient?

    private let agentsKey = "mcp.agents"
    private let auditKey = "mcp.audit"

    private init() {
        loadAgents()
        loadAudit()
    }

    // MARK: - Persistence

    func loadAgents() {
        if let data = UserDefaults.standard.data(forKey: agentsKey),
           let list = try? JSONDecoder().decode([MCPAgent].self, from: data) {
            agents = list
        }
    }

    func saveAgents() {
        if let data = try? JSONEncoder().encode(agents) {
            UserDefaults.standard.set(data, forKey: agentsKey)
        }
    }

    func loadAudit() {
        if let data = UserDefaults.standard.data(forKey: auditKey),
           let list = try? JSONDecoder().decode([MCPAuditEntry].self, from: data) {
            auditLog = list
        }
    }

    func saveAudit() {
        if auditLog.count > 500 { auditLog = Array(auditLog.prefix(500)) }
        if let data = try? JSONEncoder().encode(auditLog) {
            UserDefaults.standard.set(data, forKey: auditKey)
        }
    }

    /// Creates an agent and returns the plaintext token (shown once; only its
    /// SHA-256 hash is stored).
    @discardableResult
    func addAgent(name: String, readOnly: Bool, profileID: String) -> String {
        let token = (0..<64).map { _ in "0123456789abcdef".randomElement()! }.map(String.init).joined()
        agents.append(MCPAgent(name: name, tokenHash: MCPServer.hashToken(token), profileID: profileID, readOnly: readOnly))
        saveAgents()
        return token
    }

    func removeAgent(_ agent: MCPAgent) {
        agents.removeAll { $0.id == agent.id }
        saveAgents()
    }

    func updateAgent(_ agent: MCPAgent) {
        if let idx = agents.firstIndex(where: { $0.id == agent.id }) {
            agents[idx] = agent
            saveAgents()
        }
    }

    func clearAudit() {
        auditLog = []
        saveAudit()
    }

    private func audit(agent: String, tool: String, action: String, detail: String, allowed: Bool) {
        DispatchQueue.main.async {
            self.auditLog.insert(MCPAuditEntry(agent: agent, tool: tool, action: action, detail: detail, allowed: allowed), at: 0)
            self.saveAudit()
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            if lanEnabled {
                listener = try NWListener(using: params, on: NWEndpoint.Port(integerLiteral: UInt16(port)))
            } else {
                // Loopback only by default (AzureQL security model).
                params.requiredLocalEndpoint = NWEndpoint.hostPort(
                    host: NWEndpoint.Host("127.0.0.1"),
                    port: NWEndpoint.Port(integerLiteral: UInt16(port)))
                listener = try NWListener(using: params)
            }
        } catch {
            lastError = error.localizedDescription
            return
        }
        listener?.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener?.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                switch state {
                case .ready: self?.isRunning = true
                case .failed(let err):
                    self?.isRunning = false
                    self?.lastError = err.localizedDescription
                case .cancelled: self?.isRunning = false
                default: break
                }
            }
        }
        listener?.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    // MARK: - HTTP handling

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if error != nil || isComplete {
                conn.cancel()
                return
            }
            if let request = HTTPRequest.parse(buf) {
                Task { await self.respond(conn, request: request) }
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    private func respond(_ conn: NWConnection, request: HTTPRequest) async {
        func send(status: Int, body: Data, contentType: String = "application/json") {
            let head = "HTTP/1.1 \(status) OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            var out = Data(head.utf8)
            out.append(body)
            conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
        }

        if request.method == "GET" && request.path == "/health" {
            send(status: 200, body: Data(#"{"ok":true,"service":"azureql-mcp"}"#.utf8))
            return
        }
        guard request.method == "POST" && request.path == "/mcp" else {
            send(status: 404, body: Data(#"{"error":"not found"}"#.utf8))
            return
        }
        // Auth (tokens stored as SHA-256 hashes)
        let auth = request.headers["authorization"] ?? ""
        let token = auth.hasPrefix("Bearer ") ? String(auth.dropFirst(7)) : ""
        let tokenHash = MCPServer.hashToken(token)
        guard let agent = agents.first(where: { $0.tokenHash == tokenHash && $0.enabled }) else {
            audit(agent: "unknown", tool: "-", action: "auth", detail: "无效令牌", allowed: false)
            send(status: 401, body: Data(#"{"error":"unauthorized"}"#.utf8))
            return
        }
        guard let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] else {
            send(status: 400, body: Data(#"{"error":"invalid json"}"#.utf8))
            return
        }
        let response = await handleRPC(json, agent: agent)
        let data = (try? JSONSerialization.data(withJSONObject: response)) ?? Data()
        send(status: 200, body: data)
    }

    // MARK: - JSON-RPC / MCP methods

    private func handleRPC(_ json: [String: Any], agent: MCPAgent) async -> [String: Any] {
        let id = json["id"] ?? NSNull()
        let method = json["method"] as? String ?? ""
        let params = json["params"] as? [String: Any] ?? [:]

        func result(_ r: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": r] }
        func error(_ code: Int, _ msg: String) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": msg]]
        }

        switch method {
        case "initialize":
            return result([
                "protocolVersion": "2024-11-05",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "azureql-mcp", "version": "1.0.0"],
            ])
        case "ping":
            return result([:])
        case "tools/list":
            return result(["tools": toolDefinitions()])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try await callTool(name: name, args: args, agent: agent)
                return result(["content": [["type": "text", "text": text]], "isError": false])
            } catch let e as MCPToolError {
                audit(agent: agent.name, tool: name, action: "call", detail: e.message, allowed: e.allowed)
                return result(["content": [["type": "text", "text": e.message]], "isError": true])
            } catch {
                return result(["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return error(-32601, "method not found: \(method)")
        }
    }

    private struct MCPToolError: Error {
        var message: String
        var allowed: Bool = true
    }

    private func toolDefinitions() -> [[String: Any]] {
        func tool(_ name: String, _ desc: String, _ props: [String: Any] = [:], required: [String] = []) -> [String: Any] {
            ["name": name, "description": desc,
             "inputSchema": ["type": "object", "properties": props, "required": required]]
        }
        let idProp: [String: Any] = ["type": "integer", "description": "ID"]
        return [
            tool("system_info", "获取青龙面板系统信息"),
            tool("list_crons", "列出定时任务"),
            tool("get_cron_log", "获取定时任务日志", ["id": idProp], required: ["id"]),
            tool("list_envs", "列出环境变量（值已脱敏）"),
            tool("list_subscriptions", "列出订阅"),
            tool("list_scripts", "列出脚本文件树"),
            tool("get_script", "读取脚本内容", ["filename": ["type": "string"], "path": ["type": "string"]], required: ["filename"]),
            tool("run_cron", "运行定时任务（需写权限，两步确认）", ["id": idProp, "confirm_token": ["type": "string"], "idempotency_key": ["type": "string"]], required: ["id"]),
            tool("stop_cron", "停止定时任务（需写权限，两步确认）", ["id": idProp, "confirm_token": ["type": "string"], "idempotency_key": ["type": "string"]], required: ["id"]),
            tool("enable_cron", "启用定时任务（需写权限，两步确认）", ["id": idProp, "confirm_token": ["type": "string"], "idempotency_key": ["type": "string"]], required: ["id"]),
            tool("disable_cron", "禁用定时任务（需写权限，两步确认）", ["id": idProp, "confirm_token": ["type": "string"], "idempotency_key": ["type": "string"]], required: ["id"]),
            tool("send_notify", "发送面板通知（需写权限，两步确认）", ["title": ["type": "string"], "content": ["type": "string"], "confirm_token": ["type": "string"], "idempotency_key": ["type": "string"]], required: ["title", "content"]),
        ]
    }

    private func cacheIdempotent(args: [String: Any], result: String) -> String {
        if let key = args["idempotency_key"] as? String, !key.isEmpty {
            idempotencyCache[key] = (result: result, expiry: Date().addingTimeInterval(600))
        }
        return result
    }

    private func desensitize(_ value: String) -> String {
        if value.count <= 4 { return "****" }
        return String(value.prefix(2)) + "****" + String(value.suffix(2))
    }

    private func callTool(name: String, args: [String: Any], agent: MCPAgent) async throws -> String {
        guard let api else { throw MCPToolError(message: "面板未登录") }
        // Account binding: agent may only act on its bound profile.
        if !agent.profileID.isEmpty && agent.profileID != api.profile.id {
            throw MCPToolError(message: "该 Agent 未绑定当前服务器账户", allowed: false)
        }
        let writeTools: Set<String> = ["run_cron", "stop_cron", "enable_cron", "disable_cron", "send_notify"]
        if writeTools.contains(name) && agent.readOnly {
            throw MCPToolError(message: "该 Agent 只有只读权限", allowed: false)
        }
        // Idempotency: same key returns the cached result.
        if let key = args["idempotency_key"] as? String, !key.isEmpty,
           let cached = idempotencyCache[key], cached.expiry > Date() {
            return cached.result
        }
        // Write confirmation: first call returns a confirmation token;
        // the call only executes when repeated with that token.
        if writeTools.contains(name) {
            if let confirmToken = args["confirm_token"] as? String,
               let pending = pendingConfirmations[confirmToken],
               pending.tool == name, pending.expiry > Date() {
                pendingConfirmations.removeValue(forKey: confirmToken)
                // fall through and execute
            } else {
                let token = UUID().uuidString
                pendingConfirmations[token] = (tool: name, args: args, expiry: Date().addingTimeInterval(120))
                audit(agent: agent.name, tool: name, action: "confirm-required", detail: "写入操作待确认", allowed: true)
                return "需要确认：这是写入操作。请在 120 秒内用相同参数并带上 confirm_token=\(token) 再次调用以执行。"
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func jsonString<T: Encodable>(_ v: T) -> String {
            (try? encoder.encode(v)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        }
        func intArg(_ key: String) throws -> Int {
            if let v = args[key] as? Int { return v }
            if let v = args[key] as? Double { return Int(v) }
            throw MCPToolError(message: "缺少参数 \(key)")
        }

        audit(agent: agent.name, tool: name, action: "call", detail: "调用 \(name)", allowed: true)

        switch name {
        case "system_info":
            let info = try await api.systemInfo()
            return jsonString(["version": info.version ?? "", "branch": info.branch ?? ""])
        case "list_crons":
            let crons = try await api.listCrons()
            let slim = crons.map { ["id": $0.id, "name": $0.name, "command": $0.command, "schedule": $0.schedule, "status": $0.status] as [String: Any] }
            let data = try JSONSerialization.data(withJSONObject: slim)
            return String(data: data, encoding: .utf8) ?? "[]"
        case "get_cron_log":
            return try await api.cronLog(try intArg("id"))
        case "list_envs":
            let envs = try await api.listEnvs()
            let slim = envs.map { ["id": $0.id, "name": $0.name, "value": desensitize($0.value), "remarks": $0.remarks, "status": $0.status] as [String: Any] }
            let data = try JSONSerialization.data(withJSONObject: slim)
            return String(data: data, encoding: .utf8) ?? "[]"
        case "list_subscriptions":
            let subs = try await api.listSubscriptions()
            let slim = subs.map { ["id": $0.id, "name": $0.name, "url": $0.url, "type": $0.type, "status": $0.status] as [String: Any] }
            let data = try JSONSerialization.data(withJSONObject: slim)
            return String(data: data, encoding: .utf8) ?? "[]"
        case "list_scripts":
            let nodes = try await api.listScripts()
            func flatten(_ ns: [ScriptNode], prefix: String) -> [String] {
                ns.flatMap { n -> [String] in
                    let p = prefix.isEmpty ? n.title : prefix + "/" + n.title
                    return n.isDirectory ? flatten(n.children ?? [], prefix: p) : [p]
                }
            }
            return flatten(nodes, prefix: "").joined(separator: "\n")
        case "get_script":
            let filename = args["filename"] as? String ?? ""
            let path = args["path"] as? String ?? ""
            if filename.isEmpty { throw MCPToolError(message: "缺少参数 filename") }
            return try await api.scriptContent(filename: filename, path: path)
        case "run_cron":
            try await api.runCrons([try intArg("id")])
            return cacheIdempotent(args: args, result: "已触发运行")
        case "stop_cron":
            try await api.stopCrons([try intArg("id")])
            return cacheIdempotent(args: args, result: "已停止")
        case "enable_cron":
            try await api.enableCrons([try intArg("id")])
            return cacheIdempotent(args: args, result: "已启用")
        case "disable_cron":
            try await api.disableCrons([try intArg("id")])
            return cacheIdempotent(args: args, result: "已禁用")
        case "send_notify":
            let title = args["title"] as? String ?? ""
            let content = args["content"] as? String ?? ""
            try await api.sendNotify(title: title, content: content)
            return cacheIdempotent(args: args, result: "通知已发送")
        default:
            throw MCPToolError(message: "未知工具 \(name)")
        }
    }
}

// MARK: - Minimal HTTP request parser

struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data

    static func parse(_ data: Data) -> HTTPRequest? {
        guard let sep = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headData = data[..<sep.lowerBound]
        guard let head = String(data: headData, encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2 {
                headers[kv[0].trimmingCharacters(in: .whitespaces).lowercased()] = kv[1].trimmingCharacters(in: .whitespaces)
            }
        }
        let bodyStart = sep.upperBound
        let available = data.count - bodyStart
        if let lenStr = headers["content-length"], let len = Int(lenStr) {
            if available < len { return nil }   // wait for more
            let body = data.subdata(in: bodyStart..<(bodyStart + len))
            return HTTPRequest(method: String(parts[0]), path: String(parts[1]), headers: headers, body: body)
        }
        return HTTPRequest(method: String(parts[0]), path: String(parts[1]), headers: headers, body: data.subdata(in: bodyStart..<data.count))
    }
}
