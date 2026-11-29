import SwiftUI

/// App-wide appearance settings (accent color + color scheme), mirroring
/// AzureQL's dynamic-color + light/dark experience.
final class ThemeSettings: ObservableObject {
    @AppStorage("theme.accent") var accentName: String = "azure"
    @AppStorage("theme.scheme") var schemeName: String = "system"   // system / light / dark
    @AppStorage("theme.fontScale") var fontScale: Double = 1.0

    var accent: Color {
        switch accentName {
        case "azure": return Color(red: 0.10, green: 0.45, blue: 0.95)
        case "teal": return Color(red: 0.0, green: 0.62, blue: 0.58)
        case "green": return Color(red: 0.15, green: 0.68, blue: 0.32)
        case "orange": return Color(red: 0.95, green: 0.50, blue: 0.10)
        case "pink": return Color(red: 0.92, green: 0.30, blue: 0.55)
        case "purple": return Color(red: 0.55, green: 0.35, blue: 0.95)
        case "red": return Color(red: 0.90, green: 0.25, blue: 0.25)
        default: return .accentColor
        }
    }

    var colorScheme: ColorScheme? {
        switch schemeName {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

let accentOptions: [(key: String, label: String)] = [
    ("azure", "Azure 蓝"),
    ("teal", "青绿"),
    ("green", "翠绿"),
    ("orange", "橙"),
    ("pink", "粉"),
    ("purple", "紫"),
    ("red", "红"),
]

// Shared small helpers

extension View {
    func cardStyle() -> some View {
        self
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(12)
    }
}

func formatBytes(_ bytes: Double?) -> String {
    guard let b = bytes else { return "-" }
    let units = ["B", "KB", "MB", "GB", "TB"]
    var v = b
    var i = 0
    while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
    return String(format: "%.1f %@", v, units[i])
}

func formatDateTime(_ ts: Double?) -> String {
    guard let ts, ts > 0 else { return "-" }
    let d = Date(timeIntervalSince1970: ts > 1e12 ? ts / 1000 : ts)
    let f = DateFormatter()
    f.dateFormat = "MM-dd HH:mm"
    return f.string(from: d)
}

func formatDuration(_ seconds: Double?) -> String {
    guard let s = seconds else { return "-" }
    if s < 60 { return String(format: "%.0f 秒", s) }
    if s < 3600 { return String(format: "%.1f 分钟", s / 60) }
    return String(format: "%.1f 小时", s / 3600)
}
