import Foundation

// MARK: - Server profile (multi-account)

enum AuthMode: String, Codable, CaseIterable {
    case password   // /api/* panel JWT
    case openAPI    // /open/* client_id + client_secret
}

struct ServerProfile: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String = ""
    var baseURL: String = ""          // e.g. https://ql.example.com:5700 or http://192.168.1.10:5700
    var authMode: AuthMode = .password
    var username: String = ""         // password mode
    var clientID: String = ""         // openAPI mode
    // secrets (password / clientSecret) live in Keychain, keyed by profile id
    var useMTLS: Bool = false
    var certName: String = ""         // imported .p12 display name
    var usePrivateCA: Bool = false
    var caName: String = ""
    var allowInsecureHTTP: Bool = false

    var displayName: String { name.isEmpty ? baseURL : name }
}

// MARK: - API envelope

struct APIEnvelope<T: Decodable>: Decodable {
    var code: Int
    var data: T?
    var message: String?
}

struct EmptyData: Codable {}

// Paginated list wrapper used by some endpoints: data: { data: [...], total: n }
struct PagedList<T: Decodable>: Decodable {
    var data: [T]
    var total: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        data = (try? c.decodeIfPresent([T].self, forKey: .data)) ?? []
        total = c.flexInt(.total)
    }
    enum CodingKeys: String, CodingKey { case data, total }
}

// MARK: - Tolerant decoding helpers
// Qinglong returns nulls for many DB fields and sometimes encodes numbers or
// label arrays as strings. These helpers accept number/string/null variants
// so one odd field never fails the whole response.

extension Array where Element: Identifiable, Element.ID == Int {
    /// Drop duplicate ids (keeps first). Duplicate Identifiable ids crash
    /// SwiftUI List diffing ("invalid number of items in section").
    var dedupedByID: [Element] {
        var seen = Set<Int>()
        return filter { seen.insert($0.id).inserted }
    }
}

extension KeyedDecodingContainer {
    func flexInt(_ key: Key) -> Int? {
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return Int(v) }
        if let v = try? decodeIfPresent(String.self, forKey: key) { return Int(v) }
        return nil
    }
    func flexDouble(_ key: Key) -> Double? {
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(String.self, forKey: key) { return Double(v) }
        return nil
    }
    func flexString(_ key: Key) -> String? {
        if let v = try? decodeIfPresent(String.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return String(v) }
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return String(v) }
        return nil
    }
    func flexBool(_ key: Key) -> Bool? {
        if let v = try? decodeIfPresent(Bool.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v != 0 }
        return nil
    }
    func flexStringArray(_ key: Key) -> [String]? {
        if let v = try? decodeIfPresent([String].self, forKey: key) { return v }
        if let s = try? decodeIfPresent(String.self, forKey: key), !s.isEmpty {
            if let d = s.data(using: .utf8),
               let arr = try? JSONDecoder().decode([String].self, from: d) { return arr }
            return [s]
        }
        return nil
    }
}

// MARK: - Auth

struct LoginResult: Decodable {
    var token: String?
    var twoFactor: Bool?
}

struct OpenTokenResult: Decodable {
    var token: String
    var tokenType: String?
    var expiration: Double?
    enum CodingKeys: String, CodingKey {
        case token
        case tokenType = "token_type"
        case expiration
    }
}

struct TwoFactorInit: Decodable {
    var secret: String?
    var url: String?
    var qrCode: String?
    enum CodingKeys: String, CodingKey {
        case secret, url
        case qrCode = "qrcode"
    }
}

// MARK: - User

struct UserInfo: Decodable {
    var username: String?
    var avatar: String?
    var twoFactorActivated: Bool?
    var platform: String?
}

struct LoginLogItem: Decodable, Identifiable {
    var timestamp: Double?
    var ip: String?
    var address: String?
    var platform: String?
    var status: String?          // "success" / "fail"
    var id: String { uniqueID }
    var uniqueID: String { "\(timestamp ?? 0)-\(ip ?? "")-\(platform ?? "")" }
    var isSuccess: Bool { status == "success" }

    enum CodingKeys: String, CodingKey { case timestamp, ip, address, platform, status }
}

extension LoginLogItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = c.flexDouble(.timestamp)
        ip = c.flexString(.ip)
        address = c.flexString(.address)
        platform = c.flexString(.platform)
        status = c.flexString(.status)
    }
}

// MARK: - Cron

struct ExtraSchedule: Codable, Hashable {
    var schedule: String = ""
}

extension ExtraSchedule {
    init(from decoder: Decoder) throws {
        struct Keyed: Decodable { var schedule: String? }
        if let obj = try? Keyed(from: decoder) {
            schedule = obj.schedule ?? ""
        } else if let s = try? String(from: decoder) {
            schedule = s
        } else {
            schedule = ""
        }
    }
}

