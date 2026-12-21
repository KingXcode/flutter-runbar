import AppKit
import Charts
import RunbarCore
import SwiftUI

struct NetworkMetricsView: View {
    @ObservedObject var monitor: ProcessNetworkMonitor
    let session: RunSession

    private enum TimeWindow: String, CaseIterable {
        case twoMinutes = "2 分钟"
        case tenMinutes = "10 分钟"
        case all = "全部"

        var seconds: TimeInterval? {
            switch self {
            case .twoMinutes: return 120
            case .tenMinutes: return 600
            case .all: return nil
            }
        }
    }

    private enum SocketTableMode: String, CaseIterable {
        case details = "连接明细"
        case groupedByHost = "按主机聚合"
    }

    private struct HostAggregate: Identifiable {
        let host: String
        let total: Int
        let established: Int
        let closeWait: Int
        let timeWait: Int
        let ports: [Int]
        var id: String { host }
    }

    private struct HistoryLoadKey: Equatable {
        let sessionID: UUID
        let isLive: Bool
    }

    @AppStorage("networkMetricsHideLoopback") private var hideLoopback = false
    @State private var timeWindow: TimeWindow = .twoMinutes
    @State private var tableMode: SocketTableMode = .details
    @State private var socketSearch = ""
    @State private var stateFilter: TCPConnectionState?
    @State private var historicalSessionID: UUID?
    @State private var historicalSamples: [NetworkMetricSample] = []
    @State private var loadingHistory = false
    @State private var hoveredSpeedDate: Date?
    @State private var hoveredTCPDate: Date?

    private var liveState: ProcessNetworkMonitor.LiveState? {
        monitor.liveStates[session.id]
    }

    private var isLive: Bool {
        liveState != nil && session.status == .running
    }

    private var allSamples: [NetworkMetricSample] {
        liveState?.samples ?? historicalSamples
    }

    private var displayedSamples: [NetworkMetricSample] {
        let samples = allSamples
        guard let windowSeconds = timeWindow.seconds, let lastDate = samples.last?.date else {
            return samples
        }
        let cutoff = lastDate.addingTimeInterval(-windowSeconds)
        return samples.filter { $0.date >= cutoff }
    }

    private var latestSample: NetworkMetricSample? {
        allSamples.last
    }

    private var peakDownload: Double {
        if let liveState { return liveState.peakDownloadBytesPerSec }
        return allSamples.map(\.downloadBytesPerSec).max() ?? 0
    }

    private var peakUpload: Double {
        if let liveState { return liveState.peakUploadBytesPerSec }
        return allSamples.map(\.uploadBytesPerSec).max() ?? 0
    }

    private var peakTCP: Int {
        if let liveState {
            return hideLoopback ? liveState.peakExternalTCPTotal : liveState.peakTCPTotal
        }
        return allSamples.map { $0.tcpCount(hideLoopback: hideLoopback) }.max() ?? 0
    }

    private var filteredSockets: [TCPSocketRecord] {
        guard let sockets = liveState?.sockets else { return [] }
        let query = socketSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sockets.filter { socket in
            if hideLoopback && socket.isLoopback { return false }
            if let stateFilter, socket.state != stateFilter { return false }
            if !query.isEmpty {
                let haystack = "\(socket.processName) \(socket.pid) \(socket.localEndpoint) \(socket.remoteEndpoint) \(socket.remoteHost) \(socket.state.rawValue)".lowercased()
                if !haystack.contains(query) { return false }
            }
            return true
        }
    }

    private var liveCounts: TCPStateCounts {
        guard let sockets = liveState?.sockets else {
            guard let s = latestSample else { return TCPStateCounts() }
            return TCPStateCounts(
                total: s.tcpCount(hideLoopback: hideLoopback),
                established: s.establishedCount(hideLoopback: hideLoopback),
                closeWait: s.closeWaitCount(hideLoopback: hideLoopback),
                timeWait: s.timeWaitCount(hideLoopback: hideLoopback),
                listen: hideLoopback ? 0 : s.tcpListen,
                other: hideLoopback ? 0 : s.tcpOther
            )
        }
        let base = hideLoopback ? sockets.filter { !$0.isLoopback } : sockets
        return TCPStateCounts.summarize(base)
    }

