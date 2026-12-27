import Darwin
import Foundation
import XCTest
@testable import SignaInstall

/// URLSession can discard an unexpected HEAD body and normalize headers. Read the
/// entire connection instead, with bounded I/O and no proxy, DNS or HTTP cache.
private struct LoopbackPeer: Sendable {
    let stream: FileHandle

    init(port: UInt16) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var flag: Int32 = 1
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0
        else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        var endpoint = sockaddr_in()
        endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        endpoint.sin_family = sa_family_t(AF_INET)
        endpoint.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        endpoint.sin_port = port.bigEndian
        let result = withUnsafePointer(to: &endpoint) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    func send(_ text: String) throws {
        try stream.write(contentsOf: Data(text.utf8))
    }

    struct Reply {
        let status: Int
        let fields: [String: String]
        let body: Data
    }

    func receive() throws -> Reply {
        let raw = try XCTUnwrap(stream.readToEnd())
        let separator = try XCTUnwrap(raw.range(of: Data("\r\n\r\n".utf8)))
        let header = String(decoding: raw[..<separator.lowerBound], as: UTF8.self)
        let lines = header.components(separatedBy: "\r\n")
        let status = try XCTUnwrap(lines.first?.split(separator: " ").dropFirst().first.flatMap { Int($0) })
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            let colon = try XCTUnwrap(line.firstIndex(of: ":"))
            let name = line[..<colon].lowercased()
            XCTAssertNil(fields[name], "Duplicate response header: \(name)")
            fields[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return Reply(status: status, fields: fields, body: raw.subdata(in: separator.upperBound..<raw.count))
    }
}

final class LoopbackHTTPBoundaryTests: XCTestCase {
    private let server = LoopbackHTTPServer()
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ipa")
    private let sample = Data(0..<64)

    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: file)
        try super.tearDownWithError()
    }

    private func request(
        _ port: UInt16, method: String = "GET", path: String = "/app.ipa", range: String? = nil
    ) throws -> LoopbackPeer.Reply {
        let peer = try LoopbackPeer(port: port)
        let fields = range.map { "Range: \($0)\r\n" } ?? ""
        try peer.send("\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(fields)\r\n")
        return try peer.receive()
    }

    func testSuffixOpenEndedAndClippedRangesReturnExactInclusiveBytes() async throws {
        try sample.write(to: file)
        let port = try await server.start(servingFileAt: file)
        let cases: [(String, Range<Int>)] = [
            ("bytes=-1", 63..<64), ("bytes=-13", 51..<64), ("bytes=-90", 0..<64),
            ("bytes=0-", 0..<64), ("ByTeS=9-", 9..<64), ("bytes=63-", 63..<64),
            ("bytes=7-7", 7..<8), ("bytes=59-900", 59..<64), ("bytes=0001-0003", 1..<4),
        ]
        for (range, expected) in cases {
            let reply = try request(port, range: range)
            XCTAssertEqual(reply.status, 206, range)
            XCTAssertEqual(reply.fields["accept-ranges"], "bytes", range)
            XCTAssertEqual(reply.fields["content-length"], "\(expected.count)", range)
            XCTAssertEqual(reply.fields["content-range"], "bytes \(expected.lowerBound)-\(expected.upperBound - 1)/64", range)
            XCTAssertEqual(reply.body, sample.subdata(in: expected), range)
        }
    }

    func testMultiRangeAndUnsatisfiableRequestsReturn416WithFileSizeAndNoBody() async throws {
        try sample.write(to: file)
        let port = try await server.start(servingFileAt: file)
        // This OTA server deliberately serves only one byte interval per GET.
        for range in ["bytes=0-3,8-10", "bytes=0-0, -4", "bytes=64-", "bytes=99-105", "bytes=8-7",
                      "bytes=-0", "bytes=-", "bytes=2--4", "bytes=9223372036854775808-", "bytes=a-b"] {
            let reply = try request(port, range: range)
            XCTAssertEqual(reply.status, 416, range)
            XCTAssertEqual(reply.fields["accept-ranges"], "bytes", range)
            XCTAssertEqual(reply.fields["content-range"], "bytes */64", range)
            XCTAssertEqual(reply.fields["content-length"], "0", range)
            XCTAssertTrue(reply.body.isEmpty, range)
        }
    }

    func testOnlyDecimalBytePositionsAndOneRangeFieldAreAccepted() async throws {
        try sample.write(to: file)
        let port = try await server.start(servingFileAt: file)
        for range in ["bytes=+2-5", "bytes=2-+5", "bytes=-+2", "bytes=2 -5", "bytes=2- 5"] {
            let reply = try request(port, range: range)
            XCTAssertEqual(reply.status, 416, range)
            XCTAssertTrue(reply.body.isEmpty, range)
        }

        let peer = try LoopbackPeer(port: port)
        try peer.send("GET /app.ipa HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nRange: bytes=1-2\r\nrAnGe: bytes=4-5\r\n\r\n")
        let duplicate = try peer.receive()
        XCTAssertEqual(duplicate.status, 416)
        XCTAssertEqual(duplicate.fields["content-range"], "bytes */64")
        XCTAssertTrue(duplicate.body.isEmpty)
    }

    func testDecimalRangesLargerThanInt64ClipWithoutWrappingOrAcceptingGarbage() async throws {
        try sample.write(to: file)
        let port = try await server.start(servingFileAt: file)
        let large = String(repeating: "9", count: 64)
        let suffix = try request(port, range: "bytes=-\(large)")
        XCTAssertEqual(suffix.status, 206)
        XCTAssertEqual(suffix.body, sample)
        let tail = try request(port, range: "bytes=60-\(large)")
        XCTAssertEqual(tail.status, 206)
        XCTAssertEqual(tail.fields["content-range"], "bytes 60-63/64")
        XCTAssertEqual(tail.body, sample.suffix(4))
        XCTAssertEqual(try request(port, range: "bytes=\(large)-").status, 416)
        XCTAssertEqual(try request(port, range: "bytes=0-\(large)x").status, 416)
    }

    private final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [(bytes: Int64, total: Int64)] = []
        func record(_ bytes: Int64, _ total: Int64) { lock.withLock { events.append((bytes, total)) } }
        var snapshot: [(bytes: Int64, total: Int64)] { lock.withLock { events } }
    }

    func testIconGETAndHEADNeverContributeToIPAProgress() async throws {
        try sample.write(to: file)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let progress = Progress()
        let path = "/session/icon.png"
        let port = try await server.start(
            servingFileAt: file, iconData: png, iconRoutePath: path, onProgress: { progress.record($0, $1) }
        )
        for method in ["GET", "HEAD"] {
            let icon = try request(port, method: method, path: path, range: "bytes=0-2")
            XCTAssertEqual(icon.status, 200)
            XCTAssertEqual(icon.fields["content-type"], "image/png")
            XCTAssertEqual(icon.fields["content-length"], "\(png.count)")
            XCTAssertEqual(icon.fields["cache-control"], "no-store")
            XCTAssertEqual(icon.fields["x-content-type-options"], "nosniff")
            XCTAssertEqual(icon.fields["connection"], "close")
            XCTAssertEqual(icon.body, method == "GET" ? png : Data())
        }
        XCTAssertEqual(try request(port, path: "/icon.png").status, 404)
        XCTAssertEqual(try request(port, method: "POST", path: path).status, 405)
        XCTAssertTrue(progress.snapshot.isEmpty)
        XCTAssertEqual(try request(port, range: "bytes=60-63").body, sample.suffix(4))
        XCTAssertEqual(progress.snapshot.last?.bytes, 4)
        XCTAssertEqual(try request(port, path: path).body, png)
        XCTAssertEqual(progress.snapshot.last?.bytes, 4)
        XCTAssertEqual(try request(port).body, sample)
        XCTAssertEqual(progress.snapshot.last?.bytes, Int64(sample.count))
        server.stop()
        let next = try await server.start(servingFileAt: file)
        XCTAssertEqual(try request(next, path: path).status, 404)
    }

    func testInvalidOrConflictingIconRoutesAndNonPNGData() async throws {
        try sample.write(to: file)
        for route in ["icon.png", "/app.ipa", "/app.ipa?icon", "/icon.png#fragment"] {
            do {
                _ = try await server.start(servingFileAt: file, iconRoutePath: route)
                XCTFail("Accepted invalid icon route")
            } catch LoopbackServerError.invalidRoutePath(let rejected) {
                XCTAssertEqual(rejected, route)
            }
        }
        for bytes: Data? in [nil, Data(), Data([0x89, 0x50]), sample] {
            let port = try await server.start(servingFileAt: file, iconData: bytes, iconRoutePath: "/icon.png")
            XCTAssertEqual(try request(port, path: "/icon.png").status, 404)
            XCTAssertEqual(try request(port).body, sample)
        }
    }

    func testHEADReturnsGETHeadersWithoutBodyOnTheWireIncluding404() async throws {
        try sample.write(to: file)
        let port = try await server.start(servingFileAt: file)
        for (path, status) in [("/app.ipa?check=1", 200), ("/missing.ipa", 404)] {
            let get = try request(port, path: path)
            XCTAssertEqual(get.status, status)
            XCTAssertFalse(get.body.isEmpty)
            XCTAssertEqual(get.fields["content-length"], "\(get.body.count)")
            // Range applies only to GET. It must not turn HEAD into a partial stream.
            for range: String? in [nil, "bytes=2-8", "bytes=500-"] {
                let head = try request(port, method: "HEAD", path: path, range: range)
                XCTAssertEqual(head.status, get.status)
                XCTAssertEqual(head.fields, get.fields)
                XCTAssertTrue(head.body.isEmpty)
            }
        }
    }

    func testHeaderLimitCountsTerminatorAndSuppressesBodyForOversizedHEAD() async throws {
        try sample.write(to: file)
        let port = try await server.start(servingFileAt: file)
        let limit = 16 * 1024
        func probe(_ method: String, bytes: Int, terminated: Bool = true) throws -> LoopbackPeer.Reply {
            let peer = try LoopbackPeer(port: port)
            let prefix = "\(method) /app.ipa HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nX-Fill: "
            let ending = terminated ? "\r\n\r\n" : ""
            let padding = String(repeating: "x", count: bytes - prefix.utf8.count - ending.utf8.count)
            try peer.send(prefix + padding + ending)
            return try peer.receive()
        }
        XCTAssertEqual(try probe("GET", bytes: limit).body, sample)
        for terminated in [true, false] {
            let get = try probe("GET", bytes: limit + 1, terminated: terminated)
            let head = try probe("HEAD", bytes: limit + 1, terminated: terminated)
            XCTAssertEqual(get.status, 431)
            XCTAssertEqual(get.fields["content-length"], "\(get.body.count)")
            XCTAssertFalse(get.body.isEmpty)
            XCTAssertEqual(head.status, 431)
            XCTAssertEqual(head.fields, get.fields)
            XCTAssertTrue(head.body.isEmpty)
        }
    }

    private func waitForConnections(_ expected: Int, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while server.activeConnectionCount != expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(server.activeConnectionCount, expected, line: line)
        if expected == 0 {
            // No further callbacks should be needed to release the last file.
            XCTAssertEqual(try Self.openIPAHandles(for: file), 0, line: line)
        }
    }

    /// Count only descriptors for our fixture, not unrelated sockets/logs opened
    /// by XCTest or Network.framework on other threads.
    private static func openIPAHandles(for file: URL) throws -> Int {
        var expected = stat()
        guard lstat(file.path, &expected) == 0 else { throw CocoaError(.fileReadUnknown) }
        let descriptors = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd")
        return descriptors.filter { name in
            var actual = stat()
            guard let fd = Int32(name), fstat(fd, &actual) == 0 else { return false }
            return actual.st_dev == expected.st_dev && actual.st_ino == expected.st_ino
        }.count
    }

    func testDisconnectDuringHeadersAndBodyReleasesConnectionsAndIPAHandlesWithoutStopping() async throws {
        // A sparse file exceeds socket buffers without writing a large fixture.
        try sample.write(to: file)
        let writer = try FileHandle(forWritingTo: file)
        try writer.truncate(atOffset: 32 * 1024 * 1024)
        try writer.close()
        let port = try await server.start(servingFileAt: file)
        let start = "GET /app.ipa HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
        XCTAssertEqual(try Self.openIPAHandles(for: file), 0)
        for _ in 0..<4 {
            let partial = try LoopbackPeer(port: port)
            try partial.send(start)
            try await waitForConnections(1)
            XCTAssertEqual(try Self.openIPAHandles(for: file), 0)
            try partial.stream.close()
            try await waitForConnections(0)

            let peer = try LoopbackPeer(port: port)
            try peer.send(start + "\r\n")
            var received = Data()
            while received.count < 1024 {
                let chunk = try XCTUnwrap(peer.stream.read(upToCount: 1024 - received.count))
                guard !chunk.isEmpty else { return XCTFail("Unexpected EOF during transfer") }
                received.append(chunk)
            }
            XCTAssertTrue(received.starts(with: "HTTP/1.1 200 ".utf8))
            XCTAssertNotNil(received.range(of: sample))
            XCTAssertEqual(server.activeConnectionCount, 1)
            XCTAssertEqual(try Self.openIPAHandles(for: file), 1)

            // Abort with unread body data. Cleanup must occur before stop() or restart.
            var reset = linger(l_onoff: 1, l_linger: 0)
            XCTAssertEqual(setsockopt(peer.stream.fileDescriptor, SOL_SOCKET, SO_LINGER, &reset,
                                      socklen_t(MemoryLayout<linger>.size)), 0)
            try peer.stream.close()
            try await waitForConnections(0)
        }

        let retry = try request(port, range: "bytes=0-63")
        XCTAssertEqual(retry.status, 206)
        XCTAssertEqual(retry.body, sample)
        XCTAssertEqual(server.boundPort, port)
        try await waitForConnections(0)
    }

    func testConcurrentRangesMergeSelfUpdateProgressAndCompleteOnlyAfterTheGapCloses() async throws {
        // Several requests cross the 256 KiB streaming boundary. Each block has
        // different contents so a shared cursor or seek error cannot go unnoticed.
        let unit = 64 * 1024
        let payload = (UInt8(0)..<16).reduce(into: Data()) { data, block in
            data.append(Data(repeating: block, count: unit))
        } + sample
        try payload.write(to: file)
        let progress = Progress()
        let port = try await server.start(servingFileAt: file, onProgress: { progress.record($0, $1) })
        let intervals = [
            0..<(6 * unit + 3), (4 * unit + 2)..<(9 * unit), (12 * unit)..<payload.count,
            (14 * unit)..<(payload.count - 1), 0..<(6 * unit + 3),
        ]
        // Hold back the last CRLF until all five requests are active on one listener.
        let peers = try intervals.map { interval in
            let peer = try LoopbackPeer(port: port)
            try peer.send("GET /app.ipa HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
                + "Range: bytes=\(interval.lowerBound)-\(interval.upperBound - 1)\r\n")
            return peer
        }
        try await waitForConnections(peers.count)
        XCTAssertTrue(progress.snapshot.isEmpty)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (peer, interval) in zip(peers, intervals) {
                group.addTask {
                    try peer.send("\r\n")
                    let reply = try peer.receive()
                    XCTAssertEqual(reply.status, 206)
                    XCTAssertEqual(reply.fields["content-range"],
                                   "bytes \(interval.lowerBound)-\(interval.upperBound - 1)/\(payload.count)")
                    XCTAssertEqual(reply.body, payload.subdata(in: interval))
                }
            }
            try await group.waitForAll()
        }

        // The union has a three-block gap, although the sum of response lengths
        // exceeds the whole file. Replaying covered bytes cannot fill that gap.
        let partial = progress.snapshot
        XCTAssertEqual(partial.last?.bytes, Int64(payload.count - 3 * unit))
        XCTAssertEqual(try request(port, range: "bytes=0-\(9 * unit - 1)").status, 206)
        XCTAssertEqual(try request(port, method: "HEAD").status, 200)
        XCTAssertEqual(try request(port, range: "bytes=\(payload.count)-").status, 416)
        XCTAssertEqual(progress.snapshot.count, partial.count)

        let bridge = try request(port, range: "bytes=\(8 * unit)-\(13 * unit - 1)")
        XCTAssertEqual(bridge.body, payload.subdata(in: (8 * unit)..<(13 * unit)))
        XCTAssertEqual(try request(port, range: "bytes=-64").body, sample)
        let all = progress.snapshot
        XCTAssertTrue(all.allSatisfy { $0.total == Int64(payload.count) && $0.bytes > 0 && $0.bytes <= $0.total })
        XCTAssertTrue(zip(all, all.dropFirst()).allSatisfy { $0.bytes < $1.bytes })
        XCTAssertEqual(all.last?.bytes, Int64(payload.count))
        XCTAssertEqual(all.filter { $0.bytes == $0.total }.count, 1)
        try await waitForConnections(0)
        XCTAssertEqual(server.boundPort, port)
    }

    func testStoppingFromProgressClosesTheStreamBeforeReturningToItsCallback() async throws {
        try Data(repeating: 0xA5, count: 512 * 1024).write(to: file)
        let stopped = expectation(description: "stopped after first chunk")
        stopped.assertForOverFulfill = true
        let file = self.file
        let port = try await server.start(servingFileAt: file, onProgress: { [server] bytes, total in
            XCTAssertGreaterThan(bytes, 0)
            XCTAssertLessThan(bytes, total)
            server.stop()
            XCTAssertNil(server.boundPort)
            XCTAssertEqual(server.activeConnectionCount, 0)
            // No pending send callback can run on the server queue until we return.
            XCTAssertEqual(try? Self.openIPAHandles(for: file), 0)
            stopped.fulfill()
        })
        let peer = try LoopbackPeer(port: port)
        try peer.send("GET /app.ipa HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n")
        defer { try? peer.stream.close() }
        await fulfillment(of: [stopped], timeout: 5)
    }

    func testEmptyFileHasConsistentZeroLengthAndNoSatisfiableStartOffset() async throws {
        try Data().write(to: file)
        let port = try await server.start(servingFileAt: file)
        let get = try request(port)
        let head = try request(port, method: "HEAD")
        XCTAssertEqual(get.status, 200)
        XCTAssertEqual(get.fields["content-length"], "0")
        XCTAssertEqual(head.fields, get.fields)
        XCTAssertTrue(head.body.isEmpty && get.body.isEmpty)
        let range = try request(port, range: "bytes=0-")
        XCTAssertEqual(range.status, 416)
        XCTAssertEqual(range.fields["content-range"], "bytes */0")
        XCTAssertTrue(range.body.isEmpty)
    }
}