struct CronItem: Codable, Identifiable, Hashable {
    var id: Int = 0
    var name: String = ""
    var command: String = ""
    var schedule: String = ""
    var extraSchedules: [ExtraSchedule] = []
    var status: Int = 1              // 0 running, 1 idle, 5 disabled
    var labels: [String] = []
    var subID: Int? = nil
    var taskBefore: String = ""
    var taskAfter: String = ""
    var pid: Int? = nil
    var logPath: String = ""
    // Upstream field names are swapped vs. intuition (shell/share.sh
    // handle_task_end → update_cron): `last_execution_time` is the task
    // START timestamp (epoch seconds), `last_running_time` is the run
    // DURATION in seconds.
    var lastDuration: Double? = nil      // wire: last_running_time (seconds)
    var lastStartTime: Double? = nil     // wire: last_execution_time (epoch s)
    var isDisabled: Int = 0
    var isPinned: Int = 0
    var createdAt: String? = nil
    var updatedAt: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, command, schedule, status, labels, pid
        case extraSchedules = "extra_schedules"
        case subID = "sub_id"
        case taskBefore = "task_before"
        case taskAfter = "task_after"
        case logPath = "log_path"
        case lastDuration = "last_running_time"
        case lastStartTime = "last_execution_time"
        case isDisabled, isPinned, createdAt, updatedAt
    }

    var isRunning: Bool { status == 0 }
    // Qinglong CrontabStatus: running=0, idle=1, disabled=2, queued=3.
    var isEnabled: Bool { status != 2 && isDisabled == 0 }
    var statusText: String {
        switch status {
        case 0: return "运行中"
        case 2: return "已禁用"
        case 3: return "排队中"
        default: return isDisabled == 1 ? "已禁用" : "空闲"
        }
    }
}

extension CronItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexInt(.id) ?? 0
        name = c.flexString(.name) ?? ""
        command = c.flexString(.command) ?? ""
        schedule = c.flexString(.schedule) ?? ""
        status = c.flexInt(.status) ?? 1
        labels = c.flexStringArray(.labels) ?? []
        subID = c.flexInt(.subID)
        taskBefore = c.flexString(.taskBefore) ?? ""
        taskAfter = c.flexString(.taskAfter) ?? ""
        pid = c.flexInt(.pid)
        logPath = c.flexString(.logPath) ?? ""
        lastDuration = c.flexDouble(.lastDuration)
        lastStartTime = c.flexDouble(.lastStartTime)
        isDisabled = c.flexInt(.isDisabled) ?? 0
        isPinned = c.flexInt(.isPinned) ?? 0
        createdAt = c.flexString(.createdAt)
        updatedAt = c.flexString(.updatedAt)
        if let arr = try? c.decodeIfPresent([ExtraSchedule].self, forKey: .extraSchedules) {
            extraSchedules = arr
        } else if let s = c.flexString(.extraSchedules), let d = s.data(using: .utf8),
                  let arr = try? JSONDecoder().decode([ExtraSchedule].self, from: d) {
            extraSchedules = arr
        } else {
            extraSchedules = []
        }
    }
}

struct CronPayload: Encodable {
    var id: Int?
    var name: String
    var command: String
    var schedule: String
    var labels: [String]
    var extraSchedules: [ExtraSchedule]
    var taskBefore: String
    var taskAfter: String
    enum CodingKeys: String, CodingKey {
        case id, name, command, schedule, labels
        case extraSchedules = "extra_schedules"
        case taskBefore = "task_before"
        case taskAfter = "task_after"
    }
}

struct CronViewFilter: Codable, Hashable {
    var property: String = ""
    var operation: String = "eq"
    var value: String = ""
}

extension CronViewFilter {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        property = c.flexString(.property) ?? ""
        operation = c.flexString(.operation) ?? "eq"
        value = c.flexString(.value) ?? ""
    }
    enum CodingKeys: String, CodingKey { case property, operation, value }
}

struct CronViewSort: Codable, Hashable {
    var property: String = ""
    var type: String = "ASC"
}

extension CronViewSort {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        property = c.flexString(.property) ?? ""
        type = c.flexString(.type) ?? "ASC"
    }
    enum CodingKeys: String, CodingKey { case property, type }
}

struct CronView: Codable, Identifiable, Hashable {
    var id: Int = 0
    var name: String = ""
    var filters: [CronViewFilter] = []
    var sorts: [CronViewSort] = []

    enum CodingKeys: String, CodingKey { case id, name, filters, sorts }
}

