import Foundation
import RunbarProcess

/// Darwin TCP socket states matching `TSI_S_*` in `<sys/proc_info.h>`.
public enum TCPConnectionState: String, Codable, CaseIterable, Sendable {
    case closed = "CLOSED"
    case listen = "LISTEN"
    case synSent = "SYN_SENT"
    case synReceived = "SYN_RCVD"
    case established = "ESTABLISHED"
    case closeWait = "CLOSE_WAIT"
    case finWait1 = "FIN_WAIT_1"
    case closing = "CLOSING"
    case lastAck = "LAST_ACK"
    case finWait2 = "FIN_WAIT_2"
    case timeWait = "TIME_WAIT"
    case unknown = "UNKNOWN"

    public init(darwinState: Int32) {
        switch darwinState {
        case 0: self = .closed
        case 1: self = .listen
        case 2: self = .synSent
        case 3: self = .synReceived
        case 4: self = .established
        case 5: self = .closeWait
        case 6: self = .finWait1
        case 7: self = .closing
        case 8: self = .lastAck
        case 9: self = .finWait2
        case 10: self = .timeWait
        default: self = .unknown
        }
    }

    public var sortPriority: Int {
        switch self {
        case .established: return 0
        case .closeWait: return 1
        case .synSent, .synReceived: return 2
        case .timeWait: return 3
        case .finWait1, .finWait2, .closing, .lastAck: return 4
        case .listen: return 5
        case .closed, .unknown: return 6
        }
    }
}

public struct TCPSocketRecord: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let pid: Int32
    public let processName: String
    public let family: Int
    public let state: TCPConnectionState
    public let localAddress: String
    public let localPort: Int
    public let remoteAddress: String
    public let remotePort: Int
    public let isProxyConnection: Bool
    public let isLoopback: Bool

    public init(pid: Int32, processName: String, family: Int, state: TCPConnectionState,
                localAddress: String, localPort: Int, remoteAddress: String, remotePort: Int,
                proxyPort: Int? = nil) {
        self.pid = pid
        self.processName = processName
        self.family = family
        self.state = state
        self.localAddress = localAddress
        self.localPort = localPort
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        let viaProxy = state != .listen && proxyPort != nil && remotePort == proxyPort! && Self.isLoopbackAddress(remoteAddress)
        self.isProxyConnection = viaProxy
        // Connections forwarded through Runbar's local proxy represent real external HTTP/WS traffic.
        self.isLoopback = !viaProxy && Self.checkLoopback(localAddress: localAddress, remoteAddress: remoteAddress, state: state)
        self.id = "\(pid)-\(family)-\(localAddress):\(localPort)-\(remoteAddress):\(remotePort)-\(state.rawValue)"
    }

    public var localEndpoint: String {
        Self.formatEndpoint(address: localAddress, port: localPort, family: family)
    }

    public var remoteEndpoint: String {
        if state == .listen || (remotePort == 0 && (remoteAddress.isEmpty || remoteAddress == "0.0.0.0" || remoteAddress == "::")) {
            return "*:*"
        }
        return Self.formatEndpoint(address: remoteAddress, port: remotePort, family: family)
    }

    public var remoteHost: String {
        if state == .listen || (remotePort == 0 && (remoteAddress.isEmpty || remoteAddress == "0.0.0.0" || remoteAddress == "::")) {
            return "(监听中)"
        }
        if isProxyConnection {
            return "Runbar 代理 (\(remoteAddress))"
        }
        return remoteAddress.isEmpty ? "-" : remoteAddress
    }

    public var protocolLabel: String { family == 6 ? "TCP6" : "TCP4" }

    private static func formatEndpoint(address: String, port: Int, family: Int) -> String {
        let host = address.isEmpty ? "*" : address
        if family == 6 && host.contains(":") {
            return "[\(host)]:\(port)"
        }
        return "\(host):\(port)"
    }

    public static func isLoopbackAddress(_ address: String) -> Bool {
        if address == "127.0.0.1" || address == "::1" || address == "::ffff:127.0.0.1" {
            return true
        }
        return address.hasPrefix("127.")
    }

    private static func checkLoopback(localAddress: String, remoteAddress: String, state: TCPConnectionState) -> Bool {
        if state == .listen {
            return isLoopbackAddress(localAddress)
        }
        if isLoopbackAddress(remoteAddress) {
            return true
        }
        if (remoteAddress.isEmpty || remoteAddress == "0.0.0.0" || remoteAddress == "::") && isLoopbackAddress(localAddress) {
            return true
        }
        return false
    }
}

