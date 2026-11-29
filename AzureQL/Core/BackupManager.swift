import Foundation
import CryptoKit

enum BackupError: LocalizedError {
    case http(Int, String)
    case invalidConfig(String)
    case network(String)
    var errorDescription: String? {
        switch self {
        case .http(let code, let m): return "HTTP \(code)：\(m)"
        case .invalidConfig(let m): return m
        case .network(let m): return "网络错误：\(m)"
        }
    }
}

// MARK: - Local backups

enum LocalBackupStore {
    static var dir: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func save(data: Data, name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    static func list() -> [BackupMeta] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey]) else { return [] }
        return files.map { url in
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
            return BackupMeta(name: url.lastPathComponent,
                              createdAt: vals?.creationDate ?? Date(),
                              size: vals?.fileSize ?? 0,
                              source: "local")
        }.sorted { $0.createdAt > $1.createdAt }
    }

    static func read(name: String) throws -> Data {
        try Data(contentsOf: dir.appendingPathComponent(name))
    }

    static func delete(name: String) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
    }
}

// MARK: - WebDAV

final class WebDAVClient {
    private var config: WebDAVConfig
    private var password: String
    private let session = URLSession(configuration: .default)

    init(config: WebDAVConfig, password: String) {
        self.config = config
        self.password = password
    }

    private func url(for path: String) -> URL? {
        var base = config.url.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        var p = path
        if !p.hasPrefix("/") { p = "/" + p }
        return URL(string: base + p.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)
    }

    private func request(method: String, path: String, body: Data? = nil) async throws -> (Data, Int) {
        guard let u = url(for: path) else { throw BackupError.invalidConfig("WebDAV 地址无效") }
        var req = URLRequest(url: u)
        req.httpMethod = method
        let cred = Data("\(config.username):\(password)".utf8).base64EncodedString()
        req.setValue("Basic \(cred)", forHTTPHeaderField: "Authorization")
        req.httpBody = body
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (data, code)
        } catch {
            throw BackupError.network(error.localizedDescription)
        }
    }

    func ensureDir() async throws {
        let (_, code) = try await request(method: "MKCOL", path: config.path)
        if code >= 400 && code != 405 && code != 409 {
            throw BackupError.http(code, "创建目录失败")
        }
    }

    func upload(data: Data, filename: String) async throws {
        try await ensureDir()
        let (_, code) = try await request(method: "PUT", path: config.path + "/" + filename, body: data)
        if code >= 400 { throw BackupError.http(code, "上传失败") }
    }

    func download(filename: String) async throws -> Data {
        let (data, code) = try await request(method: "GET", path: config.path + "/" + filename)
        if code >= 400 { throw BackupError.http(code, "下载失败") }
        return data
    }

    func list() async throws -> [BackupMeta] {
        let (data, code) = try await request(method: "PROPFIND", path: config.path)
        if code >= 400 { throw BackupError.http(code, "列出文件失败") }
        let text = String(data: data, encoding: .utf8) ?? ""
        // Minimal parse: extract hrefs ending in .zip
        var metas: [BackupMeta] = []
        for chunk in text.components(separatedBy: "<") {
            if chunk.hasPrefix("D:href>") || chunk.hasPrefix("href>") {
                let href = chunk.components(separatedBy: ">").dropFirst().joined(separator: ">")
                let name = (href as NSString).lastPathComponent.removingPercentEncoding ?? href
                if name.hasSuffix(".tgz") || name.hasSuffix(".zip") {
                    metas.append(BackupMeta(name: name, source: "webdav"))
                }
            }
        }
        return metas
    }

    func delete(filename: String) async throws {
        let (_, code) = try await request(method: "DELETE", path: config.path + "/" + filename)
        if code >= 400 { throw BackupError.http(code, "删除失败") }
    }
}

// MARK: - S3 (SigV4)

final class S3Client {
    private var config: S3Config
    private var secretKey: String
    private let session = URLSession(configuration: .default)

    init(config: S3Config, secretKey: String) {
        self.config = config
        self.secretKey = secretKey
    }