extension CronView {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexInt(.id) ?? 0
        name = c.flexString(.name) ?? ""
        if let v = try? c.decodeIfPresent([CronViewFilter].self, forKey: .filters) {
            filters = v
        } else if let s = c.flexString(.filters), let d = s.data(using: .utf8) {
            filters = (try? JSONDecoder().decode([CronViewFilter].self, from: d)) ?? []
        } else { filters = [] }
        if let v = try? c.decodeIfPresent([CronViewSort].self, forKey: .sorts) {
            sorts = v
        } else if let s = c.flexString(.sorts), let d = s.data(using: .utf8) {
            sorts = (try? JSONDecoder().decode([CronViewSort].self, from: d)) ?? []
        } else { sorts = [] }
    }
}

// MARK: - Env

struct EnvItem: Codable, Identifiable, Hashable {
    var id: Int = 0
    var name: String = ""
    var value: String = ""
    var remarks: String = ""
    var labels: [String] = []
    var status: Int = 0              // 0 enabled, 1 disabled
    var isPinned: Int = 0
    var position: Double? = nil
    var createdAt: String? = nil
    var updatedAt: String? = nil
    var isEnabled: Bool { status == 0 }

    enum CodingKeys: String, CodingKey {
        case id, name, value, remarks, labels, status, isPinned, position, createdAt, updatedAt
    }
}

extension EnvItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexInt(.id) ?? 0
        name = c.flexString(.name) ?? ""
        value = c.flexString(.value) ?? ""
        remarks = c.flexString(.remarks) ?? ""
        labels = c.flexStringArray(.labels) ?? []
        status = c.flexInt(.status) ?? 0
        isPinned = c.flexInt(.isPinned) ?? 0
        position = c.flexDouble(.position)
        createdAt = c.flexString(.createdAt)
        updatedAt = c.flexString(.updatedAt)
    }
}

struct EnvPayload: Encodable {
    var id: Int?
    var name: String
    var value: String
    var remarks: String
    var labels: [String] = []
}

// MARK: - Subscription

struct IntervalSchedule: Codable, Hashable {
    var type: String = "days"        // days / hours / minutes / seconds
    var value: Int = 1
}

extension IntervalSchedule {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.flexString(.type) ?? "days"
        value = c.flexInt(.value) ?? 1
    }
    enum CodingKeys: String, CodingKey { case type, value }
}

struct PullOption: Codable, Hashable {
    var username: String? = nil
    var password: String? = nil
    var privateKey: String? = nil
    enum CodingKeys: String, CodingKey {
        case username, password
        case privateKey = "private_key"
    }
}

struct SubscriptionItem: Codable, Identifiable, Hashable {
    var id: Int = 0
    var name: String = ""
    var url: String = ""
    var schedule: String = ""
    var scheduleType: String = "crontab"   // crontab / interval
    var intervalSchedule: IntervalSchedule? = nil
    var type: String = "public-repo"       // public-repo / private-repo / file
    var branch: String = ""
    var whitelist: String = ""
    var blacklist: String = ""
    var dependences: String = ""
    var extensions: String = ""
    var subBefore: String = ""
    var subAfter: String = ""
    var status: Int = 1                    // 0 running, 1 idle, 5 disabled
    var pullType: String? = nil            // ssh-key / user-pwd
    var pullOption: PullOption? = nil
    var pid: Int? = nil
    var logPath: String = ""
    var isDisabled: Int = 0
    var alias: String = ""
    var autoAddCron: Bool? = nil
    var autoDelCron: Bool? = nil
    var createdAt: String? = nil
    var updatedAt: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, url, schedule, type, branch, whitelist, blacklist
        case dependences, extensions, status, pid, alias, autoAddCron, autoDelCron
        case createdAt, updatedAt
        case scheduleType = "schedule_type"
        case intervalSchedule = "interval_schedule"
        case subBefore = "sub_before"
        case subAfter = "sub_after"
        case pullType = "pull_type"
        case pullOption = "pull_option"
        case logPath = "log_path"
        case isDisabled
    }

    var isRunning: Bool { status == 0 }
    // Qinglong SubscriptionStatus: running=0, idle=1, disabled=2, queued=3.
    var isEnabled: Bool { status != 2 && isDisabled == 0 }
    var typeText: String {
        switch type {
        case "public-repo": return "公开仓库"
        case "private-repo": return "私有仓库"
        case "file": return "单文件"
        default: return type
        }
    }
}