    private var hostAggregates: [HostAggregate] {
        let grouped = Dictionary(grouping: filteredSockets, by: \.remoteHost)
        return grouped.map { host, items in
            let ports = Array(Set(items.map(\.remotePort).filter { $0 > 0 })).sorted()
            return HostAggregate(
                host: host,
                total: items.count,
                established: items.filter { $0.state == .established }.count,
                closeWait: items.filter { $0.state == .closeWait }.count,
                timeWait: items.filter { $0.state == .timeWait }.count,
                ports: ports
            )
        }.sorted { lhs, rhs in
            if lhs.total != rhs.total { return lhs.total > rhs.total }
            return lhs.host < rhs.host
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            toolbar
            if let note = liveState?.trafficNote, liveState?.trafficAvailable == false {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(note).font(.caption).foregroundStyle(.orange).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            if !isLive && allSamples.isEmpty && !loadingHistory {
                ContentUnavailableView {
                    Label("暂无连接与流量记录", systemImage: "waveform.path.ecg")
                } description: {
                    Text("该历史会话未采集进程网络指标。运行项目或连接应用后，此处会自动记录每秒的 TCP 连接数与网络流量。")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        kpiGrid
                        chartsSection
                        socketsSection
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: HistoryLoadKey(sessionID: session.id, isLive: isLive)) {
            if historicalSessionID != session.id {
                historicalSamples = []
                historicalSessionID = session.id
            }
            guard !isLive else {
                loadingHistory = false
                return
            }
            loadingHistory = true
            let loaded = await monitor.loadHistory(sessionID: session.id)
            guard !Task.isCancelled else { return }
            historicalSamples = loaded
            loadingHistory = false
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isLive ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 7, height: 7)
                if isLive {
                    let count = liveState?.trackedPIDs.count ?? 0
                    let label = liveState?.targetLabel
                    Text(count > 0 ? (label.map { "实时监控 · \($0) · \(count) 个进程" } ?? "实时监控 · \(count) 个进程") : "等待目标进程…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help(trackedPIDsTooltip)
                } else {
                    Text("历史回放 · \(allSamples.count) 个采样点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)

            Toggle("隐藏本机回环", isOn: $hideLoopback)
                .toggleStyle(.checkbox)
                .font(.caption)
                .help("过滤 127.0.0.1 / ::1 本机调试连接（如 Dart VM Service），自动保留经 Runbar 代理转发的业务连接")

            Picker("时间窗口", selection: $timeWindow) {
                ForEach(TimeWindow.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 175)
            .accessibilityLabel("监控时间窗口")
        }
        .controlSize(.small)
    }

    private var trackedPIDsTooltip: String {
        guard let pids = liveState?.trackedPIDs, !pids.isEmpty else { return "尚未检测到运行中的目标进程" }
        return "正在监控的 PID：" + pids.prefix(16).map(String.init).joined(separator: ", ") + (pids.count > 16 ? " 等" : "")
    }

    private var kpiGrid: some View {
        let columns = [GridItem(.adaptive(minimum: 165), spacing: 8)]
        return LazyVGrid(columns: columns, spacing: 8) {
            kpiCard(
                title: hideLoopback ? "外部 TCP 连接数" : "TCP 连接数",
                icon: "point.3.connected.trianglepath.dotted",
                tint: .purple,
                primaryValue: "\(liveCounts.total)",
                secondaryLine: "峰值 \(peakTCP) · 活跃 \(liveCounts.established)",
                badges: [
                    ("EST", liveCounts.established, Color.green),
                    ("CW", liveCounts.closeWait, liveCounts.closeWait > 0 ? Color.orange : Color.secondary),
                    ("TW", liveCounts.timeWait, Color.secondary)
                ]
            )

            kpiCard(
                title: "下载速度",
                icon: "arrow.down.circle.fill",
                tint: .blue,
                primaryValue: NetworkMetricFormatter.speed(latestSample?.downloadBytesPerSec ?? 0),
                secondaryLine: "峰值 \(NetworkMetricFormatter.speed(peakDownload))",
                badges: []
            )

            kpiCard(
                title: "上传速度",
                icon: "arrow.up.circle.fill",
                tint: .green,
                primaryValue: NetworkMetricFormatter.speed(latestSample?.uploadBytesPerSec ?? 0),
                secondaryLine: "峰值 \(NetworkMetricFormatter.speed(peakUpload))",
                badges: []
            )

            kpiCard(
                title: "累计流量",
                icon: "arrow.up.arrow.down.circle.fill",
                tint: .indigo,
                primaryValue: NetworkMetricFormatter.bytes(latestSample?.totalTrafficBytes ?? 0),
                secondaryLine: "↓ \(NetworkMetricFormatter.bytes(latestSample?.totalDownloadBytes ?? 0))  ↑ \(NetworkMetricFormatter.bytes(latestSample?.totalUploadBytes ?? 0))",
                badges: []
            )
        }
    }

    private func kpiCard(
        title: String,
        icon: String,
        tint: Color,
        primaryValue: String,
        secondaryLine: String,
        badges: [(String, Int, Color)]
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(tint).font(.system(size: 11))
                Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(primaryValue)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            HStack(spacing: 6) {
                Text(secondaryLine)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            if !badges.isEmpty {
                HStack(spacing: 4) {
                    ForEach(badges, id: \.0) { label, value, color in
                        Text("\(label) \(value)")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(color)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor).opacity(0.5)))
    }

    private var chartsSection: some View {
        let columns = [GridItem(.adaptive(minimum: 320), spacing: 8)]
        return LazyVGrid(columns: columns, spacing: 8) {
            speedChartCard
            tcpChartCard
        }
    }

    private var speedChartCard: some View {
        let samples = displayedSamples
        let hovered = nearestSample(to: hoveredSpeedDate, in: samples)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("网络速度趋势").font(.caption).fontWeight(.semibold)
                HStack(spacing: 4) {
                    Circle().fill(Color.blue).frame(width: 6, height: 6)
                    Text("下载").font(.system(size: 10)).foregroundStyle(.secondary)
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("上传").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let hovered {
                    Text("\(hovered.date.formatted(date: .omitted, time: .standard)) · ↓ \(NetworkMetricFormatter.speed(hovered.downloadBytesPerSec)) · ↑ \(NetworkMetricFormatter.speed(hovered.uploadBytesPerSec))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if samples.count < 2 {
                Text("等待采样数据…")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                Chart {
                    ForEach(samples) { sample in
                        AreaMark(
                            x: .value("时间", sample.date),
                            y: .value("下载", sample.downloadBytesPerSec),
                            series: .value("方向", "下载")
                        )
                        .foregroundStyle(LinearGradient(colors: [.blue.opacity(0.22), .blue.opacity(0.01)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)

                        LineMark(
                            x: .value("时间", sample.date),
                            y: .value("下载", sample.downloadBytesPerSec),
                            series: .value("方向", "下载")
                        )
                        .foregroundStyle(.blue)
                        .lineStyle(StrokeStyle(lineWidth: 1.8))
                        .interpolationMethod(.monotone)

                        LineMark(
                            x: .value("时间", sample.date),
                            y: .value("上传", sample.uploadBytesPerSec),
                            series: .value("方向", "上传")
                        )
                        .foregroundStyle(.green)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .interpolationMethod(.monotone)
                    }
                    if let hovered {
                        RuleMark(x: .value("选中时间", hovered.date))
                            .foregroundStyle(.secondary.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .chartXSelection(value: $hoveredSpeedDate)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        AxisValueLabel {
                            if let speed = value.as(Double.self) {
                                Text(NetworkMetricFormatter.speed(speed))
                                    .font(.system(size: 9, design: .monospaced))
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisValueLabel(format: .dateTime.hour().minute().second())
                            .font(.system(size: 9, design: .monospaced))
                    }
                }
                .frame(height: 150)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor).opacity(0.5)))
    }

    private var tcpChartCard: some View {
        let samples = displayedSamples
        let hovered = nearestSample(to: hoveredTCPDate, in: samples)
        let maxTCP = max(1, samples.map { $0.tcpCount(hideLoopback: hideLoopback) }.max() ?? 1)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(hideLoopback ? "外部 TCP 连接数趋势" : "TCP 连接数趋势").font(.caption).fontWeight(.semibold)
                HStack(spacing: 4) {
                    Circle().fill(Color.purple).frame(width: 6, height: 6)
                    Text("总数").font(.system(size: 10)).foregroundStyle(.secondary)
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("ESTABLISHED").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let hovered {
                    Text("\(hovered.date.formatted(date: .omitted, time: .standard)) · 总 \(hovered.tcpCount(hideLoopback: hideLoopback)) · EST \(hovered.establishedCount(hideLoopback: hideLoopback))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if samples.count < 2 {
                Text("等待采样数据…")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                Chart {
                    ForEach(samples) { sample in
                        AreaMark(
                            x: .value("时间", sample.date),
                            y: .value("总数", sample.tcpCount(hideLoopback: hideLoopback)),
                            series: .value("指标", "总数")
                        )
                        .foregroundStyle(LinearGradient(colors: [.purple.opacity(0.2), .purple.opacity(0.01)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.stepEnd)

                        LineMark(
                            x: .value("时间", sample.date),
                            y: .value("总数", sample.tcpCount(hideLoopback: hideLoopback)),
                            series: .value("指标", "总数")
                        )
                        .foregroundStyle(.purple)
                        .lineStyle(StrokeStyle(lineWidth: 1.8))
                        .interpolationMethod(.stepEnd)

                        LineMark(
                            x: .value("时间", sample.date),
                            y: .value("ESTABLISHED", sample.establishedCount(hideLoopback: hideLoopback)),
                            series: .value("指标", "ESTABLISHED")
                        )
                        .foregroundStyle(.green)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .interpolationMethod(.stepEnd)
                    }
                    if let hovered {
                        RuleMark(x: .value("选中时间", hovered.date))
                            .foregroundStyle(.secondary.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .chartXSelection(value: $hoveredTCPDate)
                .chartYScale(domain: 0...maxTCP)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        AxisValueLabel {
                            if let count = value.as(Int.self) {
                                Text("\(count)").font(.system(size: 9, design: .monospaced))
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisValueLabel(format: .dateTime.hour().minute().second())
                            .font(.system(size: 9, design: .monospaced))
                    }
                }
                .frame(height: 150)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor).opacity(0.5)))
    }

    private var socketsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("当前 TCP 连接").font(.caption).fontWeight(.semibold)
                if isLive {
                    Text("\(filteredSockets.count) 条").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Picker("视图模式", selection: $tableMode) {
                    ForEach(SocketTableMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)

                Spacer(minLength: 0)

                if isLive {
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.caption)
                        TextField("搜索 IP / 端口 / 进程", text: $socketSearch)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .frame(width: 150)
                        if !socketSearch.isEmpty {
                            Button { socketSearch = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor).opacity(0.6)))

                    Picker("状态", selection: $stateFilter) {
                        Text("全部状态").tag(Optional<TCPConnectionState>.none)
                        Text("ESTABLISHED").tag(Optional(TCPConnectionState.established))
                        Text("CLOSE_WAIT").tag(Optional(TCPConnectionState.closeWait))
                        Text("TIME_WAIT").tag(Optional(TCPConnectionState.timeWait))
                        Text("LISTEN").tag(Optional(TCPConnectionState.listen))
                        Text("SYN_SENT").tag(Optional(TCPConnectionState.synSent))
                    }
                    .labelsHidden()
                    .frame(width: 118)
                }
            }
            .controlSize(.small)

            if !isLive {
                Text("实时 Socket 连接明细仅在项目运行或应用监听期间展示；上方图表已完整保留本次运行的 TCP 连接数与流量历史。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if filteredSockets.isEmpty {
                Text(socketSearch.isEmpty && stateFilter == nil ? "当前无匹配的 TCP 连接" : "当前筛选条件下无匹配连接")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if tableMode == .details {
                socketDetailTable
            } else {
                hostAggregateTable
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor).opacity(0.5)))
    }

    private var socketDetailTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("状态").frame(width: 96, alignment: .leading)
                Text("远端地址").frame(maxWidth: .infinity, alignment: .leading)
                Text("本地地址").frame(width: 155, alignment: .leading)
                Text("协议").frame(width: 42, alignment: .leading)
                Text("进程 (PID)").frame(width: 130, alignment: .leading)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            Divider()
            LazyVStack(spacing: 0) {
                ForEach(filteredSockets.prefix(300)) { socket in
                    HStack(spacing: 8) {
                        stateBadge(socket.state).frame(width: 96, alignment: .leading)
                        HStack(spacing: 5) {
                            Text(socket.remoteEndpoint)
                                .font(.system(size: 11, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if socket.isProxyConnection {
                                Text("代理")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(.blue)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(socket.localEndpoint)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(width: 155, alignment: .leading)
                        Text(socket.protocolLabel)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .leading)
                        Text("\(socket.processName) (\(socket.pid))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(width: 130, alignment: .leading)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("复制远端地址") { copyText(socket.remoteEndpoint) }
                        Button("复制连接详情") {
                            copyText("\(socket.protocolLabel) \(socket.state.rawValue) \(socket.localEndpoint) -> \(socket.remoteEndpoint) (\(socket.processName) PID \(socket.pid))")
                        }
                    }
                    Divider().opacity(0.4)
                }
            }
            if filteredSockets.count > 300 {
                Text("仅显示前 300 条，共 \(filteredSockets.count) 条连接，可使用搜索或状态筛选缩小范围。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
        }
    }

    private var hostAggregateTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("远端主机").frame(maxWidth: .infinity, alignment: .leading)
                Text("总连接").frame(width: 60, alignment: .trailing)
                Text("ESTABLISHED").frame(width: 86, alignment: .trailing)
                Text("CLOSE_WAIT").frame(width: 82, alignment: .trailing)
                Text("TIME_WAIT").frame(width: 76, alignment: .trailing)
                Text("端口").frame(width: 120, alignment: .leading)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            Divider()
            LazyVStack(spacing: 0) {
                ForEach(hostAggregates) { item in
                    HStack(spacing: 8) {
                        Text(item.host)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(item.total)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .frame(width: 60, alignment: .trailing)
                        Text("\(item.established)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(item.established > 0 ? Color.green : Color.secondary)
                            .frame(width: 86, alignment: .trailing)
                        Text("\(item.closeWait)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(item.closeWait > 0 ? Color.orange : Color.secondary)
                            .frame(width: 82, alignment: .trailing)
                        Text("\(item.timeWait)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 76, alignment: .trailing)
                        Text(item.ports.prefix(5).map(String.init).joined(separator: ", ") + (item.ports.count > 5 ? "…" : ""))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: 120, alignment: .leading)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("复制远端主机") { copyText(item.host) }
                    }
                    Divider().opacity(0.4)
                }
            }
        }
    }

    private func stateBadge(_ state: TCPConnectionState) -> some View {
        let color: Color
        switch state {
        case .established: color = .green
        case .closeWait: color = .orange
        case .synSent, .synReceived: color = .blue
        case .listen: color = .indigo
        case .timeWait, .finWait1, .finWait2, .closing, .lastAck: color = .secondary
        case .closed, .unknown: color = .secondary
        }
        return Text(state.rawValue)
            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }

    private func nearestSample(to date: Date?, in samples: [NetworkMetricSample]) -> NetworkMetricSample? {
        guard let date, !samples.isEmpty else { return nil }
        return samples.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) })
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