public struct TCPStateCounts: Codable, Equatable, Sendable {
    public var total: Int = 0
    public var established: Int = 0
    public var closeWait: Int = 0
    public var timeWait: Int = 0
    public var listen: Int = 0
    public var synSent: Int = 0
    public var other: Int = 0

    public init(total: Int = 0, established: Int = 0, closeWait: Int = 0,
                timeWait: Int = 0, listen: Int = 0, synSent: Int = 0, other: Int = 0) {
        self.total = total
        self.established = established
        self.closeWait = closeWait
        self.timeWait = timeWait
        self.listen = listen
        self.synSent = synSent
        self.other = other
    }

    public static func summarize(_ sockets: [TCPSocketRecord]) -> TCPStateCounts {
        var counts = TCPStateCounts()
        counts.total = sockets.count
        for socket in sockets {
            switch socket.state {
            case .established: counts.established += 1
            case .closeWait: counts.closeWait += 1
            case .timeWait: counts.timeWait += 1
            case .listen: counts.listen += 1
            case .synSent, .synReceived: counts.synSent += 1
            default: counts.other += 1
            }
        }
        return counts
    }
}

public struct NetworkMetricSample: Codable, Equatable, Identifiable, Sendable {
    public var id: Int64 { timestampMillis }
    public let timestampMillis: Int64
    public let tcpTotal: Int
    public let tcpEstablished: Int
    public let tcpCloseWait: Int
    public let tcpTimeWait: Int
    public let tcpListen: Int
    public let tcpOther: Int
    public let externalTCPTotal: Int
    public let externalTCPEstablished: Int
    public let externalTCPCloseWait: Int?
    public let externalTCPTimeWait: Int?
    public let downloadBytesPerSec: Double
    public let uploadBytesPerSec: Double
    public let totalDownloadBytes: UInt64
    public let totalUploadBytes: UInt64

    public var date: Date { Date(timeIntervalSince1970: Double(timestampMillis) / 1000.0) }
    public var totalTrafficBytes: UInt64 { totalDownloadBytes &+ totalUploadBytes }

    public init(timestamp: Date = Date(), allCounts: TCPStateCounts, externalCounts: TCPStateCounts,
                downloadBytesPerSec: Double, uploadBytesPerSec: Double,
                totalDownloadBytes: UInt64, totalUploadBytes: UInt64) {
        self.timestampMillis = Int64((timestamp.timeIntervalSince1970 * 1000.0).rounded())
        self.tcpTotal = allCounts.total
        self.tcpEstablished = allCounts.established
        self.tcpCloseWait = allCounts.closeWait
        self.tcpTimeWait = allCounts.timeWait
        self.tcpListen = allCounts.listen
        self.tcpOther = allCounts.synSent + allCounts.other
        self.externalTCPTotal = externalCounts.total
        self.externalTCPEstablished = externalCounts.established
        self.externalTCPCloseWait = externalCounts.closeWait
        self.externalTCPTimeWait = externalCounts.timeWait
        self.downloadBytesPerSec = max(0, downloadBytesPerSec)
        self.uploadBytesPerSec = max(0, uploadBytesPerSec)
        self.totalDownloadBytes = totalDownloadBytes
        self.totalUploadBytes = totalUploadBytes
    }

    public func tcpCount(hideLoopback: Bool) -> Int {
        hideLoopback ? externalTCPTotal : tcpTotal
    }

    public func establishedCount(hideLoopback: Bool) -> Int {
        hideLoopback ? externalTCPEstablished : tcpEstablished
    }

    public func closeWaitCount(hideLoopback: Bool) -> Int {
        hideLoopback ? (externalTCPCloseWait ?? 0) : tcpCloseWait
    }

    public func timeWaitCount(hideLoopback: Bool) -> Int {
        hideLoopback ? (externalTCPTimeWait ?? 0) : tcpTimeWait
    }
}