extension SubscriptionItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexInt(.id) ?? 0
        name = c.flexString(.name) ?? ""
        url = c.flexString(.url) ?? ""
        schedule = c.flexString(.schedule) ?? ""
        scheduleType = c.flexString(.scheduleType) ?? "crontab"
        type = c.flexString(.type) ?? "public-repo"
        branch = c.flexString(.branch) ?? ""
        whitelist = c.flexString(.whitelist) ?? ""
        blacklist = c.flexString(.blacklist) ?? ""
        dependences = c.flexString(.dependences) ?? ""
        extensions = c.flexString(.extensions) ?? ""
        subBefore = c.flexString(.subBefore) ?? ""
        subAfter = c.flexString(.subAfter) ?? ""
        status = c.flexInt(.status) ?? 1
        pullType = c.flexString(.pullType)
        pid = c.flexInt(.pid)
        logPath = c.flexString(.logPath) ?? ""
        isDisabled = c.flexInt(.isDisabled) ?? 0
        alias = c.flexString(.alias) ?? ""
        autoAddCron = c.flexBool(.autoAddCron)
        autoDelCron = c.flexBool(.autoDelCron)
        createdAt = c.flexString(.createdAt)
        updatedAt = c.flexString(.updatedAt)
        if let v = try? c.decodeIfPresent(IntervalSchedule.self, forKey: .intervalSchedule) {
            intervalSchedule = v
        } else if let s = c.flexString(.intervalSchedule), let d = s.data(using: .utf8) {
            intervalSchedule = try? JSONDecoder().decode(IntervalSchedule.self, from: d)
        } else {
            intervalSchedule = nil
        }
        if let v = try? c.decodeIfPresent(PullOption.self, forKey: .pullOption) {
            pullOption = v
        } else if let s = c.flexString(.pullOption), let d = s.data(using: .utf8) {
            pullOption = try? JSONDecoder().decode(PullOption.self, from: d)
        } else {
            pullOption = nil
        }
    }
}

struct SubscriptionPayload: Encodable {
    var id: Int?
    var name: String
    var url: String
    var schedule: String
    var scheduleType: String
    var intervalSchedule: IntervalSchedule?
    var type: String
    var branch: String
    var whitelist: String
    var blacklist: String
    var dependences: String
    var extensions: String
    var subBefore: String
    var subAfter: String
    var pullType: String?
    var pullOption: PullOption?
    var alias: String
    var autoAddCron: Bool
    var autoDelCron: Bool
    enum CodingKeys: String, CodingKey {
        case id, name, url, schedule, type, branch, whitelist, blacklist
        case dependences, extensions, alias, autoAddCron, autoDelCron
        case scheduleType = "schedule_type"
        case intervalSchedule = "interval_schedule"
        case subBefore = "sub_before"
        case subAfter = "sub_after"
        case pullType = "pull_type"
        case pullOption = "pull_option"
    }
}

// MARK: - Scripts

struct ScriptNode: Decodable, Identifiable, Hashable {
    var title: String = ""
    var key: String = ""
    var type: String = "file"        // file / directory
    var parent: String = ""
    var children: [ScriptNode]? = nil
    var id: String { parent.isEmpty ? key : parent + "/" + key }
    var isDirectory: Bool { type == "directory" }
    var path: String { parent }
    var filename: String { title }

    enum CodingKeys: String, CodingKey { case title, key, type, parent, children }
}

extension ScriptNode {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.flexString(.title) ?? ""
        key = c.flexString(.key) ?? title
        type = c.flexString(.type) ?? "file"
        parent = c.flexString(.parent) ?? ""
        children = try? c.decodeIfPresent([ScriptNode].self, forKey: .children)
    }
}

struct ScriptSavePayload: Encodable {
    var filename: String
    var content: String
    var path: String
}

struct ScriptRefPayload: Encodable {
    var filename: String
    var path: String
    // /scripts/run writes this content to a .swap copy and runs that;
    // omitting it runs an empty file. /scripts/stop accepts an optional pid.
    var content: String? = nil
    var pid: Int? = nil
}

struct ScriptRenamePayload: Encodable {
    var filename: String
    var path: String
    var newFilename: String
}

// MARK: - Dependencies

struct DependencyItem: Codable, Identifiable, Hashable {
    var id: Int = 0
    var name: String = ""
    var type: Int = 0                // 0 Node, 1 Python, 2 Linux
    var status: Int = 0              // 0 installing, 1 installed, 2 failed, 3 removing, 5 removed
    var log: [String]? = nil
    var remark: String = ""
    var createdAt: String? = nil
    var updatedAt: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, type, status, log, remark, createdAt, updatedAt
    }

    var typeText: String {
        switch type {
        case 0: return "Node.js"
        case 1: return "Python"
        case 2: return "Linux"
        default: return "其他"
        }
    }
    var statusText: String {
        switch status {
        case 0: return "安装中"
        case 1: return "已安装"
        case 2: return "安装失败"
        case 3: return "卸载中"
        case 5: return "已卸载"
        default: return "未知"
        }
    }
}

