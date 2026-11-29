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
    var id: Int?
    var ip: String?
    var address: String?
    var platform: String?
    var status: Int?
    var createdAt: String?
    var uniqueID: String { "\(id ?? 0)-\(createdAt ?? "")-\(ip ?? "")" }
}

// MARK: - Cron

struct ExtraSchedule: Codable, Hashable {
    var schedule: String = ""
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
    var lastRunningTime: Double? = nil
    var lastExecutionTime: Double? = nil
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
        case lastRunningTime = "last_running_time"
        case lastExecutionTime = "last_execution_time"
        case isDisabled, isPinned, createdAt, updatedAt
    }

    var isRunning: Bool { status == 0 }
    var isEnabled: Bool { status != 5 && isDisabled == 0 }
    var statusText: String {
        switch status {
        case 0: return "运行中"
        case 5: return "已禁用"
        default: return "空闲"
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

struct CronViewSort: Codable, Hashable {
    var property: String = ""
    var type: String = "ASC"
}

struct CronView: Codable, Identifiable, Hashable {
    var id: Int = 0
    var name: String = ""
    var filters: [CronViewFilter] = []
    var sorts: [CronViewSort] = []
}

// MARK: - Env

struct EnvItem: Codable, Identifiable, Hashable {
    var id: Int = 0
    var name: String = ""
    var value: String = ""
    var remarks: String = ""
    var status: Int = 0              // 0 enabled, 1 disabled
    var isPinned: Int = 0
    var position: Double? = nil
    var createdAt: String? = nil
    var updatedAt: String? = nil
    var isEnabled: Bool { status == 0 }
}

struct EnvPayload: Encodable {
    var id: Int?
    var name: String
    var value: String
    var remarks: String
}

// MARK: - Subscription

struct IntervalSchedule: Codable, Hashable {
    var type: String = "days"        // days / hours / minutes / seconds
    var value: Int = 1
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
        case isDisabled = "is_disabled"
    }

    var isRunning: Bool { status == 0 }
    var isEnabled: Bool { status != 5 && isDisabled == 0 }
    var typeText: String {
        switch type {
        case "public-repo": return "公开仓库"
        case "private-repo": return "私有仓库"
        case "file": return "单文件"
        default: return type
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
}

struct ScriptSavePayload: Encodable {
    var filename: String
    var content: String
    var path: String
}

struct ScriptRefPayload: Encodable {
    var filename: String
    var path: String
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
    var id: String { parent.isEmpty ? key : parent + "/" + key }
    var isDirectory: Bool { type == "directory" }
    var fullPath: String { parent.isEmpty ? key : parent + "/" + key }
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

struct SystemConfig: Codable {
    var lang: String? = nil
    var panelTitle: String? = nil
    var maxConcurrent: Int? = nil
    var cronConcurrency: Int? = nil
    var timezone: String? = nil
    var globalSshKey: String? = nil
    var runningInstanceRetentionDays: Int? = nil
    var logRemoveFrequency: Int? = nil
    var cronStatFrequency: Int? = nil
    enum CodingKeys: String, CodingKey {
        case lang, panelTitle, maxConcurrent, cronConcurrency, timezone
        case globalSshKey, runningInstanceRetentionDays, logRemoveFrequency, cronStatFrequency
    }
}

// MARK: - Dashboard

struct DashboardOverview: Decodable {
    var taskCount: Int?
    var runningCount: Int?
    var todayRunCount: Int?
    var todaySuccessCount: Int?
    var todayFailCount: Int?
    var envCount: Int?
    var subscriptionCount: Int?
    var scriptCount: Int?
    var dependencyCount: Int?
    var avgRunTime: Double?
    var successRate: Double?
    enum CodingKeys: String, CodingKey {
        case taskCount = "task_count"
        case runningCount = "running_count"
        case todayRunCount = "today_run_count"
        case todaySuccessCount = "today_success_count"
        case todayFailCount = "today_fail_count"
        case envCount = "env_count"
        case subscriptionCount = "subscription_count"
        case scriptCount = "script_count"
        case dependencyCount = "dependency_count"
        case avgRunTime = "avg_run_time"
        case successRate = "success_rate"
    }
}

struct TrendPoint: Decodable, Identifiable {
    var date: String = ""
    var count: Int = 0
    var success: Int = 0
    var fail: Int = 0
    var id: String { date }
}

struct TopTask: Decodable, Identifiable {
    var id: Int?
    var name: String = ""
    var command: String?
    var count: Int?
    var totalTime: Double?
    var avgTime: Double?
    var uniqueID: String { "\(id ?? 0)-\(name)" }
    enum CodingKeys: String, CodingKey {
        case id, name, command, count
        case totalTime = "total_time"
        case avgTime = "avg_time"
    }
}

struct RuntimeInfo: Decodable {
    var uptime: Double?
    var cpuUsage: Double?
    var memoryTotal: Double?
    var memoryUsed: Double?
    var diskTotal: Double?
    var diskUsed: Double?
    var loadAverage: [Double]?
    enum CodingKeys: String, CodingKey {
        case uptime
        case cpuUsage = "cpu_usage"
        case memoryTotal = "memory_total"
        case memoryUsed = "memory_used"
        case diskTotal = "disk_total"
        case diskUsed = "disk_used"
        case loadAverage = "load_average"
    }
}

struct LabelStat: Decodable, Identifiable {
    var label: String = ""
    var count: Int = 0
    var id: String { label }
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

struct NotificationConfig: Codable {
    var type: String = ""
    var gotifyUrl: String? = nil
    var gotifyToken: String? = nil
    var gotifyPriority: Int? = nil
    var goCqHttpBotUrl: String? = nil
    var goCqHttpBotToken: String? = nil
    var goCqHttpBotQq: String? = nil
    var serverChanKey: String? = nil
    var pushDeerKey: String? = nil
    var pushDeerUrl: String? = nil
    var barkPush: String? = nil
    var barkIcon: String? = nil
    var barkSound: String? = nil
    var barkGroup: String? = nil
    var barkLevel: String? = nil
    var chatUrl: String? = nil
    var chatToken: String? = nil
    var telegramBotToken: String? = nil
    var telegramBotUserId: String? = nil
    var telegramBotProxy: String? = nil
    var telegramBotApiHost: String? = nil
    var dingtalkBotToken: String? = nil
    var dingtalkBotSecret: String? = nil
    var weWorkBotKey: String? = nil
    var weWorkAppKey: String? = nil
    var aibotkKey: String? = nil
    var aibotkType: String? = nil
    var aibotkName: String? = nil
}

let notificationTypes: [(key: String, label: String)] = [
    ("", "未配置"),
    ("gotify", "Gotify"),
    ("goCqHttpBot", "go-cqhttp"),
    ("serverChan", "Server酱"),
    ("pushDeer", "PushDeer"),
    ("bark", "Bark"),
    ("chat", "Chat"),
    ("telegramBot", "Telegram"),
    ("dingtalkBot", "钉钉机器人"),
    ("weWorkBot", "企业微信机器人"),
    ("weWorkApp", "企业微信应用"),
    ("aibotk", "智能微秘书"),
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