public enum ProcessTCPCollector {
    public static func descendantPIDs(roots: [Int32], limit: Int = 512) -> [Int32] {
        let validRoots = roots.filter { $0 > 1 }
        guard !validRoots.isEmpty else { return [] }
        var output = [pid_t](repeating: 0, count: max(1, limit))
        let count = validRoots.withUnsafeBufferPointer { rootBuffer in
            output.withUnsafeMutableBufferPointer { outBuffer in
                rb_list_descendant_pids(rootBuffer.baseAddress, rootBuffer.count, outBuffer.baseAddress, outBuffer.count)
            }
        }
        return Array(output.prefix(count))
    }

    public static func processName(pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        let ok = buffer.withUnsafeMutableBufferPointer { ptr in
            rb_process_name(pid, ptr.baseAddress, ptr.count)
        }
        if ok != 0 {
            let name = String(cString: buffer)
            if !name.isEmpty { return name }
        }
        return "PID \(pid)"
    }

    public static func tcpSockets(for pids: [Int32], proxyPort: Int? = nil, maxPerProcess: Int = 2048) -> [TCPSocketRecord] {
        guard !pids.isEmpty else { return [] }
        var result: [TCPSocketRecord] = []
        var raw = [rb_tcp_socket_info](repeating: rb_tcp_socket_info(), count: max(1, maxPerProcess))
        var seenIDs = Set<String>()
        for pid in pids where pid > 1 {
            let count = raw.withUnsafeMutableBufferPointer { ptr in
                rb_list_tcp_sockets(pid, ptr.baseAddress, ptr.count)
            }
            guard count > 0 else { continue }
            let name = processName(pid: pid)
            for i in 0..<count {
                let item = raw[i]
                let localAddr = withUnsafeBytes(of: item.local_addr) { bytes in
                    let ptr = bytes.bindMemory(to: CChar.self)
                    return String(cString: ptr.baseAddress!)
                }
                let remoteAddr = withUnsafeBytes(of: item.remote_addr) { bytes in
                    let ptr = bytes.bindMemory(to: CChar.self)
                    return String(cString: ptr.baseAddress!)
                }
                let record = TCPSocketRecord(
                    pid: item.pid,
                    processName: name,
                    family: Int(item.family),
                    state: TCPConnectionState(darwinState: item.state),
                    localAddress: localAddr,
                    localPort: Int(item.local_port),
                    remoteAddress: remoteAddr,
                    remotePort: Int(item.remote_port),
                    proxyPort: proxyPort
                )
                if seenIDs.insert(record.id).inserted {
                    result.append(record)
                }
            }
        }
        result.sort { lhs, rhs in
            if lhs.state.sortPriority != rhs.state.sortPriority {
                return lhs.state.sortPriority < rhs.state.sortPriority
            }
            if lhs.remoteHost != rhs.remoteHost {
                return lhs.remoteHost < rhs.remoteHost
            }
            if lhs.remotePort != rhs.remotePort {
                return lhs.remotePort < rhs.remotePort
            }
            return lhs.localPort < rhs.localPort
        }
        return result
    }
}

public struct ProcessTrafficCounter: Equatable, Sendable {
    public var bytesIn: UInt64
    public var bytesOut: UInt64

    public init(bytesIn: UInt64 = 0, bytesOut: UInt64 = 0) {
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }
}

/// Parses CSV output from `/usr/bin/nettop -P -L 0 -s 1 -x -J bytes_in,bytes_out`.
public struct NettopTrafficParser: Sendable {
    private var bytesInIndex = 2
    private var bytesOutIndex = 3
    private var processIndex = 1
    private var currentFrame: [Int32: ProcessTrafficCounter] = [:]

    public init() {}