extension DependencyItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexInt(.id) ?? 0
        name = c.flexString(.name) ?? ""
        type = c.flexInt(.type) ?? 0
        status = c.flexInt(.status) ?? 0
        log = c.flexStringArray(.log)
        remark = c.flexString(.remark) ?? ""
        createdAt = c.flexString(.createdAt)
        updatedAt = c.flexString(.updatedAt)
    }
}

struct DependencyPayload: Encodable {
    var name: String
    var type: Int
    var remark: String
}

// MARK: - Configs

struct ConfigSavePayload: Encodable {
    var name: String
    var content: String
}

// MARK: - Logs

struct LogNode: Decodable, Identifiable, Hashable {
    var title: String = ""
    var key: String = ""
    var type: String = "file"
    var parent: String = ""
    var children: [LogNode]? = nil
    var id: String { fullPath }
    var isDirectory: Bool { type == "directory" }
    // readDirs already puts the full relative path in `key`
    // (path.join(relativePath, name)); `parent` is just the containing dir.
    var fullPath: String { key.isEmpty ? (parent.isEmpty ? title : parent + "/" + title) : key }

    enum CodingKeys: String, CodingKey { case title, key, type, parent, children }
}

extension LogNode {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.flexString(.title) ?? ""
        key = c.flexString(.key) ?? title
        type = c.flexString(.type) ?? "file"
        parent = c.flexString(.parent) ?? ""
        children = try? c.decodeIfPresent([LogNode].self, forKey: .children)
    }
}

/// One chunk of a (possibly still growing) log file. New panels return
/// this object from /crons/:id/log with a cursor for incremental follow
/// reads (see back/shared/logReader.ts); older panels return the whole
/// log as a plain string, wrapped client-side with `fullContent = true`.
struct LogChunk: Decodable {
    var content: String = ""
    var status: String? = nil        // "running" / "completed" / "notFound" / "ignored"
    var offset: Int = 0
    var nextOffset: Int = 0
    var total: Int = 0
    var truncated: Bool = false
    var cursor: String? = nil
    var reset: Bool = false
    var logPath: String? = nil
    var fullContent: Bool = false    // client-side only, not decoded

    enum CodingKeys: String, CodingKey {
        case content, status, offset, nextOffset, total, truncated, cursor, reset, logPath
    }
}

extension LogChunk {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        content = c.flexString(.content) ?? ""
        status = c.flexString(.status)
        offset = c.flexInt(.offset) ?? 0
        nextOffset = c.flexInt(.nextOffset) ?? 0
        total = c.flexInt(.total) ?? 0
        truncated = c.flexBool(.truncated) ?? false
        cursor = c.flexString(.cursor)
        reset = c.flexBool(.reset) ?? false
        logPath = c.flexString(.logPath)
    }

    init(fullContent text: String) {
        content = text
        fullContent = true
    }
}

// MARK: - System

struct SystemInfo: Decodable {
    var isInitialized: Bool?
    var version: String?
    var publishTime: Double?
    var branch: String?
    var changeLog: String?
    var changeLogLink: String?
}

// Panel system config (fields live under `info` in the API response;
// see Qinglong back/data/system.ts SystemConfigInfo).
struct SystemConfig: Codable {
    var lang: String? = nil
    var panelTitle: String? = nil
    var cronConcurrency: Int? = nil
    var timezone: String? = nil
    var globalSshKey: String? = nil
    var runningInstanceRetentionDays: Int? = nil
    var cronStatRetentionDays: Int? = nil
    var logRemoveFrequency: Int? = nil
    var dependenceProxy: String? = nil
    var nodeMirror: String? = nil
    var pythonMirror: String? = nil
    var linuxMirror: String? = nil
    enum CodingKeys: String, CodingKey {
        case lang, panelTitle, cronConcurrency, timezone
        case globalSshKey, runningInstanceRetentionDays, cronStatRetentionDays
        case logRemoveFrequency, dependenceProxy, nodeMirror, pythonMirror, linuxMirror
    }
}

extension SystemConfig {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lang = c.flexString(.lang)
        panelTitle = c.flexString(.panelTitle)
        cronConcurrency = c.flexInt(.cronConcurrency)
        timezone = c.flexString(.timezone)
        globalSshKey = c.flexString(.globalSshKey)
        runningInstanceRetentionDays = c.flexInt(.runningInstanceRetentionDays)
        cronStatRetentionDays = c.flexInt(.cronStatRetentionDays)
        logRemoveFrequency = c.flexInt(.logRemoveFrequency)
        dependenceProxy = c.flexString(.dependenceProxy)
        nodeMirror = c.flexString(.nodeMirror)
        pythonMirror = c.flexString(.pythonMirror)
        linuxMirror = c.flexString(.linuxMirror)
    }
}

