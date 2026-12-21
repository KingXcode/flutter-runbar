import XCTest
import Darwin
@testable import RunbarCore

final class ProcessNetworkMetricsTests: XCTestCase {
    func testNettopParserExtractsFramesAndDottedProcessNames() {
        var parser = NettopTrafficParser()
        XCTAssertNil(parser.consume(line: "time,,bytes_in,bytes_out,"))
        XCTAssertNil(parser.consume(line: "08:30:00.100,com.apple.WebKit.Networking.4521,10240,2048,"))
        XCTAssertNil(parser.consume(line: "08:30:00.100,Runner.9988,500,120,"))
        let frame1 = parser.consume(line: "time,,bytes_in,bytes_out,")
        XCTAssertEqual(frame1?[4521], ProcessTrafficCounter(bytesIn: 10240, bytesOut: 2048))
        XCTAssertEqual(frame1?[9988], ProcessTrafficCounter(bytesIn: 500, bytesOut: 120))

        XCTAssertNil(parser.consume(line: "08:30:01.100,Runner.9988,2500,620,"))
        let frame2 = parser.flush()
        XCTAssertEqual(frame2[9988], ProcessTrafficCounter(bytesIn: 2500, bytesOut: 620))
    }

    func testSessionTrafficAccumulatorHandlesBaselineChildSpawnAndExit() {
        var acc = SessionTrafficAccumulator()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        // Initial tick establishes baseline for already-running PID 100.
        let r0 = acc.update(
            pids: [100],
            snapshot: [100: ProcessTrafficCounter(bytesIn: 50_000, bytesOut: 10_000)],
            at: t0
        )
        XCTAssertEqual(r0.downloadSpeed, 0)
        XCTAssertEqual(r0.uploadSpeed, 0)
        XCTAssertEqual(r0.totalDownload, 0)
        XCTAssertEqual(r0.totalUpload, 0)

        // 1 second later: PID 100 downloads 2048 B, uploads 512 B; child PID 200 spawns with 1000 B in / 200 B out.
        let t1 = t0.addingTimeInterval(1.0)
        let r1 = acc.update(
            pids: [100, 200],
            snapshot: [
                100: ProcessTrafficCounter(bytesIn: 52_048, bytesOut: 10_512),
                200: ProcessTrafficCounter(bytesIn: 1_000, bytesOut: 200)
            ],
            at: t1
        )
        XCTAssertEqual(r1.totalDownload, 3_048)
        XCTAssertEqual(r1.totalUpload, 712)
        XCTAssertEqual(r1.downloadSpeed, 3_048, accuracy: 0.1)
        XCTAssertEqual(r1.uploadSpeed, 712, accuracy: 0.1)

        // 1 second later: child PID 200 exits; PID 100 adds 1000 B in / 0 B out. Totals must stay monotonic.
        let t2 = t1.addingTimeInterval(1.0)
        let r2 = acc.update(
            pids: [100],
            snapshot: [100: ProcessTrafficCounter(bytesIn: 53_048, bytesOut: 10_512)],
            at: t2
        )
        XCTAssertEqual(r2.totalDownload, 4_048)
        XCTAssertEqual(r2.totalUpload, 712)
        XCTAssertEqual(r2.downloadSpeed, 1_000, accuracy: 0.1)
        XCTAssertEqual(r2.uploadSpeed, 0, accuracy: 0.1)
    }

    func testSessionTrafficAccumulatorDelaysBaselineUntilNettopProducesFirstFrame() {
        var acc = SessionTrafficAccumulator()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        // Tick 0: nettop just launched and hasn't emitted a frame yet.
        let r0 = acc.update(pids: [500], snapshot: [:], alwaysBaselinePIDs: [500], at: t0)
        XCTAssertEqual(r0.totalDownload, 0)
        XCTAssertEqual(r0.downloadSpeed, 0)

        // Tick 1: nettop emits first frame showing already-running app had 500 MB prior traffic.
        let t1 = t0.addingTimeInterval(1.0)
        let r1 = acc.update(
            pids: [500],
            snapshot: [500: ProcessTrafficCounter(bytesIn: 500_000_000, bytesOut: 100_000_000)],
            alwaysBaselinePIDs: [500],
            at: t1
        )
        XCTAssertEqual(r1.totalDownload, 0)
        XCTAssertEqual(r1.totalUpload, 0)
        XCTAssertEqual(r1.downloadSpeed, 0)

        // Tick 2: only the new delta is counted.
        let t2 = t1.addingTimeInterval(1.0)
        let r2 = acc.update(
            pids: [500],
            snapshot: [500: ProcessTrafficCounter(bytesIn: 500_004_096, bytesOut: 100_001_024)],
            alwaysBaselinePIDs: [500],
            at: t2
        )
        XCTAssertEqual(r2.totalDownload, 4_096)
        XCTAssertEqual(r2.totalUpload, 1_024)
        XCTAssertEqual(r2.downloadSpeed, 4_096, accuracy: 0.1)
        XCTAssertEqual(r2.uploadSpeed, 1_024, accuracy: 0.1)
    }

