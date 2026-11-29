import SwiftUI
import Charts

struct DashboardView: View {
    @EnvironmentObject var appState: AppState
    @State private var overview: DashboardOverview? = nil
    @State private var trend: [TrendPoint] = []
    @State private var topTime: [TopTask] = []
    @State private var topCount: [TopTask] = []
    @State private var runtime: RuntimeInfo? = nil
    @State private var labels: [LabelStat] = []
    @State private var systemInfo: SystemInfo? = nil
    @State private var errorText: String? = nil
    @State private var isLoading = false
    @State private var trendDays = 7

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let errorText {
                        Text(errorText).foregroundColor(.red).font(.subheadline)
                    }
                    overviewCards
                    trendCard
                    runtimeCard
                    topListsCard
                    labelsCard
                    if let info = systemInfo {
                        systemCard(info)
                    }
                }
                .padding()
            }
            .navigationTitle("仪表盘")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await load() }
                    } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .refreshable { await load() }
            .task { await load() }
            .overlay {
                if isLoading && overview == nil { ProgressView() }
            }
        }
    }

    private var overviewCards: some View {
        let cols = [GridItem(.flexible()), GridItem(.flexible())]
        return LazyVGrid(columns: cols, spacing: 12) {
            StatCard(title: "定时任务", value: overview?.taskCount.map(String.init) ?? "-", icon: "clock")
            StatCard(title: "运行中", value: overview?.runningCount.map(String.init) ?? "-", icon: "play.circle")
            StatCard(title: "今日运行", value: overview?.todayRunCount.map(String.init) ?? "-", icon: "calendar")
            StatCard(title: "今日成功", value: overview?.todaySuccessCount.map(String.init) ?? "-", icon: "checkmark.circle")
            StatCard(title: "今日失败", value: overview?.todayFailCount.map(String.init) ?? "-", icon: "xmark.circle")
            StatCard(title: "环境变量", value: overview?.envCount.map(String.init) ?? "-", icon: "list.bullet.rectangle")
            StatCard(title: "订阅", value: overview?.subscriptionCount.map(String.init) ?? "-", icon: "arrow.triangle.2.circlepath")
            StatCard(title: "脚本", value: overview?.scriptCount.map(String.init) ?? "-", icon: "doc.text")
        }
    }

    private var trendCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("执行趋势").font(.headline)
                Spacer()
                Picker("天数", selection: $trendDays) {
                    Text("7 天").tag(7)
                    Text("14 天").tag(14)
                    Text("30 天").tag(30)
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
                .onChange(of: trendDays) { _ in Task { await loadTrend() } }
            }
            if trend.isEmpty {
                Text("暂无数据").foregroundColor(.secondary).frame(height: 120)
            } else {
                Chart(trend) { p in
                    BarMark(x: .value("日期", shortDate(p.date)), y: .value("成功", p.success))
                        .foregroundStyle(.green)
                    BarMark(x: .value("日期", shortDate(p.date)), y: .value("失败", p.fail))
                        .foregroundStyle(.red)
                }
                .frame(height: 160)
            }
        }
        .padding()
        .cardStyle()
    }

    private var runtimeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("系统资源").font(.headline)
            if let r = runtime {
                ResourceRow(title: "CPU", fraction: (r.cpuUsage ?? 0) / 100, text: String(format: "%.1f%%", r.cpuUsage ?? 0))
                ResourceRow(title: "内存", fraction: frac(r.memoryUsed, r.memoryTotal),
                            text: "\(formatBytes(r.memoryUsed)) / \(formatBytes(r.memoryTotal))")
                ResourceRow(title: "磁盘", fraction: frac(r.diskUsed, r.diskTotal),
                            text: "\(formatBytes(r.diskUsed)) / \(formatBytes(r.diskTotal))")
                if let up = r.uptime {
                    Text("已运行 \(formatDuration(up))").font(.caption).foregroundColor(.secondary)
                }
            } else {
                Text("暂无数据").foregroundColor(.secondary)
            }
        }
        .padding()
        .cardStyle()
    }

    private var topListsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !topTime.isEmpty {
                Text("耗时最长").font(.headline)
                ForEach(topTime.prefix(5)) { t in
                    HStack {
                        Text(t.name).lineLimit(1)
                        Spacer()
                        Text(formatDuration(t.totalTime ?? t.avgTime)).foregroundColor(.secondary)
                    }
                    .font(.subheadline)
                }
            }
            if !topCount.isEmpty {
                Text("运行最多").font(.headline)
                ForEach(topCount.prefix(5)) { t in
                    HStack {
                        Text(t.name).lineLimit(1)
                        Spacer()
                        Text("\(t.count ?? 0) 次").foregroundColor(.secondary)
                    }
                    .font(.subheadline)
                }
            }
            if topTime.isEmpty && topCount.isEmpty {
                Text("排行榜暂无数据").font(.headline)
            }
        }
        .padding()
        .cardStyle()
    }

    private var labelsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("任务标签").font(.headline)
            if labels.isEmpty {
                Text("暂无标签").foregroundColor(.secondary)
            } else {
                ForEach(labels) { l in
                    HStack {
                        Text(l.label)
                        Spacer()
                        Text("\(l.count)").foregroundColor(.secondary)
                    }
                    .font(.subheadline)
                }
            }
        }
        .padding()
        .cardStyle()
    }

    private func systemCard(_ info: SystemInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("面板信息").font(.headline)
            if let v = info.version { Text("版本：\(v)").font(.subheadline) }
            if let b = info.branch { Text("分支：\(b)").font(.subheadline) }
            if let t = info.publishTime { Text("发布时间：\(formatDateTime(t))").font(.subheadline) }
        }
        .padding()
        .cardStyle()
    }

    private func shortDate(_ s: String) -> String {
        if s.count >= 10 { return String(s.suffix(5)) }
        return s
    }

    private func frac(_ used: Double?, _ total: Double?) -> Double {
        guard let u = used, let t = total, t > 0 else { return 0 }
        return min(max(u / t, 0), 1)
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        errorText = nil
        do {
            overview = try await api.dashboardOverview()
            runtime = try? await api.dashboardRuntime()
            if runtime == nil { runtime = try? await api.dashboardSystem() }
            topTime = (try? await api.dashboardTopTime()) ?? []
            topCount = (try? await api.dashboardTopCount()) ?? []
            labels = (try? await api.dashboardLabels()) ?? []
            systemInfo = try? await api.systemInfo()
            await loadTrend()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func loadTrend() async {
        guard let api = appState.api else { return }
        trend = (try? await api.dashboardTrend(days: trendDays)) ?? []
    }
}

struct StatCard: View {
    var title: String
    var value: String
    var icon: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon).foregroundColor(.accentColor)
                Text(title).font(.caption).foregroundColor(.secondary)
            }
            Text(value).font(.title2.bold())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .cardStyle()
    }
}

struct ResourceRow: View {
    var title: String
    var fraction: Double
    var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(text).font(.caption).foregroundColor(.secondary)
            }
            ProgressView(value: fraction)
        }
    }
}