struct UpdateCheckInfo: Decodable {
    var hasNewVersion: Bool?
    var lastVersion: String?
    var lastLog: String?
    var lastLogLink: String?
}

// MARK: - Script history (server-side, Qinglong back/shared/scriptHistory.ts)

struct ScriptHistoryVersion: Decodable, Identifiable {
    var id: String
    var createdAt: String?
    var source: String?      // baseline / save / restore / external
    var hash: String?
    var size: Int?
    var identical: Bool?
    var content: String?     // only present in detail responses
}

struct ScriptHistoryList: Decodable {
    var versions: [ScriptHistoryVersion] = []
    var currentHash: String?
    var limit: Int?
}

struct ScriptHistoryDetail: Decodable {
    var version: ScriptHistoryVersion?
    var current: String?
    var currentHash: String?
}

struct ScriptRestoreResult: Decodable {
    var content: String?
    var changed: Bool?
    var historyRecorded: Bool?
}

// MARK: - Dashboard
// Shapes verified against Qinglong back/api/dashboard.ts.

struct DashboardOverview: Decodable {
    var total: Int?
    var enabled: Int?
    var disabled: Int?
    var todayRuns: Int?
    var todaySuccess: Int?
    var todayFail: Int?
    var todayStopped: Int?
    var successRate: String?     // server sends a string like "85.0"
    var avgTime: Double?
    var serverNow: Double?
    var sampledAt: Double?
    var expiresAt: Double?

    enum CodingKeys: String, CodingKey {
        case total, enabled, disabled, todayRuns, todaySuccess, todayFail
        case todayStopped, successRate, avgTime, serverNow, sampledAt, expiresAt
    }
}

extension DashboardOverview {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = c.flexInt(.total)
        enabled = c.flexInt(.enabled)
        disabled = c.flexInt(.disabled)
        todayRuns = c.flexInt(.todayRuns)
        todaySuccess = c.flexInt(.todaySuccess)
        todayFail = c.flexInt(.todayFail)
        todayStopped = c.flexInt(.todayStopped)
        successRate = c.flexString(.successRate)
        avgTime = c.flexDouble(.avgTime)
        serverNow = c.flexDouble(.serverNow)
        sampledAt = c.flexDouble(.sampledAt)
        expiresAt = c.flexDouble(.expiresAt)
    }
}

struct TrendPoint: Decodable, Identifiable {
    var date: String = ""
    var total: Int = 0
    var success: Int = 0
    var fail: Int = 0
    var id: String { date }

    enum CodingKeys: String, CodingKey { case date, total, success, fail }
}

extension TrendPoint {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = c.flexString(.date) ?? ""
        total = c.flexInt(.total) ?? 0
        success = c.flexInt(.success) ?? 0
        fail = c.flexInt(.fail) ?? 0
    }
}

struct TopTask: Decodable, Identifiable {
    var rank: Int = 0
    var name: String = ""
    var avgTime: Double? = nil
    var maxTime: Double? = nil
    var runCount: Int? = nil
    var successRate: String? = nil
    var id: String { "\(rank)-\(name)" }

    enum CodingKeys: String, CodingKey {
        case rank, name, avgTime, maxTime, runCount, successRate
    }
}

extension TopTask {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rank = c.flexInt(.rank) ?? 0
        name = c.flexString(.name) ?? ""
        avgTime = c.flexDouble(.avgTime)
        maxTime = c.flexDouble(.maxTime)
        runCount = c.flexInt(.runCount)
        successRate = c.flexString(.successRate)
    }
}

struct RunningTask: Decodable, Identifiable {
    var instanceId: Int?
    var id: Int = 0
    var name: String = ""
    var pid: Int?
    var elapsed: Double?
    var logPath: String?

    enum CodingKeys: String, CodingKey {
        case instanceId, id, name, pid, elapsed, logPath
    }
}

extension RunningTask {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instanceId = c.flexInt(.instanceId)
        id = c.flexInt(.id) ?? 0
        name = c.flexString(.name) ?? ""
        pid = c.flexInt(.pid)
        elapsed = c.flexDouble(.elapsed)
        logPath = c.flexString(.logPath)
    }
}

struct IdleTask: Decodable, Identifiable {
    var id: Int = 0
    var name: String = ""
    var lastRun: String?

    enum CodingKeys: String, CodingKey { case id, name, lastRun }
}

extension IdleTask {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexInt(.id) ?? 0
        name = c.flexString(.name) ?? ""
        lastRun = c.flexString(.lastRun)
    }
}

struct RuntimeInfo: Decodable {
    var runningCount: Int?
    var queuedCount: Int?
    var queuedTasks: Int?
    var running: [RunningTask] = []
    var idleTasks: [IdleTask] = []