    func testProcessTCPCollectorDetectsLoopbackListener() {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindResult, 0)
        XCTAssertEqual(listen(fd, 1), 0)

        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        XCTAssertEqual(nameResult, 0)
        let port = Int(UInt16(bigEndian: bound.sin_port))
        XCTAssertGreaterThan(port, 0)

        let pid = getpid()
        let pids = ProcessTCPCollector.descendantPIDs(roots: [pid])
        XCTAssertTrue(pids.contains(pid))

        let sockets = ProcessTCPCollector.tcpSockets(for: [pid])
        let matched = sockets.first { $0.localPort == port && $0.state == .listen }
        XCTAssertNotNil(matched)
        XCTAssertEqual(matched?.localAddress, "127.0.0.1")
        XCTAssertEqual(matched?.isLoopback, true)
    }

    func testNetworkMetricsStoreRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = NetworkMetricsStore.fileURL(sessionDirectory: tmp)

        let s1 = NetworkMetricSample(
            timestamp: Date(timeIntervalSince1970: 1_700_000_001),
            allCounts: TCPStateCounts(total: 10, established: 6, closeWait: 1, timeWait: 2, listen: 1),
            externalCounts: TCPStateCounts(total: 7, established: 5, closeWait: 1, timeWait: 1, listen: 0),
            downloadBytesPerSec: 12_345,
            uploadBytesPerSec: 6_789,
            totalDownloadBytes: 100_000,
            totalUploadBytes: 20_000
        )
        let s2 = NetworkMetricSample(
            timestamp: Date(timeIntervalSince1970: 1_700_000_002),
            allCounts: TCPStateCounts(total: 12, established: 8, closeWait: 0, timeWait: 3, listen: 1),
            externalCounts: TCPStateCounts(total: 9, established: 7, closeWait: 0, timeWait: 2, listen: 0),
            downloadBytesPerSec: 25_000,
            uploadBytesPerSec: 1_000,
            totalDownloadBytes: 125_000,
            totalUploadBytes: 21_000
        )
        NetworkMetricsStore.append(s1, to: file)
        NetworkMetricsStore.append(s2, to: file)

        let loaded = NetworkMetricsStore.read(from: file)
        XCTAssertEqual(loaded, [s1, s2])
    }

    func testFormatterOutputsHumanReadableUnits() {
        XCTAssertEqual(NetworkMetricFormatter.speed(0), "0 B/s")
        XCTAssertEqual(NetworkMetricFormatter.speed(512), "512 B/s")
        XCTAssertEqual(NetworkMetricFormatter.speed(1536), "1.5 KB/s")
        XCTAssertEqual(NetworkMetricFormatter.speed(2 * 1024 * 1024), "2.00 MB/s")
    }

    func testProxyConnectionIsNotFilteredAsLoopback() {
        let proxySocket = TCPSocketRecord(
            pid: 1234,
            processName: "Runner",
            family: 4,
            state: .established,
            localAddress: "127.0.0.1",
            localPort: 54321,
            remoteAddress: "127.0.0.1",
            remotePort: 8899,
            proxyPort: 8899
        )
        XCTAssertTrue(proxySocket.isProxyConnection)
        XCTAssertFalse(proxySocket.isLoopback)

        let vmServiceSocket = TCPSocketRecord(
            pid: 1234,
            processName: "Runner",
            family: 4,
            state: .established,
            localAddress: "127.0.0.1",
            localPort: 54322,
            remoteAddress: "127.0.0.1",
            remotePort: 61234,
            proxyPort: 8899
        )
        XCTAssertFalse(vmServiceSocket.isProxyConnection)
        XCTAssertTrue(vmServiceSocket.isLoopback)
    }
}
