import XCTest
@testable import SignaInstall

final class SignaInstallTests: XCTestCase {
    func testDeliveredRangesMergeGapsRetriesAndOutOfOrderChunks() {
        var delivered = DeliveredRanges()
        var expected: Set<Int64> = []
        let chunks: [Range<Int64>] = [
            90..<100, 0..<10, 20..<30, 45..<50, 40..<42, 20..<30,
            25..<46, 85..<96, 60..<70, 50..<60, 0..<90, 3..<8
        ]
        for chunk in chunks {
            expected.formUnion(chunk)
            XCTAssertEqual(delivered.record(chunk), Int64(expected.count), "After \(chunk)")
        }
    }

    func testConcurrentServerStartsAlwaysResolveAndAllowRestart() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let server = LoopbackHTTPServer()
        defer { server.stop() }
        let finished = expectation(description: "all replaced listeners resumed")
        finished.expectedFulfillmentCount = 16
        for index in 0..<16 {
            Task {
                defer { finished.fulfill() }
                do {
                    _ = try await server.start(servingFileAt: file, routePath: "/\(index).ipa")
                } catch is CancellationError {
                    // A later start or stop won.
                } catch {
                    XCTFail("Unexpected listener result: \(error)")
                }
            }
        }
        await fulfillment(of: [finished], timeout: 5)
        server.stop()
        XCTAssertNil(server.boundPort)
        let port = try await server.start(servingFileAt: file)
        XCTAssertEqual(server.boundPort, port)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await server.start(servingFileAt: file)
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled start replaced the current listener")
        } catch is CancellationError {}
        XCTAssertEqual(server.boundPort, port)
    }

    func testManifestURLBuilderFormatsAllLoopbackHosts() throws {
        let base = try XCTUnwrap(URL(string: "https://example.workers.dev"))

        let cases: [(LoopbackHost, String)] = [
            (.ipv4, "http://127.0.0.1:8787/app.ipa"),
            (.localhost, "http://localhost:8787/app.ipa"),
            (.ipv6, "http://[::1]:8787/app.ipa"),
        ]

        for (host, expectedPkg) in cases {
            let manifestURL = try OTAManifestURLBuilder.buildManifestURL(
                OTAManifestRequest(
                    workerBaseURL: base,
                    loopbackHost: host,
                    port: 8787,
                    packagePath: "/app.ipa",
                    bundleId: "app.signa.spike",
                    version: "1.0.0",
                    title: "Signa Spike"
                )
            )
            let comps = try XCTUnwrap(URLComponents(url: manifestURL, resolvingAgainstBaseURL: false))
            XCTAssertEqual(comps.scheme, "https")
            XCTAssertEqual(comps.host, "example.workers.dev")
            XCTAssertEqual(comps.path, "/manifest.plist")
            let urlItem = comps.queryItems?.first(where: { $0.name == "url" })?.value
            XCTAssertEqual(urlItem, expectedPkg)
            XCTAssertEqual(comps.queryItems?.first(where: { $0.name == "bundleId" })?.value, "app.signa.spike")
            XCTAssertEqual(comps.queryItems?.first(where: { $0.name == "title" })?.value, "Signa Spike")
        }
    }

    func testManifestAllowsOnlyHTTPSOrExplicitLoopbackIcons() throws {
        var request = OTAManifestRequest(
            workerBaseURL: try XCTUnwrap(URL(string: "https://worker.example")), loopbackHost: .ipv4,
            port: 8787, bundleId: "app.signa.icon", title: "Demo"
        )
        let limit = "http://localhost:8787/".padding(toLength: 1024, withPad: "a", startingAt: 0)
        for raw in [
            "https://images.example/icon.png", "http://127.0.0.1:1024/session/icon.png?x=1&y=2",
            "http://localhost:8787/session/icon.png", "http://[::1]:65535/session/icon.png", limit,
        ] {
            request.iconURL = try XCTUnwrap(URL(string: raw))
            let manifest = try OTAManifestURLBuilder.buildManifestURL(request)
            let items = try XCTUnwrap(URLComponents(url: manifest, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(items.first { $0.name == "iconUrl" }?.value, raw)
        }
        for raw in [
            "http://127.0.0.2:8787/icon.png", "http://127.1:8787/icon.png",
            "http://localhost.example:8787/icon.png", "http://[::2]:8787/icon.png",
            "http://localhost/icon.png", "http://localhost:1023/icon.png", "http://localhost:65536/icon.png",
            "http://u:p@localhost:8787/icon.png", "http://@localhost:8787/icon.png",
            "http://localhost:8787", "http://localhost:8787/icon.png#frag", "http://localhost:8787/icon.png#",
            "http://localhost:8787/i%0Acon.png", "http://localhost:8787/i%0Dcon.png",
            "ftp://localhost:8787/icon.png", limit + "a",
        ] {
            request.iconURL = try XCTUnwrap(URL(string: raw))
            XCTAssertThrowsError(try OTAManifestURLBuilder.buildManifestURL(request), raw) {
                XCTAssertEqual($0 as? OTAManifestError, .invalidMetadata("iconUrl"))
            }
        }
    }

    func testITMSServicesURLEncodesReservedCharacters() throws {
        let base = try XCTUnwrap(URL(string: "https://example.workers.dev"))
        let manifestURL = try OTAManifestURLBuilder.buildManifestURL(
            OTAManifestRequest(
                workerBaseURL: base,
                loopbackHost: .ipv4,
                port: 9000,
                bundleId: "app.signa.spike",
                version: "1.0",
                title: "Signa & Test"
            )
        )
        let itmsURL = try OTAManifestURLBuilder.buildITMSServicesURL(manifestURL: manifestURL)
        let raw = itmsURL.absoluteString
        XCTAssertTrue(raw.hasPrefix("itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.workers.dev%2Fmanifest.plist%3F"))
        XCTAssertFalse(raw.dropFirst("itms-services://?action=download-manifest&url=".count).contains("&"))
        XCTAssertFalse(raw.dropFirst("itms-services://?action=download-manifest&url=".count).contains("?"))
    }

    func testWorkerMetadataBoundariesAndEncoding() throws {
        let valid = OTAManifestRequest(
            workerBaseURL: URL(string: "https://worker.example")!, loopbackHost: .ipv4, port: 1234,
            bundleId: String(repeating: "a", count: 255), version: "1+2_3-4.5", title: String(repeating: "👋", count: 60)
        )
        let url = try OTAManifestURLBuilder.buildManifestURL(valid)
        XCTAssertTrue(url.absoluteString.contains("version=1%2B2_3-4.5"))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "title" }?.value, valid.title)
        func reject(_ field: String, _ modify: (inout OTAManifestRequest) -> Void) {
            var invalid = valid
            modify(&invalid)
            XCTAssertThrowsError(try OTAManifestURLBuilder.buildManifestURL(invalid)) {
                XCTAssertEqual($0 as? OTAManifestError, .invalidMetadata(field))
            }
        }
        for id in ["a", ".bad", "no_underscore", "two..dots", "final.", "ä.b", valid.bundleId + "a"] {
            reject("bundleId") { $0.bundleId = id }
        }
        reject("version") { $0.version = "1 beta" }
        reject("version") { $0.version = String(repeating: "1", count: 65) }
        reject("title") { $0.title += "!" }
        reject("title") { $0.title = "A\nB" }
        reject("iconUrl") { $0.iconURL = URL(string: "http://images.example/icon") }
        reject("iconUrl") { $0.iconURL = URL(string: "https://images.example/" + String(repeating: "i", count: 1024)) }
        reject("url") { $0.packagePath = "/demo.ipa#fragment" }
        reject("url") { $0.packagePath = "/" + String(repeating: "p", count: 2048) }
    }

    func testRejectsInsecureWorkerURL() throws {
        let insecure = try XCTUnwrap(URL(string: "http://example.workers.dev"))
        XCTAssertThrowsError(
            try OTAManifestURLBuilder.buildManifestURL(
                OTAManifestRequest(
                    workerBaseURL: insecure,
                    loopbackHost: .ipv4,
                    port: 8787,
                    bundleId: "app.signa.spike",
                    title: "Signa"
                )
            )
        ) { error in
            XCTAssertEqual(error as? OTAManifestError, .insecureWorkerURL)
        }
    }

    func testLoopbackServerSupportsHeadGetRange404And416() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payloadSize = 512 * 1024
        var payload = Data(count: payloadSize)
        payload.withUnsafeMutableBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for i in 0..<payloadSize {
                bytes[i] = UInt8((i * 31 + 17) & 0xFF)
            }
        }
        let fileURL = tempDir.appendingPathComponent("probe.ipa")
        try payload.write(to: fileURL)

        let server = LoopbackHTTPServer()
        let port = try await server.start(servingFileAt: fileURL, routePath: "/app.ipa")
        defer { server.stop() }
        XCTAssertGreaterThanOrEqual(port, 1024)

        let session = URLSession(configuration: .ephemeral)
        let ipv4URL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/app.ipa"))
        let localhostURL = try XCTUnwrap(URL(string: "http://localhost:\(port)/app.ipa"))

        // 1) HEAD
        var headReq = URLRequest(url: ipv4URL)
        headReq.httpMethod = "HEAD"
        let (headData, headResp) = try await session.data(for: headReq)
        let headHTTP = try XCTUnwrap(headResp as? HTTPURLResponse)
        XCTAssertEqual(headHTTP.statusCode, 200)
        XCTAssertEqual(headHTTP.value(forHTTPHeaderField: "Accept-Ranges"), "bytes")
        XCTAssertEqual(headHTTP.value(forHTTPHeaderField: "Content-Length"), "\(payloadSize)")
        XCTAssertTrue(headData.isEmpty)

        // 2) GET full via 127.0.0.1
        let (getData, getResp) = try await session.data(from: ipv4URL)
        let getHTTP = try XCTUnwrap(getResp as? HTTPURLResponse)
        XCTAssertEqual(getHTTP.statusCode, 200)
        XCTAssertEqual(getData, payload)

        // 3) GET full via localhost
        let (localData, localResp) = try await session.data(from: localhostURL)
        let localHTTP = try XCTUnwrap(localResp as? HTTPURLResponse)
        XCTAssertEqual(localHTTP.statusCode, 200)
        XCTAssertEqual(localData, payload)

        // 4) Range 0-1023
        var range1 = URLRequest(url: ipv4URL)
        range1.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (r1Data, r1Resp) = try await session.data(for: range1)
        let r1HTTP = try XCTUnwrap(r1Resp as? HTTPURLResponse)
        XCTAssertEqual(r1HTTP.statusCode, 206)
        XCTAssertEqual(r1HTTP.value(forHTTPHeaderField: "Content-Range"), "bytes 0-1023/\(payloadSize)")
        XCTAssertEqual(r1Data, payload.subdata(in: 0..<1024))

        // 5) Range 1000-1999
        var range2 = URLRequest(url: ipv4URL)
        range2.setValue("bytes=1000-1999", forHTTPHeaderField: "Range")
        let (r2Data, r2Resp) = try await session.data(for: range2)
        let r2HTTP = try XCTUnwrap(r2Resp as? HTTPURLResponse)
        XCTAssertEqual(r2HTTP.statusCode, 206)
        XCTAssertEqual(r2HTTP.value(forHTTPHeaderField: "Content-Range"), "bytes 1000-1999/\(payloadSize)")
        XCTAssertEqual(r2Data, payload.subdata(in: 1000..<2000))

        // 6) Unknown path -> 404
        let badPath = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/missing.ipa"))
        let (_, badPathResp) = try await session.data(from: badPath)
        XCTAssertEqual((badPathResp as? HTTPURLResponse)?.statusCode, 404)

        // 7) Invalid range -> 416
        var badRange = URLRequest(url: ipv4URL)
        badRange.setValue("bytes=\(payloadSize + 100)-\(payloadSize + 200)", forHTTPHeaderField: "Range")
        let (_, badRangeResp) = try await session.data(for: badRange)
        XCTAssertEqual((badRangeResp as? HTTPURLResponse)?.statusCode, 416)
    }

    func testLoopbackServerReportsMonotonicProgressWithoutDoubleCountingRetries() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let totalSize = 1024 * 1024
        let payload = Data(repeating: 0x5A, count: totalSize)
        let fileURL = tempDir.appendingPathComponent("update.ipa")
        try payload.write(to: fileURL)

        final class ProgressRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var events: [(bytes: Int64, total: Int64)] = []

            func record(_ bytes: Int64, _ total: Int64) {
                lock.lock()
                events.append((bytes, total))
                lock.unlock()
            }

            func snapshot() -> [(bytes: Int64, total: Int64)] {
                lock.lock()
                defer { lock.unlock() }
                return events
            }
        }

        let recorder = ProgressRecorder()
        let server = LoopbackHTTPServer()
        let port = try await server.start(
            servingFileAt: fileURL,
            routePath: "/app.ipa",
            onProgress: { transferred, total in
                recorder.record(transferred, total)
            }
        )
        defer { server.stop() }

        let session = URLSession(configuration: .ephemeral)
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/app.ipa"))

        // 1) HEAD emits zero progress callbacks
        var headReq = URLRequest(url: url)
        headReq.httpMethod = "HEAD"
        _ = try await session.data(for: headReq)
        XCTAssertTrue(recorder.snapshot().isEmpty)

        // 2) First half GET
        var firstHalf = URLRequest(url: url)
        firstHalf.setValue("bytes=0-524287", forHTTPHeaderField: "Range")
        let (d1, r1) = try await session.data(for: firstHalf)
        XCTAssertEqual((r1 as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(d1.count, 524_288)
        let afterFirst = recorder.snapshot()
        XCTAssertFalse(afterFirst.isEmpty)
        XCTAssertEqual(afterFirst.last?.bytes, 524_288)
        XCTAssertEqual(afterFirst.last?.total, Int64(totalSize))

        // 3) Overlapping retry of first half must not double-count
        var retryHalf = URLRequest(url: url)
        retryHalf.setValue("bytes=0-524287", forHTTPHeaderField: "Range")
        let (d2, r2) = try await session.data(for: retryHalf)
        XCTAssertEqual((r2 as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(d2.count, 524_288)
        let afterRetry = recorder.snapshot()
        XCTAssertEqual(afterRetry.count, afterFirst.count)
        XCTAssertEqual(afterRetry.last?.bytes, 524_288)

        // 4) Second half completes total monotonically
        var secondHalf = URLRequest(url: url)
        secondHalf.setValue("bytes=524288-1048575", forHTTPHeaderField: "Range")
        let (d3, r3) = try await session.data(for: secondHalf)
        XCTAssertEqual((r3 as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(d3.count, 524_288)
        let finalEvents = recorder.snapshot()
        XCTAssertEqual(finalEvents.last?.bytes, Int64(totalSize))
        XCTAssertEqual(finalEvents.last?.total, Int64(totalSize))
        for idx in 1..<finalEvents.count {
            XCTAssertGreaterThan(finalEvents[idx].bytes, finalEvents[idx - 1].bytes)
        }
    }
}