    enum CodingKeys: String, CodingKey {
        case runningCount, queuedCount, queuedTasks, running, idleTasks
    }
}

extension RuntimeInfo {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runningCount = c.flexInt(.runningCount)
        queuedCount = c.flexInt(.queuedCount)
        queuedTasks = c.flexInt(.queuedTasks)
        running = (try? c.decodeIfPresent([RunningTask].self, forKey: .running)) ?? []
        idleTasks = (try? c.decodeIfPresent([IdleTask].self, forKey: .idleTasks)) ?? []
    }
}

struct SystemRuntime: Decodable {
    var platform: String?
    var uptime: Double?
    var heapUsed: Double?
    var heapTotal: Double?
    var loadAvg: [Double]?

    enum CodingKeys: String, CodingKey {
        case platform, uptime, heapUsed, heapTotal, loadAvg
    }
}

extension SystemRuntime {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        platform = c.flexString(.platform)
        uptime = c.flexDouble(.uptime)
        heapUsed = c.flexDouble(.heapUsed)
        heapTotal = c.flexDouble(.heapTotal)
        loadAvg = try? c.decodeIfPresent([Double].self, forKey: .loadAvg)
    }
}

struct LabelStat: Decodable, Identifiable {
    var label: String = ""
    var count: Int = 0
    var todayRuns: Int = 0
    var successRate: String?
    var avgTime: Double?
    var id: String { label }

    enum CodingKeys: String, CodingKey {
        case label, count, todayRuns, successRate, avgTime
    }
}

extension LabelStat {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = c.flexString(.label) ?? ""
        count = c.flexInt(.count) ?? 0
        todayRuns = c.flexInt(.todayRuns) ?? 0
        successRate = c.flexString(.successRate)
        avgTime = c.flexDouble(.avgTime)
    }
}

// MARK: - Apps (OpenAPI applications)

struct AppItem: Codable, Identifiable, Hashable {
    var id: Int = 0
    var name: String = ""
    var clientID: String = ""
    var clientSecret: String = ""
    var scopes: [String] = []
    var createdAt: String? = nil
    var updatedAt: String? = nil
    enum CodingKeys: String, CodingKey {
        case id, name, scopes, createdAt, updatedAt
        case clientID = "client_id"
        case clientSecret = "client_secret"
    }
}

extension AppItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexInt(.id) ?? 0
        name = c.flexString(.name) ?? ""
        clientID = c.flexString(.clientID) ?? ""
        clientSecret = c.flexString(.clientSecret) ?? ""
        scopes = c.flexStringArray(.scopes) ?? []
        createdAt = c.flexString(.createdAt)
        updatedAt = c.flexString(.updatedAt)
    }
}

struct AppPayload: Encodable {
    var id: Int?
    var name: String
    var scopes: [String]
}

let allScopes: [(key: String, label: String)] = [
    ("crons", "定时任务"),
    ("envs", "环境变量"),
    ("subscriptions", "订阅管理"),
    ("scripts", "脚本管理"),
    ("configs", "配置文件"),
    ("dependencies", "依赖管理"),
    ("logs", "日志管理"),
    ("system", "系统设置"),
    ("apps", "应用管理"),
    ("dashboard", "仪表盘"),
]

// MARK: - Notification

