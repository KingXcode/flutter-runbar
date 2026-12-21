import AppKit
import Foundation
import RunbarCore

@MainActor
final class ProcessNetworkMonitor: ObservableObject {
    struct LiveState: Equatable {
        var samples: [NetworkMetricSample] = []
        var sockets: [TCPSocketRecord] = []
        var trackedPIDs: [Int32] = []
        var targetLabel: String?
        var focusedOnApp = false
        var trafficAvailable = true
        var trafficNote: String?
        var peakDownloadBytesPerSec: Double = 0
        var peakUploadBytesPerSec: Double = 0
        var peakTCPTotal: Int = 0
        var peakExternalTCPTotal: Int = 0

        var latest: NetworkMetricSample? { samples.last }
        var totalDownloadBytes: UInt64 { latest?.totalDownloadBytes ?? 0 }
        var totalUploadBytes: UInt64 { latest?.totalUploadBytes ?? 0 }
        var totalTrafficBytes: UInt64 { latest?.totalTrafficBytes ?? 0 }
    }

    private final class Runtime {
        let sessionID: UUID
        let projectPath: String
        let startedAt: Date
        let attachmentPID: Int32?
        let proxyPort: Int?
        let rootPIDProvider: @MainActor () async -> Int32?
        var task: Task<Void, Never>?

        init(sessionID: UUID, projectPath: String, startedAt: Date, attachmentPID: Int32?,
             proxyPort: Int?, rootPIDProvider: @escaping @MainActor () async -> Int32?) {
            self.sessionID = sessionID
            self.projectPath = projectPath
            self.startedAt = startedAt
            self.attachmentPID = attachmentPID
            self.proxyPort = proxyPort
            self.rootPIDProvider = rootPIDProvider
        }
    }

    @Published private(set) var liveStates: [UUID: LiveState] = [:]
    private let trafficReader = NettopTrafficReader()
    private var runtimes: [UUID: Runtime] = [:]
    private var root: URL?

    func configure(root: URL) {
        self.root = root
    }

    func metricsFileURL(sessionID: UUID) -> URL? {
        root.map {
            NetworkMetricsStore.fileURL(sessionDirectory: $0.appendingPathComponent("sessions/\(sessionID.uuidString)", isDirectory: true))
        }
    }

    func isLive(_ sessionID: UUID) -> Bool {
        runtimes[sessionID] != nil
    }