    /// Consumes a single CSV line. Returns a completed frame snapshot whenever a new header starts.
    public mutating func consume(line: String) -> [Int32: ProcessTrafficCounter]? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fields = trimmed.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        if let inIdx = fields.firstIndex(of: "bytes_in"), let outIdx = fields.firstIndex(of: "bytes_out") {
            let completed = currentFrame.isEmpty ? nil : currentFrame
            currentFrame = [:]
            bytesInIndex = inIdx
            bytesOutIndex = outIdx
            // In `time,,bytes_in,bytes_out,` process name is at column 1; in `,bytes_in,bytes_out,` it is at column 0.
            processIndex = max(0, inIdx - 1)
            return completed
        }
        guard fields.count > max(bytesInIndex, bytesOutIndex) else { return nil }
        guard let bytesIn = UInt64(fields[bytesInIndex].trimmingCharacters(in: .whitespaces)),
              let bytesOut = UInt64(fields[bytesOutIndex].trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        let processField: String
        if fields.indices.contains(processIndex), let pid = Self.extractPID(from: fields[processIndex]) {
            currentFrame[pid] = ProcessTrafficCounter(bytesIn: bytesIn, bytesOut: bytesOut)
            return nil
        } else if let matched = fields.prefix(bytesInIndex).compactMap({ field -> (Int32, String)? in
            guard let pid = Self.extractPID(from: field) else { return nil }
            return (pid, field)
        }).first {
            processField = matched.1
            if let pid = Self.extractPID(from: processField) {
                currentFrame[pid] = ProcessTrafficCounter(bytesIn: bytesIn, bytesOut: bytesOut)
            }
        }
        return nil
    }

    public mutating func flush() -> [Int32: ProcessTrafficCounter] {
        let result = currentFrame
        currentFrame = [:]
        return result
    }

    /// Extracts trailing `.PID` from nettop process column (e.g. `com.apple.WebKit.12345` -> `12345`).
    public static func extractPID(from field: String) -> Int32? {
        let trimmed = field.trimmingCharacters(in: .whitespaces)
        guard let dot = trimmed.lastIndex(of: ".") else { return nil }
        let suffix = trimmed[trimmed.index(after: dot)...]
        guard !suffix.isEmpty, let pid = Int32(suffix), pid > 0 else { return nil }
        return pid
    }
}

/// Maintains strictly monotonic per-session traffic totals and instantaneous speeds across a dynamic PID tree.
public struct SessionTrafficAccumulator: Sendable {
    private var baselineByPID: [Int32: ProcessTrafficCounter] = [:]
    private var lastSeenByPID: [Int32: ProcessTrafficCounter] = [:]
    private var archivedBytesIn: UInt64 = 0
    private var archivedBytesOut: UInt64 = 0
    private var lastSampleDate: Date?
    private var lastTotalIn: UInt64 = 0
    private var lastTotalOut: UInt64 = 0
    private var hasEstablishedBaseline = false
    private let initialBaselineToZero: Bool

    public init(initialBaselineToZero: Bool = false) {
        self.initialBaselineToZero = initialBaselineToZero
    }