// Notification channel config; field names mirror Qinglong back/data/notify.ts.
struct NotificationConfig: Codable {
    var type: String = ""
    // Gotify
    var gotifyUrl: String? = nil
    var gotifyToken: String? = nil
    var gotifyPriority: Int? = nil
    // go-cqhttp
    var goCqHttpBotUrl: String? = nil
    var goCqHttpBotToken: String? = nil
    var goCqHttpBotQq: String? = nil
    // Server酱
    var serverChanKey: String? = nil
    // PushDeer
    var pushDeerKey: String? = nil
    var pushDeerUrl: String? = nil
    // Synology Chat (type: chat)
    var synologyChatUrl: String? = nil
    // Bark
    var barkPush: String? = nil
    var barkIcon: String? = nil
    var barkSound: String? = nil
    var barkGroup: String? = nil
    var barkLevel: String? = nil
    var barkUrl: String? = nil
    var barkArchive: String? = nil
    // Telegram
    var telegramBotToken: String? = nil
    var telegramBotUserId: String? = nil
    var telegramBotProxyHost: String? = nil
    var telegramBotProxyPort: String? = nil
    var telegramBotProxyAuth: String? = nil
    var telegramBotApiHost: String? = nil
    // 钉钉
    var dingtalkBotToken: String? = nil
    var dingtalkBotSecret: String? = nil
    // 企业微信
    var weWorkBotKey: String? = nil
    var weWorkAppKey: String? = nil
    var weWorkOrigin: String? = nil
    // 智能微秘书
    var aibotkKey: String? = nil
    var aibotkType: String? = nil
    var aibotkName: String? = nil
    // iGot
    var iGotPushKey: String? = nil
    // PushPlus
    var pushPlusToken: String? = nil
    var pushPlusUser: String? = nil
    var pushPlusTemplate: String? = nil
    var pushplusChannel: String? = nil
    var pushplusWebhook: String? = nil
    var pushplusCallbackUrl: String? = nil
    var pushplusTo: String? = nil
    // 微加机器人
    var wePlusBotToken: String? = nil
    var wePlusBotReceiver: String? = nil
    var wePlusBotVersion: String? = nil
    // 邮箱
    var emailService: String? = nil
    var emailUser: String? = nil
    var emailPass: String? = nil
    var emailTo: String? = nil
    // PushMe
    var pushMeKey: String? = nil
    var pushMeUrl: String? = nil
    // 飞书
    var larkKey: String? = nil
    var larkSecret: String? = nil
    // Webhook
    var webhookUrl: String? = nil
    var webhookMethod: String? = nil
    var webhookContentType: String? = nil
    var webhookHeaders: String? = nil
    var webhookBody: String? = nil
    // Chronocat
    var chronocatURL: String? = nil
    var chronocatQQ: String? = nil
    var chronocatToken: String? = nil
    // ntfy
    var ntfyUrl: String? = nil
    var ntfyTopic: String? = nil
    var ntfyPriority: String? = nil
    var ntfyToken: String? = nil
    var ntfyUsername: String? = nil
    var ntfyPassword: String? = nil
    var ntfyActions: String? = nil
    // WxPusher
    var wxPusherBotAppToken: String? = nil
    var wxPusherBotTopicIds: String? = nil
    var wxPusherBotUids: String? = nil
    var wxPusherSptList: String? = nil
    // OpeniLink
    var openiLinkAppToken: String? = nil
    var openiLinkHubUrl: String? = nil
    var openiLinkContextToken: String? = nil
    // wpush
    var wpushApiKey: String? = nil
    var wpushChannel: String? = nil
    var wpushTopicCode: String? = nil
}

let notificationTypes: [(key: String, label: String)] = [
    ("", "未配置"),
    ("gotify", "Gotify"),
    ("goCqHttpBot", "go-cqhttp"),
    ("serverChan", "Server酱"),
    ("pushDeer", "PushDeer"),
    ("bark", "Bark"),
    ("chat", "Synology Chat"),
    ("telegramBot", "Telegram"),
    ("dingtalkBot", "钉钉机器人"),
    ("weWorkBot", "企业微信机器人"),
    ("weWorkApp", "企业微信应用"),
    ("aibotk", "智能微秘书"),
    ("iGot", "iGot"),
    ("pushPlus", "PushPlus"),
    ("wePlusBot", "微加机器人"),
    ("email", "邮箱"),
    ("pushMe", "PushMe"),
    ("feishu", "飞书"),
    ("webhook", "Webhook"),
    ("Chronocat", "Chronocat"),
    ("ntfy", "ntfy"),
    ("wxPusherBot", "WxPusher"),
    ("openiLink", "OpeniLink"),
    ("wpush", "wpush"),
]

// MARK: - Backup

struct BackupMeta: Codable, Identifiable {
    var id: String = UUID().uuidString
    var name: String = ""
    var createdAt: Date = Date()
    var size: Int = 0
    var source: String = ""       // local / webdav / s3
    var serverName: String = ""
}

struct WebDAVConfig: Codable {
    var url: String = ""
    var username: String = ""
    var password: String = ""     // stored in Keychain separately in real use; kept here for export of settings
    var path: String = "/qinglong-backup"
}

struct S3Config: Codable {
    var endpoint: String = ""     // https://s3.amazonaws.com or custom
    var region: String = "us-east-1"
    var bucket: String = ""
    var accessKey: String = ""
    var secretKey: String = ""    // Keychain in real use
    var prefix: String = "qinglong-backup/"
    var usePathStyle: Bool = false
}

// MARK: - MCP

struct MCPAuditEntry: Codable, Identifiable {
    var id: String = UUID().uuidString
    var time: Date = Date()
    var agent: String = ""
    var tool: String = ""
    var action: String = ""
    var detail: String = ""       // desensitized
    var allowed: Bool = true
}

struct MCPAgent: Codable, Identifiable {
    var id: String = UUID().uuidString
    var name: String = ""
    var tokenHash: String = ""        // SHA-256 of the token; plaintext shown once at creation
    var profileID: String = ""        // bound server profile (account)
    var readOnly: Bool = true
    var enabled: Bool = true
}