    private func hostAndURL(key: String) -> (host: String, url: URL)? {
        var ep = config.endpoint.trimmingCharacters(in: .whitespaces)
        if ep.isEmpty { ep = "https://s3.\(config.region).amazonaws.com" }
        while ep.hasSuffix("/") { ep.removeLast() }
        guard let base = URL(string: ep), let host0 = base.host else { return nil }
        let encodedKey = key.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
        if config.usePathStyle {
            guard let u = URL(string: "\(ep)/\(config.bucket)/\(encodedKey)") else { return nil }
            return (host0, u)
        } else {
            let host = "\(config.bucket).\(host0)"
            var comps = URLComponents()
            comps.scheme = base.scheme ?? "https"
            comps.host = host
            comps.path = "/" + encodedKey
            guard let u = comps.url else { return nil }
            return (host, u)
        }
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func hmac(key: Data, message: String) -> Data {
        let k = SymmetricKey(data: key)
        return Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: k))
    }

    private func signedRequest(method: String, key: String, body: Data?) async throws -> (Data, Int) {
        guard let (host, url) = hostAndURL(key: key) else { throw BackupError.invalidConfig("S3 配置无效") }
        let now = Date()
        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.timeZone = TimeZone(secondsFromGMT: 0)
        dateFmt.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let amzDate = dateFmt.string(from: now)
        dateFmt.dateFormat = "yyyyMMdd"
        let dateStamp = dateFmt.string(from: now)

        let payloadHash = sha256Hex(body ?? Data())
        let canonicalURI = url.path.isEmpty ? "/" : url.path
        let canonicalHeaders = "host:\(host)\nx-amz-content-sha256:\(payloadHash)\nx-amz-date:\(amzDate)\n"
        let signedHeaders = "host;x-amz-content-sha256;x-amz-date"
        let canonicalRequest = [method, canonicalURI, "", canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let scope = "\(dateStamp)/\(config.region)/s3/aws4_request"
        let stringToSign = ["AWS4-HMAC-SHA256", amzDate, scope, sha256Hex(Data(canonicalRequest.utf8))].joined(separator: "\n")

        var k = Data("AWS4\(secretKey)".utf8)
        k = hmac(key: k, message: dateStamp)
        k = hmac(key: k, message: config.region)
        k = hmac(key: k, message: "s3")
        k = hmac(key: k, message: "aws4_request")
        let signature = hmac(key: k, message: stringToSign).map { String(format: "%02x", $0) }.joined()

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(host, forHTTPHeaderField: "Host")
        req.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        req.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        req.setValue("AWS4-HMAC-SHA256 Credential=\(config.accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
                     forHTTPHeaderField: "Authorization")
        req.httpBody = body
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (data, code)
        } catch {
            throw BackupError.network(error.localizedDescription)
        }
    }

    func upload(data: Data, filename: String) async throws {
        let (_, code) = try await signedRequest(method: "PUT", key: config.prefix + filename, body: data)
        if code >= 400 { throw BackupError.http(code, "S3 上传失败") }
    }

    func download(filename: String) async throws -> Data {
        let (data, code) = try await signedRequest(method: "GET", key: config.prefix + filename, body: nil)
        if code >= 400 { throw BackupError.http(code, "S3 下载失败") }
        return data
    }

    func list() async throws -> [BackupMeta] {
        // ListObjectsV2 with prefix
        guard let (host, baseURL) = hostAndURL(key: "") else { throw BackupError.invalidConfig("S3 配置无效") }
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "list-type", value: "2"),
            URLQueryItem(name: "prefix", value: config.prefix),
        ]
        guard let url = comps.url else { throw BackupError.invalidConfig("S3 配置无效") }
        // Reuse signing by treating query as part of canonical request is complex;
        // do a signed GET via signedRequest on bucket root with query appended manually.
        // Simpler: sign a GET on the prefix key path is not list; use unsigned-style signed request below.
        let now = Date()
        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.timeZone = TimeZone(secondsFromGMT: 0)
        dateFmt.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let amzDate = dateFmt.string(from: now)
        dateFmt.dateFormat = "yyyyMMdd"
        let dateStamp = dateFmt.string(from: now)
        let payloadHash = sha256Hex(Data())
        let canonicalURI = url.path.isEmpty ? "/" : url.path
        let canonicalQuery = (comps.queryItems ?? []).map { "\($0.name)=\($0.value?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")" }.sorted().joined(separator: "&")
        let canonicalHeaders = "host:\(host)\nx-amz-content-sha256:\(payloadHash)\nx-amz-date:\(amzDate)\n"
        let signedHeaders = "host;x-amz-content-sha256;x-amz-date"
        let canonicalRequest = ["GET", canonicalURI, canonicalQuery, canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let scope = "\(dateStamp)/\(config.region)/s3/aws4_request"
        let stringToSign = ["AWS4-HMAC-SHA256", amzDate, scope, sha256Hex(Data(canonicalRequest.utf8))].joined(separator: "\n")
        var k = Data("AWS4\(secretKey)".utf8)
        k = hmac(key: k, message: dateStamp)
        k = hmac(key: k, message: config.region)
        k = hmac(key: k, message: "s3")
        k = hmac(key: k, message: "aws4_request")
        let signature = hmac(key: k, message: stringToSign).map { String(format: "%02x", $0) }.joined()
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(host, forHTTPHeaderField: "Host")
        req.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        req.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        req.setValue("AWS4-HMAC-SHA256 Credential=\(config.accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
                     forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code >= 400 { throw BackupError.http(code, "S3 列出失败") }
        let text = String(data: data, encoding: .utf8) ?? ""
        var metas: [BackupMeta] = []
        for chunk in text.components(separatedBy: "<Key>") {
            if let end = chunk.firstIndex(of: "<") {
                let key = String(chunk[..<end])
                if key.hasSuffix(".tgz") || key.hasSuffix(".zip") {
                    metas.append(BackupMeta(name: (key as NSString).lastPathComponent, source: "s3"))
                }
            }
        }
        return metas
    }

    func delete(filename: String) async throws {
        let (_, code) = try await signedRequest(method: "DELETE", key: config.prefix + filename, body: nil)
        if code >= 400 { throw BackupError.http(code, "S3 删除失败") }
    }
}