    public mutating func update(
        pids: Set<Int32>,
        snapshot: [Int32: ProcessTrafficCounter],
        alwaysBaselinePIDs: Set<Int32> = [],
        at now: Date
    ) -> (downloadSpeed: Double, uploadSpeed: Double, totalDownload: UInt64, totalUpload: UInt64) {
        // Archive bytes for tracked PIDs that exited since the previous sample.
        for (pid, last) in lastSeenByPID where !pids.contains(pid) {
            if let base = baselineByPID[pid] {
                archivedBytesIn &+= last.bytesIn >= base.bytesIn ? (last.bytesIn - base.bytesIn) : last.bytesIn
                archivedBytesOut &+= last.bytesOut >= base.bytesOut ? (last.bytesOut - base.bytesOut) : last.bytesOut
            }
            baselineByPID.removeValue(forKey: pid)
            lastSeenByPID.removeValue(forKey: pid)
        }

        // Wait until nettop has produced at least one real frame before locking in initial baseline.
        if snapshot.isEmpty && !hasEstablishedBaseline {
            return (0, 0, lastTotalIn, lastTotalOut)
        }

        var activeIn: UInt64 = 0
        var activeOut: UInt64 = 0
        var matchedAnyCounter = false
        for pid in pids {
            guard let counter = snapshot[pid] else {
                if let last = lastSeenByPID[pid], let base = baselineByPID[pid] {
                    activeIn &+= last.bytesIn >= base.bytesIn ? (last.bytesIn - base.bytesIn) : last.bytesIn
                    activeOut &+= last.bytesOut >= base.bytesOut ? (last.bytesOut - base.bytesOut) : last.bytesOut
                }
                continue
            }
            matchedAnyCounter = true
            if baselineByPID[pid] == nil {
                // For pre-existing attached PIDs (or when initialBaselineToZero is false on first tick),
                // establish baseline from current cumulative counters; for newly launched app/child PIDs,
                // start from 0 so startup network bursts are counted.
                let shouldBaselineToCurrent = alwaysBaselinePIDs.contains(pid) || (!hasEstablishedBaseline && !initialBaselineToZero)
                baselineByPID[pid] = shouldBaselineToCurrent ? counter : ProcessTrafficCounter(bytesIn: 0, bytesOut: 0)
            }
            let base = baselineByPID[pid]!
            if counter.bytesIn < base.bytesIn || counter.bytesOut < base.bytesOut {
                // Counter reset (PID reused)
                baselineByPID[pid] = counter
            }
            let effectiveBase = baselineByPID[pid]!
            lastSeenByPID[pid] = counter
            activeIn &+= counter.bytesIn >= effectiveBase.bytesIn ? (counter.bytesIn - effectiveBase.bytesIn) : 0
            activeOut &+= counter.bytesOut >= effectiveBase.bytesOut ? (counter.bytesOut - effectiveBase.bytesOut) : 0
        }

        let totalIn = max(lastTotalIn, archivedBytesIn &+ activeIn)
        let totalOut = max(lastTotalOut, archivedBytesOut &+ activeOut)

        let downloadSpeed: Double
        let uploadSpeed: Double
        if let previous = lastSampleDate {
            let dt = max(0.2, now.timeIntervalSince(previous))
            downloadSpeed = Double(totalIn &- lastTotalIn) / dt
            uploadSpeed = Double(totalOut &- lastTotalOut) / dt
        } else {
            downloadSpeed = 0
            uploadSpeed = 0
        }

        if matchedAnyCounter {
            hasEstablishedBaseline = true
        }
        lastSampleDate = now
        lastTotalIn = totalIn
        lastTotalOut = totalOut
        return (downloadSpeed, uploadSpeed, totalIn, totalOut)
    }
}

/// Shared background `/usr/bin/nettop` reader. Starts lazily when needed and stops cleanly when idle.
public final class NettopTrafficReader: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public let counters: [Int32: ProcessTrafficCounter]
        public let available: Bool
        public let note: String?
        public let updatedAt: Date?
    }

    private let lock = NSLock()
    private var process: Process?
    private var readers = 0
    private var counters: [Int32: ProcessTrafficCounter] = [:]
    private var available = true
    private var note: String?
    private var updatedAt: Date?
    private var running = false

    public init() {}

    public func retain() {
        lock.lock()
        readers += 1
        let shouldStart = !running
        if shouldStart { running = true }
        lock.unlock()
        if shouldStart {
            startProcess()
        }
    }

    public func release() {
        lock.lock()
        readers = max(0, readers - 1)
        let shouldStop = readers == 0 && running
        let proc = shouldStop ? process : nil
        if shouldStop {
            running = false
            process = nil
        }
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    public func stop() {
        lock.lock()
        readers = 0
        running = false
        let proc = process
        process = nil
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    public func latestSnapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(counters: counters, available: available, note: note, updatedAt: updatedAt)
    }

    private func startProcess() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
            proc.arguments = ["-P", "-L", "0", "-s", "1", "-x", "-J", "bytes_in,bytes_out"]
            let stdout = Pipe()
            let stderr = Pipe()
            proc.standardOutput = stdout
            proc.standardError = stderr
            proc.standardInput = FileHandle.nullDevice

            let errLock = NSLock()
            var errBuffer = Data()
            stderr.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                errLock.lock()
                if errBuffer.count < 4096 {
                    errBuffer.append(data.prefix(4096 - errBuffer.count))
                }
                errLock.unlock()
            }

            self.lock.lock()
            guard self.running else {
                self.lock.unlock()
                stderr.fileHandleForReading.readabilityHandler = nil
                try? stdout.fileHandleForReading.close()
                try? stderr.fileHandleForReading.close()
                return
            }
            self.process = proc
            self.available = true
            self.note = nil
            self.lock.unlock()

            do {
                try proc.run()
            } catch {
                stderr.fileHandleForReading.readabilityHandler = nil
                try? stdout.fileHandleForReading.close()
                try? stderr.fileHandleForReading.close()
                self.lock.lock()
                if self.process === proc {
                    self.available = false
                    self.note = "无法启动系统流量采集（nettop）：\(error.localizedDescription)"
                    self.running = false
                    self.process = nil
                }
                self.lock.unlock()
                return
            }

            var parser = NettopTrafficParser()
            var lineBuffer = Data()
            var chunk = [UInt8](repeating: 0, count: 16_384)
            let fd = stdout.fileHandleForReading.fileDescriptor

            while true {
                let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR { continue }
                    break
                }
                lineBuffer.append(contentsOf: chunk.prefix(count))
                while let newline = lineBuffer.firstIndex(of: 10) {
                    let lineData = lineBuffer.prefix(upTo: newline)
                    lineBuffer.removeSubrange(...newline)
                    let line = String(decoding: lineData, as: UTF8.self)
                    if let frame = parser.consume(line: line) {
                        self.lock.lock()
                        if self.process === proc {
                            self.counters = frame
                            self.available = true
                            self.note = nil
                            self.updatedAt = Date()
                        }
                        self.lock.unlock()
                    }
                }
                if lineBuffer.count > 1_048_576 {
                    lineBuffer.removeAll(keepingCapacity: false)
                }
            }

            let tail = parser.flush()
            if !tail.isEmpty {
                self.lock.lock()
                if self.process === proc {
                    self.counters = tail
                    self.updatedAt = Date()
                }
                self.lock.unlock()
            }

            try? stdout.fileHandleForReading.close()
            proc.waitUntilExit()
            stderr.fileHandleForReading.readabilityHandler = nil
            try? stderr.fileHandleForReading.close()

            errLock.lock()
            let errData = errBuffer
            errLock.unlock()
            let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

            self.lock.lock()
            let isCurrentProcess = (self.process === proc)
            if isCurrentProcess {
                self.process = nil
                if self.running && self.readers > 0 {
                    self.available = false
                    self.note = errText.isEmpty ? "系统流量采集（nettop）已退出（状态码 \(proc.terminationStatus)）" : "系统流量采集不可用：\(errText)"
                    self.running = false
                }
            }
            self.lock.unlock()
        }
    }
}