    func started(
        sessionID: UUID,
        projectPath: String,
        startedAt: Date,
        attachmentPID: Int32? = nil,
        proxyPort: Int? = nil,
        rootPIDProvider: @escaping @MainActor () async -> Int32? = { nil }
    ) {
        finished(sessionID)
        let runtime = Runtime(
            sessionID: sessionID,
            projectPath: projectPath,
            startedAt: startedAt,
            attachmentPID: attachmentPID,
            proxyPort: proxyPort,
            rootPIDProvider: rootPIDProvider
        )
        runtimes[sessionID] = runtime
        liveStates[sessionID] = LiveState()
        trafficReader.retain()

        let fileURL = metricsFileURL(sessionID: sessionID)
        let reader = trafficReader
        let sessionProxyPort = proxyPort

        runtime.task = Task { [weak self, weak runtime] in
            var accumulator = SessionTrafficAccumulator()
            var switchedToLaunchedApp = false

            while !Task.isCancelled {
                guard let self, let runtime, self.runtimes[sessionID] === runtime else { return }

                // Collect candidate root PIDs on MainActor (NSWorkspace + coordinator PID).
                var rootPIDs: [Int32] = []
                var targetLabel: String?
                var focusedOnApp = false
                var resetForAppFocus = false

                if let attached = runtime.attachmentPID, attached > 1 {
                    rootPIDs = [attached]
                    targetLabel = Self.runningAppName(pid: attached)
                    focusedOnApp = true
                } else {
                    let launchedApps = Self.matchingProjectApps(
                        projectPath: runtime.projectPath,
                        startedAt: runtime.startedAt
                    )
                    if !launchedApps.isEmpty {
                        // Once the project's macOS .app launches, monitor ONLY the app process tree
                        // and exclude fvm/flutter/dart build toolchain processes.
                        rootPIDs = launchedApps.map(\.pid)
                        targetLabel = launchedApps.first?.name
                        focusedOnApp = true
                        if !switchedToLaunchedApp {
                            switchedToLaunchedApp = true
                            resetForAppFocus = true
                            // Newly launched .app starts at 0 bytes; count its startup bursts from 0.
                            accumulator = SessionTrafficAccumulator(initialBaselineToZero: true)
                        }
                    } else if !switchedToLaunchedApp, let cmdPID = await runtime.rootPIDProvider(), cmdPID > 1 {
                        rootPIDs = [cmdPID]
                        targetLabel = "命令进程"
                    } else if switchedToLaunchedApp {
                        // App exited while CLI wrapper is still winding down; never fall back to fvm/flutter.
                        targetLabel = self.liveStates[sessionID]?.targetLabel
                        focusedOnApp = true
                    }
                }

                guard !Task.isCancelled else { return }

                let currentRoots = rootPIDs
                let alwaysBaselinePIDs: Set<Int32> = runtime.attachmentPID.map { [$0] } ?? []
                let capturedAccumulator = accumulator
                let shouldResetFile = resetForAppFocus
                let tickResult = await Task.detached(priority: .utility) { () -> (
                    pids: [Int32],
                    sockets: [TCPSocketRecord],
                    sample: NetworkMetricSample,
                    trafficAvailable: Bool,
                    trafficNote: String?,
                    nextAccumulator: SessionTrafficAccumulator
                ) in
                    if shouldResetFile, let fileURL {
                        NetworkMetricsStore.reset(fileURL)
                    }
                    let pids = ProcessTCPCollector.descendantPIDs(roots: currentRoots)
                    let sockets = ProcessTCPCollector.tcpSockets(for: pids, proxyPort: sessionProxyPort)
                    let allCounts = TCPStateCounts.summarize(sockets)
                    let externalCounts = TCPStateCounts.summarize(sockets.filter { !$0.isLoopback })
                    let snapshot = reader.latestSnapshot()
                    var acc = capturedAccumulator
                    let now = Date()
                    let traffic = acc.update(
                        pids: Set(pids),
                        snapshot: snapshot.counters,
                        alwaysBaselinePIDs: alwaysBaselinePIDs,
                        at: now
                    )
                    let sample = NetworkMetricSample(
                        timestamp: now,
                        allCounts: allCounts,
                        externalCounts: externalCounts,
                        downloadBytesPerSec: traffic.downloadSpeed,
                        uploadBytesPerSec: traffic.uploadSpeed,
                        totalDownloadBytes: traffic.totalDownload,
                        totalUploadBytes: traffic.totalUpload
                    )
                    if let fileURL {
                        NetworkMetricsStore.append(sample, to: fileURL)
                    }
                    return (pids, sockets, sample, snapshot.available, snapshot.note, acc)
                }.value

                guard !Task.isCancelled, self.runtimes[sessionID] === runtime else { return }
                accumulator = tickResult.nextAccumulator

                var state = resetForAppFocus ? LiveState() : (self.liveStates[sessionID] ?? LiveState())
                state.samples.append(tickResult.sample)
                if state.samples.count > 3600 {
                    state.samples.removeFirst(state.samples.count - 3600)
                }
                state.sockets = tickResult.sockets
                state.trackedPIDs = tickResult.pids
                state.targetLabel = targetLabel
                state.focusedOnApp = focusedOnApp
                state.trafficAvailable = tickResult.trafficAvailable
                state.trafficNote = tickResult.trafficNote
                state.peakDownloadBytesPerSec = max(state.peakDownloadBytesPerSec, tickResult.sample.downloadBytesPerSec)
                state.peakUploadBytesPerSec = max(state.peakUploadBytesPerSec, tickResult.sample.uploadBytesPerSec)
                state.peakTCPTotal = max(state.peakTCPTotal, tickResult.sample.tcpTotal)
                state.peakExternalTCPTotal = max(state.peakExternalTCPTotal, tickResult.sample.externalTCPTotal)
                self.liveStates[sessionID] = state

                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func finished(_ sessionID: UUID) {
        guard let runtime = runtimes.removeValue(forKey: sessionID) else { return }
        runtime.task?.cancel()
        runtime.task = nil
        liveStates.removeValue(forKey: sessionID)
        trafficReader.release()
    }

    func shutdown() async {
        let tasks = runtimes.values.compactMap(\.task)
        for id in Array(runtimes.keys) {
            finished(id)
        }
        trafficReader.stop()
        for task in tasks {
            await task.value
        }
    }

    func loadHistory(sessionID: UUID) async -> [NetworkMetricSample] {
        guard let fileURL = metricsFileURL(sessionID: sessionID) else { return [] }
        return await Task.detached(priority: .utility) {
            NetworkMetricsStore.read(from: fileURL)
        }.value
    }

    private static func runningAppName(pid: Int32) -> String {
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier == pid }),
           let name = app.localizedName, !name.isEmpty {
            return name
        }
        return ProcessTCPCollector.processName(pid: pid)
    }

    private static func matchingProjectApps(projectPath: String, startedAt: Date) -> [(pid: Int32, name: String)] {
        // Allow a small tolerance in case LaunchServices rounds launchDate.
        let threshold = startedAt.addingTimeInterval(-2)
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, app.processIdentifier != getpid() else { return nil }
            guard ProcessOwnership.isNewProjectApplication(
                app.bundleURL,
                launchedAt: app.launchDate,
                projectPath: projectPath,
                startedAt: threshold
            ) else { return nil }
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "App"
            return (app.processIdentifier, name)
        }
    }
}
