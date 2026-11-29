import SwiftUI
import Charts

struct DashboardView: View {
    @EnvironmentObject var appState: AppState
    @State private var overview: DashboardOverview? = nil
    @State private var trend: [TrendPoint] = []
    @State private var topTime: [TopTask] = []
    @State private var topCount: [TopTask] = []
    @State private var runtime: RuntimeInfo? = nil
    @State private var systemRuntime: SystemRuntime? = nil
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
            StatCard(title: "定时任务", value: overview?.total.map(String.init) ?? "-", icon: "clock")
            StatCard(title: "启用中", value: overview?.enabled.map(String.init) ?? "-", icon: "play.circle")
            StatCard(title: "已禁用", value: overview?.disabled.map(String.init) ?? "-", icon: "pause.circle")
            StatCard(title: "今日运行", value: overview?.todayRuns.map(String.init) ?? "-", icon: "calendar")
            StatCard(title: "今日成功", value: overview?.todaySuccess.map(String.init) ?? "-", icon: "checkmark.circle")
            StatCard(title: "今日失败", value: overview?.todayFail.map(String.init) ?? "-", icon: "xmark.circle")
            StatCard(title: "成功率", value: overview?.successRate.map { "\($0)%" } ?? "-", icon: "percent")
            StatCard(title: "平均耗时", value: formatDuration(overview?.avgTime.map { $0 / 1000 }), icon: "timer")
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
                if isLoading {
                    ProgressView().frame(height: 120)
                } else {
                    Text("暂无数据").foregroundColor(.secondary).frame(height: 120)
                }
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .cardStyle()
    }

    private var runtimeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("运行状态").font(.headline)
            if let r = runtime {
                HStack(spacing: 16) {
                    Text("运行中 \(r.runningCount ?? r.running.count)").font(.subheadline)
                    Text("排队 \(r.queuedCount ?? 0)").font(.subheadline)
                }
                ForEach(r.running) { t in
                    HStack {
                        Text(t.name).lineLimit(1)
                        Spacer()
                        Text(formatDuration(t.elapsed)).foregroundColor(.secondary)
                    }
                    .font(.subheadline)
                }
                if !r.idleTasks.isEmpty {
                    Text("久未运行").font(.subheadline.bold()).padding(.top, 4)
                    ForEach(r.idleTasks) { t in
                        HStack {
                            Text(t.name).lineLimit(1)
                            Spacer()
                            Text(t.lastRun ?? "-").foregroundColor(.secondary)
                        }
                        .font(.subheadline)
                    }
                }
            } else {
                Text("暂无数据").foregroundColor(.secondary)
            }
            if let s = systemRuntime {
                Divider().padding(.vertical, 2)
                Text("系统资源").font(.headline)
                if let heapUsed = s.heapUsed, let heapTotal = s.heapTotal, heapTotal > 0 {
                    ResourceRow(title: "内存（堆）", fraction: min(max(heapUsed / heapTotal, 0), 1),
                                text: "\(Int(heapUsed)) / \(Int(heapTotal)) MB")
                }
                if let load = s.loadAvg, !load.isEmpty {
                    Text("负载：" + load.map { String(format: "%.2f", $0) }.joined(separator: " / "))
                        .font(.caption).foregroundColor(.secondary)
                }
                if let up = s.uptime {
                    Text("面板已运行 \(formatDuration(up))").font(.caption).foregroundColor(.secondary)
                }
            }
            if let info = systemInfo {
                Divider().padding(.vertical, 2)
                Text("面板信息").font(.headline)
                if let v = info.version { infoRow("版本", v) }
                if let b = info.branch { infoRow("分支", b) }
                if let t = info.publishTime { infoRow("发布时间", formatDateTime(t)) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .cardStyle()
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundColor(.secondary)
            Spacer()
            Text(value)
        }
        .font(.subheadline)
    }

    private var topListsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !topTime.isEmpty {
                Text("耗时最长").font(.headline)
                ForEach(topTime.prefix(5)) { t in
                    HStack {
                        Text(t.name).lineLimit(1)
                        Spacer()
                        Text(formatDuration(t.avgTime.map { $0 / 1000 })).foregroundColor(.secondary)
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
                        Text("\(t.runCount ?? 0) 次").foregroundColor(.secondary)
                    }
                    .font(.subheadline)
                }
            }
            if topTime.isEmpty && topCount.isEmpty {
                Text("排行榜暂无数据").font(.headline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                        Text("任务 \(l.count) · 今日 \(l.todayRuns)").foregroundColor(.secondary)
                    }
                    .font(.subheadline)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        // Load concurrently: the old sequential chain often got cancelled
        // by a tab switch before reaching the trend request, leaving the
        // chart blank.
        func opt<T>(_ op: @escaping () async throws -> T) async -> T? { try? await op() }
        async let trendR = opt { try await api.dashboardTrend(days: trendDays) }
        async let runtimeR = opt { try await api.dashboardRuntime() }
        async let systemR = opt { try await api.dashboardSystem() }
        async let topTimeR = opt { try await api.dashboardTopTime() }
        async let topCountR = opt { try await api.dashboardTopCount() }
        async let labelsR = opt { try await api.dashboardLabels() }
        async let infoR = opt { try await api.systemInfo() }
        do {
            overview = try await api.dashboardOverview()
        } catch {
            if !error.isCancellation { errorText = error.localizedDescription }
        }
        if let v = await trendR { trend = v }
        runtime = await runtimeR ?? runtime
        systemRuntime = await systemR ?? systemRuntime
        if let v = await topTimeR { topTime = v }
        if let v = await topCountR { topCount = v }
        if let v = await labelsR { labels = v }
        systemInfo = await infoR ?? systemInfo
    }

    private func loadTrend() async {
        guard let api = appState.api else { return }
        // Keep the previous data on failure/cancellation instead of
        // blanking the chart.
        if let v = try? await api.dashboardTrend(days: trendDays) { trend = v }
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