public enum NetworkMetricsStore {
    public static let fileName = "metrics.jsonl"
    public static let maxFileBytes: UInt64 = 16 * 1024 * 1024
    public static let maxReadSamples = 7200

    public static func fileURL(sessionDirectory: URL) -> URL {
        sessionDirectory.appendingPathComponent("network", isDirectory: true).appendingPathComponent(fileName)
    }

    public static func reset(_ fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL)
    }

    public static func append(_ sample: NetworkMetricSample, to fileURL: URL) {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.uint64Value,
           size >= maxFileBytes {
            return
        }
        guard var data = try? JSONEncoder().encode(sample) else { return }
        data.append(10) // '\n'
        if fm.fileExists(atPath: fileURL.path), let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    public static func read(from fileURL: URL) -> [NetworkMetricSample] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        let decoder = JSONDecoder()
        var samples: [NetworkMetricSample] = []
        for line in data.split(separator: 10) where !line.isEmpty {
            if let sample = try? decoder.decode(NetworkMetricSample.self, from: Data(line)) {
                samples.append(sample)
            }
        }
        if samples.count > maxReadSamples {
            return Array(samples.suffix(maxReadSamples))
        }
        return samples
    }
}

public enum NetworkMetricFormatter {
    public static func speed(_ bytesPerSec: Double) -> String {
        guard bytesPerSec.isFinite, bytesPerSec > 0 else { return "0 B/s" }
        if bytesPerSec < 1024 {
            return "\(Int(bytesPerSec.rounded())) B/s"
        }
        let kb = bytesPerSec / 1024
        if kb < 1024 {
            return String(format: kb >= 100 ? "%.0f KB/s" : "%.1f KB/s", kb)
        }
        let mb = kb / 1024
        if mb < 1024 {
            return String(format: mb >= 100 ? "%.0f MB/s" : "%.2f MB/s", mb)
        }
        let gb = mb / 1024
        return String(format: "%.2f GB/s", gb)
    }

    public static func bytes(_ value: UInt64) -> String {
        if value == 0 { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .binary)
    }
}
