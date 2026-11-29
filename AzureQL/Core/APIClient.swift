import Foundation

enum APIError: LocalizedError {
    case invalidURL
    case notLoggedIn
    case twoFactorRequired
    case server(code: Int, message: String)
    case network(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "服务器地址无效"
        case .notLoggedIn: return "尚未登录"
        case .twoFactorRequired: return "需要两步验证"
        case .server(let code, let message): return message.isEmpty ? "服务器错误（\(code)）" : message
        case .network(let m): return "网络错误：\(m)"
        case .decoding(let m): return "数据解析失败：\(m)"
        }
    }
}

extension Error {
    /// True when the error just means the work was cancelled (e.g. the user
    /// switched tabs mid-request). Such errors should never be shown.
    var isCancellation: Bool {
        if self is CancellationError { return true }
        if let u = self as? URLError, u.code == .cancelled { return true }
        return false
    }
}

/// Qinglong API client. Supports both auth systems:
/// - password mode: /api/* with panel JWT (login + optional 2FA)
/// - openAPI mode: /open/* with app token from client_id/client_secret
final class APIClient {
    private(set) var profile: ServerProfile
    private var token: String? {
        didSet { persistToken() }
    }
    private var tokenExpiry: Date? {
        didSet { persistTokenExpiry() }
    }
    private let tlsDelegate = TLSDelegate()
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 120
        return URLSession(configuration: cfg, delegate: tlsDelegate, delegateQueue: nil)
    }()

    init(profile: ServerProfile) {
        self.profile = profile
        configureTLS()
        restoreToken()
    }

    /// Persist the session token so relaunching the app does not force a
    /// fresh password login (which also triggers a panel login alert).
    private func persistToken() {
        if let token, !token.isEmpty {
            KeychainStore.set(token, for: KeychainStore.tokenKey(profile.id))
        } else {
            KeychainStore.delete(KeychainStore.tokenKey(profile.id))
        }
    }

    private func persistTokenExpiry() {
        if let tokenExpiry {
            KeychainStore.set(String(tokenExpiry.timeIntervalSince1970),
                              for: KeychainStore.tokenExpiryKey(profile.id))
        } else {
            KeychainStore.delete(KeychainStore.tokenExpiryKey(profile.id))
        }
    }

    private func restoreToken() {
        guard let saved = KeychainStore.get(KeychainStore.tokenKey(profile.id)), !saved.isEmpty else { return }
        var expiry: Date? = nil
        if let raw = KeychainStore.get(KeychainStore.tokenExpiryKey(profile.id)),
           let ts = Double(raw) {
            expiry = Date(timeIntervalSince1970: ts)
        }
        if let expiry, expiry <= Date() {
            KeychainStore.delete(KeychainStore.tokenKey(profile.id))
            KeychainStore.delete(KeychainStore.tokenExpiryKey(profile.id))
            return
        }
        // Assign without triggering didSet persistence loops is unnecessary:
        // didSet simply re-saves the same values.
        token = saved
        tokenExpiry = expiry
    }

    /// Expiry from a JWT's `exp` claim, when present.
    private static func jwtExpiry(_ jwt: String) -> Date? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = obj["exp"] as? Double else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    var hasValidToken: Bool {
        guard token != nil else { return false }
        if let tokenExpiry, tokenExpiry <= Date() { return false }
        return true
    }

    func updateProfile(_ p: ServerProfile) {
        profile = p
        token = nil
        tokenExpiry = nil
        configureTLS()
    }

    private func configureTLS() {
        tlsDelegate.profileID = profile.id
        tlsDelegate.useMTLS = profile.useMTLS
        tlsDelegate.usePrivateCA = profile.usePrivateCA
        tlsDelegate.certPassword = KeychainStore.get(KeychainStore.certPasswordKey(profile.id)) ?? ""
    }

    var isLoggedIn: Bool { token != nil }

    private var baseURL: URL? {
        var s = profile.baseURL.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.hasPrefix("http://") && !s.hasPrefix("https://") { s = "https://" + s }
        return URL(string: s)
    }

    private var apiPrefix: String { profile.authMode == .password ? "/api" : "/open" }

    /// The configured session (TLS delegate included), shared with the
    /// script-output websocket so mTLS / private-CA profiles work there too.
    var urlSession: URLSession { session }

    /// Current bearer token, refreshing it if needed (SockJS auth query).
    func currentToken() async throws -> String { try await ensureToken() }

    /// SockJS websocket-transport URL for the panel's broadcast channel
    /// ({baseUrl}/api/ws). The server authenticates via ?token=<jwt>.
    func webSocketURL(token: String) -> URL? {
        guard let base = baseURL,
              var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        comps.scheme = (comps.scheme == "https") ? "wss" : "ws"
        let sessionID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let prefix = comps.path.hasSuffix("/") ? comps.path : comps.path + "/"
        comps.path = prefix + "api/ws/123/\(sessionID)/websocket"
        comps.queryItems = [URLQueryItem(name: "token", value: token)]
        return comps.url
    }

    // MARK: - Auth

    func login(password: String, twoFactorCode: String? = nil) async throws {
        guard profile.authMode == .password else { return }
        let body: [String: String] = ["username": profile.username, "password": password]
        do {
            let result: LoginResult = try await rawRequest(
                path: "/api/user/login", method: "POST", jsonBody: body, authorized: false)
            if let t = result.token, !t.isEmpty {
                token = t
                tokenExpiry = Self.jwtExpiry(t)
                return
            }
            throw APIError.twoFactorRequired
        } catch let e as APIError {
            // Panel returns code 420 (empty message) when 2FA is required.
            if case .server(let code, let msg) = e,
               code == 420 || msg.contains("两步") || msg.lowercased().contains("two") {
                throw APIError.twoFactorRequired
            }
            throw e
        }
    }

    func loginTwoFactor(password: String, code: String) async throws {
        let body: [String: String] = ["username": profile.username, "password": password, "code": code]
        let result: LoginResult = try await rawRequest(
            path: "/api/user/two-factor/login", method: "PUT", jsonBody: body, authorized: false)
        guard let t = result.token, !t.isEmpty else {
            throw APIError.server(code: 401, message: "两步验证登录失败")
        }
        token = t
        tokenExpiry = Self.jwtExpiry(t)
    }

    func logout() async {
        if profile.authMode == .password {
            let _: EmptyData? = try? await request(path: "/user/logout", method: "POST")
        }
        token = nil
        tokenExpiry = nil
    }

    private func ensureToken() async throws -> String {
        if let t = token {
            if let exp = tokenExpiry, exp < Date() {
                // expired open token: refresh below
            } else {
                return t
            }
        }
        switch profile.authMode {
        case .password:
            guard let pwd = KeychainStore.get(KeychainStore.passwordKey(profile.id)) else {
                throw APIError.notLoggedIn
            }
            try await login(password: pwd)
            guard let t = token else { throw APIError.notLoggedIn }
            return t
        case .openAPI:
            guard let secret = KeychainStore.get(KeychainStore.secretKey(profile.id)) else {
                throw APIError.notLoggedIn
            }
            guard let base = baseURL else { throw APIError.invalidURL }
            var comps = URLComponents(url: base.appendingPathComponent("/open/auth/token"), resolvingAgainstBaseURL: false)!
            comps.queryItems = [
                URLQueryItem(name: "client_id", value: profile.clientID),
                URLQueryItem(name: "client_secret", value: secret),
            ]
            guard let url = comps.url else { throw APIError.invalidURL }
            let result: OpenTokenResult = try await perform(url: url, method: "GET", body: nil, authorized: false)
            token = result.token
            if let exp = result.expiration {
                tokenExpiry = Date(timeIntervalSince1970: exp)
            }
            return result.token
        }
    }

    // MARK: - Core request plumbing

    private func perform<T: Decodable>(url: URL, method: String, body: Data?, authorized: Bool) async throws -> T {
        let data = try await performData(url: url, method: method, body: body, authorized: authorized)
        return try decodeEnvelope(data)
    }

    private func performData(url: URL, method: String, body: Data?, authorized: Bool) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("AzureQL-iOS/1.0", forHTTPHeaderField: "User-Agent")
        if authorized {
            let t = try await ensureToken()
            req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = body
        let (data, response) = try await dataWithRetry(req)
        if let http = response as? HTTPURLResponse, http.statusCode == 401, authorized {
            // token may have expired: clear and retry once
            token = nil
            tokenExpiry = nil
            let t = try await ensureToken()
            req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
            let (d2, _) = try await dataWithRetry(req)
            return d2
        }
        return data
    }

    /// One request with a single retry for transient connection failures.
    /// Returning from the background (or LiveContainer suspension) often
    /// kills the first request with NSURLErrorNetworkConnectionLost while
    /// the network stack wakes up; retrying once after a short pause
    /// hides that. Only GETs are retried so writes can't double-submit.
    private func dataWithRetry(_ req: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: req)
        } catch {
            // View switching cancels in-flight requests; surface that as a
            // cancellation so callers can stay silent instead of showing
            // "网络错误：已取消".
            if error.isCancellation { throw CancellationError() }
            let ns = error as NSError
            let transient: Set<Int> = [
                NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
                NSURLErrorCannotConnectToHost, NSURLErrorNotConnectedToInternet,
                NSURLErrorDNSLookupFailed, NSURLErrorCannotFindHost,
            ]
            guard req.httpMethod == "GET", ns.domain == NSURLErrorDomain,
                  transient.contains(ns.code) else {
                throw APIError.network(error.localizedDescription)
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            if Task.isCancelled { throw CancellationError() }
            do {
                return try await session.data(for: req)
            } catch {
                if error.isCancellation { throw CancellationError() }
                throw APIError.network(error.localizedDescription)
            }
        }
    }

    private struct CodeProbe: Decodable {
        var code: Int
        var message: String?
    }

    /// Decode a list response that may be a bare array (data: [...]) or a
    /// paged wrapper (data: { data: [...], total: n }) depending on endpoint
    /// and panel version.
    private func decodeList<T: Decodable>(_ data: Data) throws -> [T] {
        let decoder = JSONDecoder()
        if let env = try? decoder.decode(APIEnvelope<[T]>.self, from: data) {
            if env.code != 200 { throw APIError.server(code: env.code, message: env.message ?? "") }
            if let d = env.data { return d }
        }
        if let env = try? decoder.decode(APIEnvelope<PagedList<T>>.self, from: data) {
            if env.code != 200 { throw APIError.server(code: env.code, message: env.message ?? "") }
            if let d = env.data { return d.data }
        }
        if let probe = try? decoder.decode(CodeProbe.self, from: data), probe.code != 200 {
            throw APIError.server(code: probe.code, message: probe.message ?? "")
        }
        throw APIError.decoding("list shape mismatch")
    }

    private func decodeEnvelope<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        do {
            let env = try decoder.decode(APIEnvelope<T>.self, from: data)
            if env.code != 200 {
                throw APIError.server(code: env.code, message: env.message ?? "")
            }
            if let d = env.data { return d }
            if T.self == EmptyData.self { return EmptyData() as! T }
            throw APIError.decoding("empty data")
        } catch let e as APIError {
            throw e
        } catch {
            // Some endpoints return data as plain string; try String fallback
            if T.self == String.self {
                if let env = try? decoder.decode(APIEnvelope<String>.self, from: data) {
                    if env.code != 200 { throw APIError.server(code: env.code, message: env.message ?? "") }
                    return (env.data ?? "") as! T
                }
            }
            throw APIError.decoding(error.localizedDescription)
        }
    }

    /// Request with full path (used for auth endpoints).
    private func rawRequest<T: Decodable, B: Encodable>(path: String, method: String, jsonBody: B?, authorized: Bool) async throws -> T {
        guard let base = baseURL else { throw APIError.invalidURL }
        let url = base.appendingPathComponent(path)
        var bodyData: Data? = nil
        if let b = jsonBody { bodyData = try? JSONEncoder().encode(b) }
        return try await perform(url: url, method: method, body: bodyData, authorized: authorized)
    }

    /// Request relative to the active API prefix (/api or /open).
    func request<T: Decodable>(path: String, method: String = "GET", query: [String: String] = [:]) async throws -> T {
        guard let base = baseURL else { throw APIError.invalidURL }
        var comps = URLComponents(url: base.appendingPathComponent(apiPrefix + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps.url else { throw APIError.invalidURL }
        return try await perform(url: url, method: method, body: nil, authorized: true)
    }

    func request<T: Decodable, B: Encodable>(path: String, method: String, jsonBody: B) async throws -> T {
        guard let base = baseURL else { throw APIError.invalidURL }
        let url = base.appendingPathComponent(apiPrefix + path)
        let bodyData = try? JSONEncoder().encode(jsonBody)
        return try await perform(url: url, method: method, body: bodyData, authorized: true)
    }

    /// List request tolerant of bare-array and paged-wrapper shapes.
    func requestList<T: Decodable>(path: String, query: [String: String] = [:]) async throws -> [T] {
        guard let base = baseURL else { throw APIError.invalidURL }
        var comps = URLComponents(url: base.appendingPathComponent(apiPrefix + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps.url else { throw APIError.invalidURL }
        let data = try await performData(url: url, method: "GET", body: nil, authorized: true)
        return try decodeList(data)
    }

    func panelRequestList<T: Decodable>(path: String, query: [String: String] = [:]) async throws -> [T] {
        guard let base = baseURL else { throw APIError.invalidURL }
        var comps = URLComponents(url: base.appendingPathComponent("/api" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = comps.url else { throw APIError.invalidURL }
        let data = try await performData(url: url, method: "GET", body: nil, authorized: true)
        return try decodeList(data)
    }

    /// Panel-only request (/api) regardless of auth mode (apps, dashboard, user).
    func panelRequest<T: Decodable>(path: String, method: String = "GET", query: [String: String] = [:]) async throws -> T {
        guard let base = baseURL else { throw APIError.invalidURL }
        var comps = URLComponents(url: base.appendingPathComponent("/api" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = comps.url else { throw APIError.invalidURL }
        return try await perform(url: url, method: method, body: nil, authorized: true)
    }

    func panelRequest<T: Decodable, B: Encodable>(path: String, method: String, jsonBody: B) async throws -> T {
        guard let base = baseURL else { throw APIError.invalidURL }
        let url = base.appendingPathComponent("/api" + path)
        let bodyData = try? JSONEncoder().encode(jsonBody)
        return try await perform(url: url, method: method, body: bodyData, authorized: true)
    }

    // MARK: - Crons

    func listCrons(search: String = "") async throws -> [CronItem] {
        try await requestList(path: "/crons", query: search.isEmpty ? [:] : ["searchValue": search])
    }
    func createCron(_ p: CronPayload) async throws -> CronItem { try await request(path: "/crons", method: "POST", jsonBody: p) }
    func updateCron(_ p: CronPayload) async throws -> CronItem { try await request(path: "/crons", method: "PUT", jsonBody: p) }
    func deleteCrons(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/crons", method: "DELETE", jsonBody: ids) }
    func runCrons(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/crons/run", method: "PUT", jsonBody: ids) }
    func stopCrons(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/crons/stop", method: "PUT", jsonBody: ids) }
    func enableCrons(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/crons/enable", method: "PUT", jsonBody: ids) }
    func disableCrons(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/crons/disable", method: "PUT", jsonBody: ids) }
    func pinCrons(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/crons/pin", method: "PUT", jsonBody: ids) }
    func unpinCrons(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/crons/unpin", method: "PUT", jsonBody: ids) }
    func cronLog(_ id: Int) async throws -> String { try await request(path: "/crons/\(id)/log") }
    func cronDetail(_ id: Int) async throws -> CronItem { try await request(path: "/crons/detail", query: ["id": String(id)]) }

    /// Chunked cron log read (the web follow protocol): the first call
    /// (no offset) returns the tail plus a cursor; later calls pass
    /// offset/cursor/previousPath and receive only the new bytes, with
    /// `status` telling whether the task is still running. Older panels
    /// return the whole log as a plain string instead.
    func cronLogChunk(_ id: Int, offset: Int? = nil, cursor: String? = nil, previousPath: String? = nil) async throws -> LogChunk {
        var q: [String: String] = ["follow": "true"]
        if let offset { q["offset"] = String(offset) }
        if let cursor { q["cursor"] = cursor }
        if let previousPath { q["previousPath"] = previousPath }
        if let chunk: LogChunk = try? await request(path: "/crons/\(id)/log", query: q) {
            return chunk
        }
        if Task.isCancelled { throw CancellationError() }
        let text: String = try await request(path: "/crons/\(id)/log")
        return LogChunk(fullContent: text)
    }
    func listCronViews() async throws -> [CronView] { try await requestList(path: "/crons/views") }
    func createCronView(_ v: CronView) async throws { let _: EmptyData = try await request(path: "/crons/views", method: "POST", jsonBody: v) }
    func deleteCronView(_ id: Int) async throws { let _: EmptyData = try await request(path: "/crons/views", method: "DELETE", jsonBody: [id]) }

    // MARK: - Envs

    func listEnvs(search: String = "") async throws -> [EnvItem] {
        try await requestList(path: "/envs", query: search.isEmpty ? [:] : ["searchValue": search])
    }
    func createEnvs(_ items: [EnvPayload]) async throws { let _: EmptyData = try await request(path: "/envs", method: "POST", jsonBody: items) }
    func updateEnv(_ p: EnvPayload) async throws { let _: EmptyData = try await request(path: "/envs", method: "PUT", jsonBody: p) }
    func deleteEnvs(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/envs", method: "DELETE", jsonBody: ids) }
    func enableEnvs(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/envs/enable", method: "PUT", jsonBody: ids) }
    func disableEnvs(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/envs/disable", method: "PUT", jsonBody: ids) }
    func moveEnv(id: Int, fromIndex: Int, toIndex: Int) async throws {
        struct Move: Encodable { var fromIndex: Int; var toIndex: Int }
        let _: EmptyData = try await request(path: "/envs/\(id)/move", method: "PUT", jsonBody: Move(fromIndex: fromIndex, toIndex: toIndex))
    }

    // MARK: - Subscriptions

    func listSubscriptions() async throws -> [SubscriptionItem] {
        try await requestList(path: "/subscriptions")
    }
    func createSubscription(_ p: SubscriptionPayload) async throws { let _: EmptyData = try await request(path: "/subscriptions", method: "POST", jsonBody: p) }
    func updateSubscription(_ p: SubscriptionPayload) async throws { let _: EmptyData = try await request(path: "/subscriptions", method: "PUT", jsonBody: p) }
    func deleteSubscriptions(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/subscriptions", method: "DELETE", jsonBody: ids) }
    func runSubscriptions(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/subscriptions/run", method: "PUT", jsonBody: ids) }
    func stopSubscriptions(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/subscriptions/stop", method: "PUT", jsonBody: ids) }
    func enableSubscriptions(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/subscriptions/enable", method: "PUT", jsonBody: ids) }
    func disableSubscriptions(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/subscriptions/disable", method: "PUT", jsonBody: ids) }
    func subscriptionLog(_ id: Int) async throws -> String { try await request(path: "/subscriptions/\(id)/log") }

    // MARK: - Scripts

    func listScripts() async throws -> [ScriptNode] { try await requestList(path: "/scripts") }
    func scriptContent(filename: String, path: String) async throws -> String {
        // GET /scripts/:file is deprecated (410); use /scripts/detail?file=&path=
        try await request(path: "/scripts/detail", query: ["file": filename, "path": path])
    }
    func saveScript(_ p: ScriptSavePayload) async throws { let _: EmptyData = try await request(path: "/scripts", method: "POST", jsonBody: p) }
    func scriptHistoryList(filename: String, path: String) async throws -> ScriptHistoryList {
        try await request(path: "/scripts/history", query: ["filename": filename, "path": path])
    }
    func scriptHistoryDetail(filename: String, path: String, id: String) async throws -> ScriptHistoryDetail {
        try await request(path: "/scripts/history/detail", query: ["filename": filename, "path": path, "id": id])
    }
    func scriptHistoryRestore(filename: String, path: String, id: String, expectedHash: String) async throws -> ScriptRestoreResult {
        struct R: Encodable { var filename: String; var path: String; var id: String; var expectedHash: String }
        return try await request(
            path: "/scripts/history/restore", method: "PUT",
            jsonBody: R(filename: filename, path: path, id: id, expectedHash: expectedHash))
    }
    func deleteScript(_ p: ScriptRefPayload) async throws { let _: EmptyData = try await request(path: "/scripts", method: "DELETE", jsonBody: p) }
    func renameScript(_ p: ScriptRenamePayload) async throws { let _: EmptyData = try await request(path: "/scripts/rename", method: "PUT", jsonBody: p) }
    func runScript(_ p: ScriptRefPayload) async throws -> Int { try await request(path: "/scripts/run", method: "PUT", jsonBody: p) }
    func stopScript(_ p: ScriptRefPayload) async throws { let _: EmptyData = try await request(path: "/scripts/stop", method: "PUT", jsonBody: p) }

    // MARK: - Dependencies

    func listDependencies(type: Int? = nil, search: String = "") async throws -> [DependencyItem] {
        var q: [String: String] = [:]
        if let t = type { q["type"] = String(t) }
        if !search.isEmpty { q["searchValue"] = search }
        return try await requestList(path: "/dependencies", query: q)
    }
    func createDependencies(_ items: [DependencyPayload]) async throws { let _: EmptyData = try await request(path: "/dependencies", method: "POST", jsonBody: items) }
    func deleteDependencies(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/dependencies", method: "DELETE", jsonBody: ids) }
    func forceDeleteDependencies(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/dependencies/force", method: "DELETE", jsonBody: ids) }
    func reinstallDependencies(_ ids: [Int]) async throws { let _: EmptyData = try await request(path: "/dependencies/reinstall", method: "PUT", jsonBody: ids) }
    func dependencyLog(_ id: Int) async throws -> String {
        // No /dependencies/:id/log endpoint; the log lines live on the record.
        let dep: DependencyItem = try await request(path: "/dependencies/\(id)")
        return (dep.log ?? []).joined(separator: "\n")
    }

    // MARK: - Configs

    func listConfigs() async throws -> [String] {
        // /configs/files returns [{title, value}]; older panels returned [String].
        struct ConfigFileItem: Decodable { var title: String?; var value: String? }
        if let items: [ConfigFileItem] = try? await requestList(path: "/configs/files") {
            return items.compactMap { $0.title ?? $0.value }
        }
        return try await requestList(path: "/configs")
    }
    func configContent(_ name: String) async throws -> String {
        // GET /configs/:file is deprecated (410); use /configs/detail?path=
        try await request(path: "/configs/detail", query: ["path": name])
    }
    func saveConfig(_ p: ConfigSavePayload) async throws { let _: EmptyData = try await request(path: "/configs/save", method: "POST", jsonBody: p) }

    // MARK: - Logs

    func listLogs() async throws -> [LogNode] { try await requestList(path: "/logs") }
    func logContent(_ path: String) async throws -> String {
        // GET /logs/:file is deprecated (410); use /logs/detail?path=&file=
        let parts = path.split(separator: "/").map(String.init)
        let file = parts.last ?? path
        let dir = parts.dropLast().joined(separator: "/")
        return try await request(path: "/logs/detail", query: ["path": dir, "file": file])
    }

    // MARK: - System

    func systemInfo() async throws -> SystemInfo { try await request(path: "/system") }
    func sendNotify(title: String, content: String) async throws {
        struct N: Encodable { var title: String; var content: String }
        let _: EmptyData = try await request(path: "/system/notify", method: "PUT", jsonBody: N(title: title, content: content))
    }
    func systemConfig() async throws -> SystemConfig {
        // Response nests the fields under `info` (back/data/system.ts).
        struct Wrap: Decodable { var info: SystemConfig? }
        if let w: Wrap = try? await panelRequest(path: "/system/config"), let info = w.info {
            return info
        }
        return try await panelRequest(path: "/system/config")
    }
    func updateSystemConfig(_ c: SystemConfig) async throws {
        // Panel exposes per-field endpoints, no single PUT /system/config.
        func putString(_ path: String, _ key: String, _ v: String?) async throws {
            guard let v else { return }
            let _: EmptyData = try await panelRequest(path: path, method: "PUT", jsonBody: [key: v])
        }
        func putInt(_ path: String, _ key: String, _ v: Int?) async throws {
            guard let v else { return }
            let _: EmptyData = try await panelRequest(path: path, method: "PUT", jsonBody: [key: v])
        }
        try await putString("/system/config/lang", "lang", c.lang)
        try await putString("/system/config/panel-title", "panelTitle", c.panelTitle)
        try await putString("/system/config/timezone", "timezone", c.timezone)
        try await putString("/system/config/global-ssh-key", "globalSshKey", c.globalSshKey)
        try await putInt("/system/config/cron-concurrency", "cronConcurrency", c.cronConcurrency)
        try await putInt("/system/config/log-remove-frequency", "logRemoveFrequency", c.logRemoveFrequency)
        if let r = c.runningInstanceRetentionDays, let s = c.cronStatRetentionDays {
            struct R: Encodable { var runningInstanceRetentionDays: Int; var cronStatRetentionDays: Int }
            let _: EmptyData = try await panelRequest(
                path: "/system/storage-retention/config", method: "PUT",
                jsonBody: R(runningInstanceRetentionDays: r, cronStatRetentionDays: s))
        }
    }
    func runCommand(_ command: String) async throws -> String {
        // PUT /api/system/command-run streams plain text output.
        guard let base = baseURL else { throw APIError.invalidURL }
        let url = base.appendingPathComponent("/api/system/command-run")
        let bodyData = try? JSONEncoder().encode(["command": command])
        let data = try await performData(url: url, method: "PUT", body: bodyData, authorized: true)
        return String(data: data, encoding: .utf8) ?? ""
    }
    func checkUpdate() async throws -> UpdateCheckInfo {
        try await panelRequest(path: "/system/update-check", method: "PUT", jsonBody: EmptyData())
    }
    func doUpdate() async throws { let _: EmptyData = try await panelRequest(path: "/system/update", method: "PUT", jsonBody: EmptyData()) }

    // MARK: - Dashboard (panel)

    func dashboardOverview() async throws -> DashboardOverview { try await panelRequest(path: "/dashboard/overview") }
    func dashboardTrend(days: Int = 7) async throws -> [TrendPoint] { try await panelRequestList(path: "/dashboard/trend", query: ["days": String(days)]) }
    func dashboardTopTime() async throws -> [TopTask] { try await panelRequestList(path: "/dashboard/top-time") }
    func dashboardTopCount() async throws -> [TopTask] { try await panelRequestList(path: "/dashboard/top-count") }
    func dashboardRuntime() async throws -> RuntimeInfo { try await panelRequest(path: "/dashboard/runtime") }
    func dashboardLabels() async throws -> [LabelStat] { try await panelRequestList(path: "/dashboard/labels") }
    func dashboardSystem() async throws -> SystemRuntime { try await panelRequest(path: "/dashboard/system") }

    // MARK: - User (panel)

    func userInfo() async throws -> UserInfo { try await panelRequest(path: "/user/") }
    func updatePassword(username: String, newPassword: String) async throws {
        struct U: Encodable { var username: String; var password: String }
        let _: EmptyData = try await panelRequest(
            path: "/user/", method: "PUT", jsonBody: U(username: username, password: newPassword))
    }
    func loginLogs() async throws -> [LoginLogItem] { try await panelRequestList(path: "/user/login-log") }
    func twoFactorInit() async throws -> TwoFactorInit { try await panelRequest(path: "/user/two-factor/init") }
    func twoFactorActive(code: String) async throws {
        struct C: Encodable { var code: String }
        let ok: Bool = try await panelRequest(
            path: "/user/two-factor/active", method: "PUT", jsonBody: C(code: code))
        if !ok { throw APIError.server(code: 400, message: "验证码错误") }
    }
    func twoFactorDeactivate() async throws {
        let _: Bool = try await panelRequest(path: "/user/two-factor/deactivate", method: "PUT")
    }
    func notificationConfig() async throws -> NotificationConfig { try await panelRequest(path: "/user/notification") }
    func updateNotificationConfig(_ c: NotificationConfig) async throws { let _: EmptyData = try await panelRequest(path: "/user/notification", method: "PUT", jsonBody: c) }

    // MARK: - Apps (panel)

    func listApps() async throws -> [AppItem] { try await panelRequestList(path: "/apps") }
    func createApp(_ p: AppPayload) async throws -> AppItem { try await panelRequest(path: "/apps", method: "POST", jsonBody: p) }
    func updateApp(_ p: AppPayload) async throws { let _: EmptyData = try await panelRequest(path: "/apps", method: "PUT", jsonBody: p) }
    func deleteApps(_ ids: [Int]) async throws { let _: EmptyData = try await panelRequest(path: "/apps", method: "DELETE", jsonBody: ids) }
    func resetAppSecret(_ id: Int) async throws -> AppItem { try await panelRequest(path: "/apps/\(id)/reset-secret", method: "PUT", jsonBody: EmptyData()) }

    // MARK: - Backup (panel data export/import)

    func exportData() async throws -> Data {
        // PUT /api/system/data/export returns a tgz stream.
        guard let base = baseURL else { throw APIError.invalidURL }
        let url = base.appendingPathComponent("/api/system/data/export")
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(try await ensureToken())", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 300
        let (data, _) = try await session.data(for: req)
        // On failure the panel returns a JSON envelope instead of the tgz;
        // don't silently save that as a "backup".
        let isGzip = data.count >= 2 && data[data.startIndex] == 0x1f && data[data.index(after: data.startIndex)] == 0x8b
        if !isGzip {
            if let probe = try? JSONDecoder().decode(CodeProbe.self, from: data), probe.code != 200 {
                throw APIError.server(code: probe.code, message: probe.message ?? "")
            }
            throw APIError.decoding("导出返回的不是备份文件")
        }
        return data
    }

    func importData(_ data: Data, filename: String) async throws {
        guard let base = baseURL else { throw APIError.invalidURL }
        let url = base.appendingPathComponent("/api/system/data/import")
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(try await ensureToken())", forHTTPHeaderField: "Authorization")
        let boundary = "Boundary-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"data\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body
        req.timeoutInterval = 300
        let (respData, _) = try await session.data(for: req)
        // Server replies {code:200, data: "<tar output>"}; decoding as
        // EmptyData would always fail on the string payload.
        let _: String = try decodeEnvelope(respData)
    }

    /// Apply imported data. The panel only unpacks the upload into tmp;
    /// `PUT /system/reload {"type":"data"}` runs `ql reload data` and
    /// restarts the panel process, so the response may never arrive.
    func reloadData() async {
        guard let base = baseURL else { return }
        let url = base.appendingPathComponent("/api/system/reload")
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["type": "data"])
        if let t = try? await ensureToken() {
            req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        }
        req.timeoutInterval = 15
        _ = try? await session.data(for: req)
    }
}
