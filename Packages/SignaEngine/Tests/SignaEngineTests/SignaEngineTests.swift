import CryptoKit
import Foundation
import SignaCore
import XCTest
@testable import SignaEngine

final class SignaEngineTests: XCTestCase {
    func runTool(_ path: String, args: [String], cwd: URL? = nil) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.currentDirectoryURL = cwd
        let stderr = Pipe()
        proc.standardError = stderr
        proc.standardOutput = Pipe()
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTFail("Tool \(path) \(args.joined(separator: " ")) failed (\(proc.terminationStatus)): \(errText)")
            throw NSError(domain: "TestTool", code: Int(proc.terminationStatus))
        }
    }

    private func wrapCMS(plist: [String: Any]) throws -> Data {
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let encap = DERParser.encodeSequence([
            DERParser.encodeOID("1.2.840.113549.1.7.1"),
            DERParser.encodeExplicitContext(tagNumber: 0, content: DERParser.encodeOctetString(xml)),
        ])
        let signedData = DERParser.encodeSequence([
            DERParser.encodeInteger(Data([0x01])),
            DERParser.encodeTLV(tag: 0x31, content: Data()),
            encap,
            DERParser.encodeTLV(tag: 0x31, content: Data()), // signerInfos
        ])
        return DERParser.encodeSequence([
            DERParser.encodeOID(CMSUnwrapper.signedDataOID),
            DERParser.encodeExplicitContext(tagNumber: 0, content: signedData),
        ])
    }

    func testFastIPAArchivePreservesSymlinksPermissionsAndStoreVsDeflate() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaZipTest-\(UUID().uuidString)")
        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        let fwCurrent = srcDir.appendingPathComponent("Payload/Demo.app/Frameworks/Foo.framework/Versions/A", isDirectory: true)
        try fm.createDirectory(at: fwCurrent, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let execURL = srcDir.appendingPathComponent("Payload/Demo.app/Demo")
        try Data("executable-bytes".utf8).write(to: execURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        let binURL = fwCurrent.appendingPathComponent("Foo")
        try Data("framework-binary".utf8).write(to: binURL)

        let symURL = srcDir.appendingPathComponent("Payload/Demo.app/Frameworks/Foo.framework/Foo")
        try fm.createSymbolicLink(atPath: symURL.path, withDestinationPath: "Versions/A/Foo")

        for mode in [FastArchiveCompression.store, FastArchiveCompression.standard] {
            let zipURL = root.appendingPathComponent("out-\(mode.rawValue).ipa")
            let outDir = root.appendingPathComponent("extract-\(mode.rawValue)", isDirectory: true)
            try FastIPAArchive.archive(directory: srcDir, to: zipURL, compression: mode)
            try FastIPAArchive.extract(zipURL: zipURL, to: outDir)

            let extractedSym = outDir.appendingPathComponent("Payload/Demo.app/Frameworks/Foo.framework/Foo")
            let target = try fm.destinationOfSymbolicLink(atPath: extractedSym.path)
            XCTAssertEqual(target, "Versions/A/Foo")

            let extractedExec = outDir.appendingPathComponent("Payload/Demo.app/Demo")
            let attrs = try fm.attributesOfItem(atPath: extractedExec.path)
            let perm = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            XCTAssertNotEqual(perm & 0o111, 0, "Executable permission bit must survive zip/unzip")
            XCTAssertEqual(try Data(contentsOf: extractedExec), Data("executable-bytes".utf8))
        }
    }

    func testSigningExtractionAddsOwnerWriteWithoutChangingOrdinaryExtraction() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let input = root.appendingPathComponent("source")
        let ipa = root.appendingPathComponent("demo.ipa")
        let files = ["Payload/Demo.app/Frameworks/Bin": 0o555, "Payload/Demo.app/PlugIns/Widget.appex/Info.plist": 0o444]
        for (relative, mode) in files {
            let file = input.appendingPathComponent(relative)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2]).write(to: file)
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        }
        try FastIPAArchive.archive(directory: input, to: ipa)
        for signing in [false, true] {
            let output = root.appendingPathComponent("extracted-\(signing)")
            try FastIPAArchive.extract(zipURL: ipa, to: output, writableForSigning: signing)
            for (relative, mode) in files {
                let file = output.appendingPathComponent(relative)
                let attrs = try fm.attributesOfItem(atPath: file.path)
                XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, signing ? (mode | 0o600) : mode)
                XCTAssertEqual(try Data(contentsOf: file), Data([1, 2]))
            }
        }
    }

    func testArchivePublicationCleansUpFailuresAndPreservesExistingOutput() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let final = root.appendingPathComponent("demo.ipa")
        XCTAssertThrowsError(try SignaSigningEngine.publishArchive(to: final, jobID: UUID()) { partial in
            try Data([1]).write(to: partial)
            XCTAssertFalse(fm.fileExists(atPath: final.path))
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).isEmpty)

        try SignaSigningEngine.publishArchive(to: final, jobID: UUID()) { partial in
            try Data([2]).write(to: partial)
            XCTAssertFalse(fm.fileExists(atPath: final.path))
        }
        XCTAssertThrowsError(try SignaSigningEngine.publishArchive(to: final, jobID: UUID()) { partial in
            try Data([3]).write(to: partial)
        })
        XCTAssertEqual(try Data(contentsOf: final), Data([2]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["demo.ipa"])
    }

    func testArchiveProgressBatchesAndStopsAtCancellation() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let input = root.appendingPathComponent("input")
        let output = root.appendingPathComponent("output")
        let zip = root.appendingPathComponent("demo.ipa")
        try fm.createDirectory(at: input, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for index in 0..<51 {
            try Data([1]).write(to: input.appendingPathComponent(String(index)))
        }
        var counts: [UInt64] = []
        try FastIPAArchive.archive(directory: input, to: zip, progressInterval: 25) { processed, _ in
            counts.append(processed)
        }
        XCTAssertEqual(counts, [25, 50, 51])
        XCTAssertThrowsError(try FastIPAArchive.extract(zipURL: zip, to: output, progressInterval: 25) { processed, _ in
            XCTAssertEqual(processed, 25)
            throw SigningEngineError.cancelled
        }) { XCTAssertEqual($0 as? SigningEngineError, .cancelled) }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: output.path).count, 25)
        XCTAssertThrowsError(try FastIPAArchive.archive(directory: input, to: zip) { processed, _ in
            XCTAssertEqual(processed, 1)
            throw CancellationError()
        }) { XCTAssertTrue($0 is CancellationError) }
    }

    func testAPFSCloneOrCopy() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaCloneTest-\(UUID().uuidString)")
        let src = root.appendingPathComponent("src", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let payload = Data("hello-apfs-cow".utf8)
        try payload.write(to: src.appendingPathComponent("a.bin"))
        try APFSFileOps.cloneOrCopy(from: src, to: dst)
        XCTAssertEqual(try Data(contentsOf: dst.appendingPathComponent("a.bin")), payload)
    }

    func testWWDRIntermediatePEMsAvailable() {
        let g3 = ZSignBridge.appleWWDRIntermediatePEM(generation: 3)
        XCTAssertNotNil(g3)
        XCTAssertTrue(g3?.contains("BEGIN CERTIFICATE") == true)
        XCTAssertNil(ZSignBridge.appleWWDRIntermediatePEM(generation: 99))
    }

    func makeSigningFixture(in root: URL) throws -> (p12URL: URL, certificate: Data, provision: Data) {
        // 1. Generate real 2-tier Test CA -> RSA-2048 leaf cert + PKCS#12 with CA chain via openssl
        let caConfigURL = root.appendingPathComponent("ca.cnf")
        let caConfig = """
        [req]
        distinguished_name = dn
        x509_extensions = v3_ca

        [dn]

        [v3_ca]
        basicConstraints = critical,CA:TRUE
        keyUsage = critical,keyCertSign,cRLSign
        subjectKeyIdentifier = hash
        """
        try Data(caConfig.utf8).write(to: caConfigURL)

        let caKeyURL = root.appendingPathComponent("caKey.pem")
        let caPEM = root.appendingPathComponent("ca.pem")
        let csrURL = root.appendingPathComponent("leaf.csr")
        let keyURL = root.appendingPathComponent("key.pem")
        let certPEM = root.appendingPathComponent("cert.pem")
        let certDER = root.appendingPathComponent("cert.der")
        let p12URL = root.appendingPathComponent("cert.p12")

        try runTool("/usr/bin/openssl", args: [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", caKeyURL.path,
            "-out", caPEM.path,
            "-days", "30",
            "-subj", "/CN=Signa Test CA/O=Signa/C=US",
            "-config", caConfigURL.path,
        ])
        try runTool("/usr/bin/openssl", args: [
            "req", "-newkey", "rsa:2048", "-nodes",
            "-keyout", keyURL.path,
            "-out", csrURL.path,
            "-subj", "/CN=Apple Distribution: Signa Test/OU=TESTTEAM99/O=Signa/C=US",
        ])
        try runTool("/usr/bin/openssl", args: [
            "x509", "-req",
            "-in", csrURL.path,
            "-CA", caPEM.path,
            "-CAkey", caKeyURL.path,
            "-CAcreateserial",
            "-out", certPEM.path,
            "-days", "30",
        ])
        try runTool("/usr/bin/openssl", args: ["x509", "-in", certPEM.path, "-outform", "DER", "-out", certDER.path])
        try runTool("/usr/bin/openssl", args: [
            "pkcs12", "-export",
            "-inkey", keyURL.path,
            "-in", certPEM.path,
            "-certfile", caPEM.path,
            "-out", p12URL.path,
            "-passout", "pass:testpass",
        ])

        let certDERData = try Data(contentsOf: certDER)

        // 2. Build real CMS .mobileprovision embedding that certificate
        let profPlist: [String: Any] = [
            "UUID": "e2e-full-001",
            "Name": "Signa E2E Explicit",
            "TeamIdentifier": ["TESTTEAM99"],
            "TeamName": "Signa E2E",
            "ExpirationDate": Date().addingTimeInterval(86400 * 180),
            "ProvisionedDevices": ["00000000-0000000000000000"],
            "DeveloperCertificates": [certDERData],
            "Entitlements": [
                "application-identifier": "TESTTEAM99.org.signa.signeddemo",
                "aps-environment": "production",
                "com.apple.security.application-groups": ["group.org.signa.signeddemo"],
            ],
        ]
        return (p12URL, certDERData, try wrapCMS(plist: profPlist))
    }

    func testEndToEndRealZSignPipelineAndIntegrityVerification() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaE2E-\(UUID().uuidString)")
        let appStage = root.appendingPathComponent("unsigned", isDirectory: true)
        let appDir = appStage.appendingPathComponent("Payload/Demo.app", isDirectory: true)
        let extDir = appDir.appendingPathComponent("PlugIns/DemoWidget.appex", isDirectory: true)
        let signedDir = root.appendingPathComponent("signed", isDirectory: true)
        try fm.createDirectory(at: extDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: signedDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let (p12URL, certDERData, provData) = try makeSigningFixture(in: root)
        let p12Data = try Data(contentsOf: p12URL)
        let certInfo = try X509CertificateParser.parse(der: certDERData)
        #if os(macOS) && compiler(>=6.0)
        if #available(macOS 15, *) {
            let inspected = try PKCS12Inspector.inspectWithChain(p12Data: p12Data, password: "testpass")
            XCTAssertEqual(inspected.leaf.sha256Fingerprint, certInfo.sha256Fingerprint)
            XCTAssertFalse(inspected.chain.contains { $0.sha256Fingerprint == inspected.leaf.sha256Fingerprint })
            XCTAssertNotNil(OCSPClient.findIssuer(for: inspected.leaf, in: inspected.chain))
        }
        #endif

        let profile = try MobileProvisionParser.parse(data: provData)

        // 3. Compile tiny real Mach-O executable via clang inside unsigned Demo.app
        let mainC = root.appendingPathComponent("main.c")
        try Data("int main(void) { return 0; }\n".utf8).write(to: mainC)
        let execURL = appDir.appendingPathComponent("Demo")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-Wl,-headerpad_max_install_names", "-o", execURL.path, mainC.path])
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        let infoPlist: [String: Any] = [
            "CFBundleDisplayName": "Demo",
            "CFBundleName": "Demo",
            "CFBundleExecutable": "Demo",
            "CFBundleIdentifier": "org.signa.unsigned",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
        ]
        try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
            .write(to: appDir.appendingPathComponent("Info.plist"))

        let extExecURL = extDir.appendingPathComponent("DemoWidget")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", extExecURL.path, mainC.path])
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extExecURL.path)

        let extInfo: [String: Any] = [
            "CFBundleDisplayName": "Demo Widget",
            "CFBundleExecutable": "DemoWidget",
            "CFBundleIdentifier": "org.signa.unsigned.widget",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
        ]
        try PropertyListSerialization.data(fromPropertyList: extInfo, format: .xml, options: 0)
            .write(to: extDir.appendingPathComponent("Info.plist"))
        // Keeping this extension must replace an existing profile with the selected wildcard.
        try provData.write(to: extDir.appendingPathComponent("embedded.mobileprovision"))

        let unsignedIPA = root.appendingPathComponent("Demo.ipa")
        try FastIPAArchive.archive(directory: appStage, to: unsignedIPA, compression: .store)

        // Wildcard profile for keepAll + removeAll E2E coverage
        let wildPlist: [String: Any] = [
            "UUID": "e2e-wild-002",
            "Name": "Signa E2E Wildcard",
            "TeamIdentifier": ["TESTTEAM99"],
            "TeamName": "Signa E2E",
            "ExpirationDate": Date().addingTimeInterval(86400 * 180),
            "ProvisionedDevices": ["00000000-0000000000000000"],
            "DeveloperCertificates": [certDERData],
            "Entitlements": [
                "application-identifier": "TESTTEAM99.*",
                "keychain-access-groups": ["TESTTEAM99.*"],
            ],
        ]
        let wildProvData = try wrapCMS(plist: wildPlist)
        let wildProfile = try MobileProvisionParser.parse(data: wildProvData)
        try assertCanInterruptNativeSigning(app: appDir, p12: p12URL, profile: wildProvData)

        // 4. Sign end-to-end with real SignaSigningEngine (MIT zsign + OpenSSL 3.6 + SignaFastZip + IntegrityVerifier)
        let keychain = InMemoryKeychainStore()
        try keychain.saveSecret(p12Data, account: "\(certInfo.sha256Fingerprint).p12")
        try keychain.saveSecret(Data("testpass".utf8), account: "\(certInfo.sha256Fingerprint).password")

        let engine = SignaSigningEngine(
            keychainStore: keychain,
            signedOutputDirectory: signedDir,
            deviceUDIDProvider: { "00000000-0000000000000000" },
            profileDataLoader: { _, prof in prof.uuid == wildProfile.uuid ? wildProvData : provData }
        )
        var identity = CertificateIdentity(
            commonName: certInfo.commonName,
            teamID: "TESTTEAM99",
            sha1Fingerprint: certInfo.sha1Fingerprint,
            sha256Fingerprint: certInfo.sha256Fingerprint,
            notBefore: certInfo.notBefore,
            notAfter: certInfo.notAfter,
            ocspResponderURLs: [],
            ocspStatus: .active,
            profiles: [profile, wildProfile],
            defaultProfileUUID: profile.uuid
        )
        let appItem = ImportedAppItem(
            displayName: "Demo",
            bundleIdentifier: "org.signa.unsigned",
            version: "1.0.0",
            fileSizeBytes: 1024,
            ipaURL: unsignedIPA
        )
        let req = SigningRequest(
            app: appItem,
            displayName: "Demo Signed",
            bundleIdentifier: "org.signa.signeddemo",
            version: "2.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll,
            compressionMode: .fastLocalOTA
        )

        final class PhaseCollector: @unchecked Sendable {
            private let lock = NSLock()
            var phases: [SigningPhase] = []
            func append(_ phase: SigningPhase) {
                lock.lock()
                phases.append(phase)
                lock.unlock()
            }
        }
        // Hold the actor inside synchronous work. cancel(jobID:) must not queue behind it.
        let cancelledID = UUID()
        let entered = expectation(description: "entered signing actor")
        let resume = DispatchSemaphore(value: 0)
        let interrupted = Task {
            try await engine.sign(req, jobID: cancelledID) { snapshot in
                guard snapshot.phase == .unpack, snapshot.fractionCompleted == 0.05 else {
                    return XCTFail("Unexpected progress after cancellation")
                }
                XCTAssertEqual(snapshot.jobID, cancelledID)
                entered.fulfill()
                XCTAssertEqual(resume.wait(timeout: .now() + 3), .success)
            }
        }
        await fulfillment(of: [entered], timeout: 2)
        await engine.cancel(jobID: cancelledID)
        resume.signal()
        do {
            _ = try await interrupted.value
            XCTFail("Sign should have stopped")
        } catch {
            XCTAssertEqual(error as? SigningEngineError, .cancelled)
        }
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: signedDir.path).isEmpty)

        let collector = PhaseCollector()
        let result = try await engine.sign(req) { snap in
            collector.append(snap.phase)
        }

        XCTAssertEqual(result.verificationReport?.isVerified, true)
        XCTAssertEqual(result.verificationReport?.passedCount, 7)
        let signedIPAURL = try XCTUnwrap(result.signedIPAURL)
        XCTAssertTrue(fm.fileExists(atPath: signedIPAURL.path))
        XCTAssertTrue(collector.phases.contains(.unpack))
        XCTAssertTrue(collector.phases.contains(.sign))
        XCTAssertTrue(collector.phases.contains(.verify))
        XCTAssertTrue(collector.phases.contains(.package))
        try await assertCancellationLeavesNoWorkOrNewOutput(engine: engine, request: req, signed: signedDir)

        // 5. Re-inspect final signed IPA via SignaCore.IPAInspector
        let inspected = try IPAInspector.inspect(ipaURL: signedIPAURL)
        XCTAssertEqual(inspected.displayName, "Demo Signed")
        XCTAssertEqual(inspected.bundleIdentifier, "org.signa.signeddemo")
        XCTAssertEqual(inspected.version, "2.0.0")
        XCTAssertTrue(inspected.extensions.isEmpty, "Extensions should be stripped cleanly under removeAll policy")

        // Rotate the storage generation without changing the identity used by verification.
        try keychain.deleteSecret(account: "\(identity.materialKey).p12")
        try keychain.deleteSecret(account: "\(identity.materialKey).password")
        identity.materialGeneration = UUID()
        try keychain.storeCertificateMaterial(fingerprint: identity.materialKey, p12: p12Data, password: "testpass") {}

        // 6. Scenario B: Wildcard profile + keepAll MUST retain & sign DemoWidget.appex with embedded profile
        let keepReq = SigningRequest(
            app: appItem,
            displayName: "Demo Wild Keep",
            bundleIdentifier: "org.signa.signeddemo",
            version: "2.1.0",
            identity: identity,
            profile: wildProfile,
            extensionPolicy: .keepAll,
            compressionMode: .fastLocalOTA
        )
        let keepResult = try await engine.sign(keepReq) { _ in }
        XCTAssertEqual(keepResult.verificationReport?.isVerified, true)
        XCTAssertEqual(keepResult.verificationReport?.passedCount, 7)
        let keepURL = try XCTUnwrap(keepResult.signedIPAURL)
        let keepInspected = try IPAInspector.inspect(ipaURL: keepURL)
        XCTAssertEqual(keepInspected.extensions.count, 1)
        XCTAssertEqual(keepInspected.extensions.first?.bundleIdentifier, "org.signa.signeddemo.widget")
        let keepExtract = root.appendingPathComponent("keep-extract", isDirectory: true)
        try FastIPAArchive.extract(zipURL: keepURL, to: keepExtract)
        let extProvURL = keepExtract.appendingPathComponent("Payload/Demo.app/PlugIns/DemoWidget.appex/embedded.mobileprovision")
        XCTAssertTrue(fm.fileExists(atPath: extProvURL.path))
        let extParsed = try MobileProvisionParser.parse(fileAt: extProvURL)
        XCTAssertEqual(extParsed.uuid, wildProfile.uuid)

        // 7. Scenario C: Wildcard profile + removeAll MUST strip extensions cleanly
        let wildRemoveReq = SigningRequest(
            app: appItem,
            displayName: "Demo Wild Strip",
            bundleIdentifier: "org.signa.signeddemo",
            version: "2.2.0",
            identity: identity,
            profile: wildProfile,
            extensionPolicy: .removeAll,
            compressionMode: .fastLocalOTA
        )
        let wildRemoveResult = try await engine.sign(wildRemoveReq) { _ in }
        XCTAssertEqual(wildRemoveResult.verificationReport?.isVerified, true)
        XCTAssertEqual(wildRemoveResult.verificationReport?.passedCount, 7)
        let wildRemoveInspected = try IPAInspector.inspect(ipaURL: try XCTUnwrap(wildRemoveResult.signedIPAURL))
        XCTAssertTrue(wildRemoveInspected.extensions.isEmpty)

        // 8. Scenario D: Explicit Full-Entitlement with DIFFERENT CFBundleIdentifier + Watch/*.app stripping
        let watchDir = appDir.appendingPathComponent("Watch/DemoWatch.app", isDirectory: true)
        try fm.createDirectory(at: watchDir, withIntermediateDirectories: true)
        let watchInfo: [String: Any] = [
            "CFBundleDisplayName": "Demo Watch",
            "CFBundleIdentifier": "org.signa.unsigned.watchkitapp",
        ]
        try PropertyListSerialization.data(fromPropertyList: watchInfo, format: .xml, options: 0)
            .write(to: watchDir.appendingPathComponent("Info.plist"))
        let watchUnsignedIPA = root.appendingPathComponent("DemoWithWatch.ipa")
        try FastIPAArchive.archive(directory: appStage, to: watchUnsignedIPA, compression: .store)

        let watchAppItem = ImportedAppItem(
            displayName: "Demo WatchTest",
            bundleIdentifier: "org.signa.unsigned",
            version: "1.0.0",
            fileSizeBytes: 1024,
            ipaURL: watchUnsignedIPA
        )
        let watchInspected = try IPAInspector.inspect(ipaURL: watchUnsignedIPA)
        XCTAssertTrue(watchInspected.extensions.contains { $0.kind == .watchApp })

        let explicitCustomReq = SigningRequest(
            app: watchAppItem,
            displayName: "Demo Custom Clone",
            bundleIdentifier: "io.custom.completelydifferent",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll,
            compressionMode: .fastLocalOTA
        )
        let explicitCustomRes = try await engine.sign(explicitCustomReq) { _ in }
        XCTAssertEqual(explicitCustomRes.verificationReport?.isVerified, true)
        XCTAssertEqual(explicitCustomRes.verificationReport?.passedCount, 7)
        let customSignedURL = try XCTUnwrap(explicitCustomRes.signedIPAURL)
        let customInspected = try IPAInspector.inspect(ipaURL: customSignedURL)
        XCTAssertEqual(customInspected.bundleIdentifier, "io.custom.completelydifferent")
        XCTAssertTrue(customInspected.extensions.isEmpty, "Both PlugIns/*.appex and Watch/*.app must be stripped")

        // 9. Scenario E: Real dylib inject -> inspectEmbeddedDylibs -> removeDylibLoadPaths -> re-verify
        let tweakC = root.appendingPathComponent("tweak.c")
        try Data("int signa_tweak_init(void) { return 42; }\n".utf8).write(to: tweakC)
        let tweakDylib = root.appendingPathComponent("CustomTweak.dylib")
        try runTool("/usr/bin/clang", args: [
            "-arch", "arm64", "-dynamiclib",
            "-install_name", "@executable_path/CustomTweak.dylib",
            "-o", tweakDylib.path,
            tweakC.path,
        ])
        let injectReq = SigningRequest(
            app: appItem,
            displayName: "Demo Injected",
            bundleIdentifier: "org.signa.signeddemo",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll,
            injectedDylibURLs: [tweakDylib],
            compressionMode: .fastLocalOTA
        )
        let injectRes = try await engine.sign(injectReq) { _ in }
        XCTAssertEqual(injectRes.verificationReport?.isVerified, true)
        let injectedIPAURL = try XCTUnwrap(injectRes.signedIPAURL)

        let foundDylibs = try IPAInspector.inspectEmbeddedDylibs(ipaURL: injectedIPAURL)
        XCTAssertTrue(foundDylibs.contains { $0.fileName == "CustomTweak.dylib" }, "Expected CustomTweak.dylib in \(foundDylibs)")
        let targetLoadPath = try XCTUnwrap(foundDylibs.first { $0.fileName == "CustomTweak.dylib" }?.loadPath)

        // Now re-sign the injected IPA marking CustomTweak.dylib for removal
        let injectedAppItem = ImportedAppItem(
            displayName: "Demo Injected",
            bundleIdentifier: "org.signa.signeddemo",
            version: "1.0.0",
            fileSizeBytes: 1024,
            ipaURL: injectedIPAURL
        )
        let stripReq = SigningRequest(
            app: injectedAppItem,
            displayName: "Demo Stripped",
            bundleIdentifier: "org.signa.signeddemo",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll,
            removedDylibLoadPaths: [targetLoadPath],
            compressionMode: .fastLocalOTA
        )
        let stripRes = try await engine.sign(stripReq) { _ in }
        XCTAssertEqual(stripRes.verificationReport?.isVerified, true)
        let strippedIPAURL = try XCTUnwrap(stripRes.signedIPAURL)
        let remainingDylibs = try IPAInspector.inspectEmbeddedDylibs(ipaURL: strippedIPAURL)
        XCTAssertFalse(remainingDylibs.contains { $0.fileName == "CustomTweak.dylib" }, "CustomTweak.dylib must be removed")

        // 10. Scenario F: Read-only 0555 embedded framework + unsigned main Mach-O (mirrors Signa-0.1.0.ipa Release build)
        let roStage = root.appendingPathComponent("ro-unsigned", isDirectory: true)
        let roAppDir = roStage.appendingPathComponent("Payload/RODemo.app", isDirectory: true)
        let roFrameworkDir = roAppDir.appendingPathComponent("Frameworks/ReadOnly.framework", isDirectory: true)
        try fm.createDirectory(at: roFrameworkDir, withIntermediateDirectories: true)

        let roExecURL = roAppDir.appendingPathComponent("RODemo")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", roExecURL.path, mainC.path])
        // Explicitly strip LC_CODE_SIGNATURE to match CODE_SIGNING_ALLOWED=NO Release arm64 binaries.
        _ = try? runTool("/usr/bin/codesign", args: ["--remove-signature", roExecURL.path])
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roExecURL.path)

        let roInfo: [String: Any] = [
            "CFBundleDisplayName": "RODemo",
            "CFBundleName": "RODemo",
            "CFBundleExecutable": "RODemo",
            "CFBundleIdentifier": "org.signa.rodemo",
            "CFBundleShortVersionString": "0.1.0",
            "CFBundleVersion": "1",
        ]
        try PropertyListSerialization.data(fromPropertyList: roInfo, format: .xml, options: 0)
            .write(to: roAppDir.appendingPathComponent("Info.plist"))

        let roFWBinURL = roFrameworkDir.appendingPathComponent("ReadOnly")
        try runTool("/usr/bin/clang", args: [
            "-arch", "arm64", "-dynamiclib",
            "-install_name", "@rpath/ReadOnly.framework/ReadOnly",
            "-o", roFWBinURL.path,
            tweakC.path,
        ])
        let roFWInfo: [String: Any] = [
            "CFBundleExecutable": "ReadOnly",
            "CFBundleIdentifier": "org.signa.readonlyfw",
            "CFBundleName": "ReadOnly",
            "CFBundlePackageType": "FMWK",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        ]
        try PropertyListSerialization.data(fromPropertyList: roFWInfo, format: .xml, options: 0)
            .write(to: roFrameworkDir.appendingPathComponent("Info.plist"))
        // Set exact 0555 read-only permissions matching OpenSSL.framework/OpenSSL.
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roFWBinURL.path)

        let roUnsignedIPA = root.appendingPathComponent("RODemo.ipa")
        try FastIPAArchive.archive(directory: roStage, to: roUnsignedIPA, compression: .store)

        let roAppItem = ImportedAppItem(
            displayName: "RODemo",
            bundleIdentifier: "org.signa.rodemo",
            version: "0.1.0",
            fileSizeBytes: 1024,
            ipaURL: roUnsignedIPA
        )
        let roReq = SigningRequest(
            app: roAppItem,
            displayName: "RODemo Signed",
            bundleIdentifier: "org.signa.rodemo",
            version: "0.1.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll,
            compressionMode: .fastLocalOTA
        )
        let roRes = try await engine.sign(roReq) { _ in }
        XCTAssertEqual(roRes.verificationReport?.isVerified, true)
        XCTAssertEqual(roRes.verificationReport?.passedCount, 7)
        let roSignedIPAURL = try XCTUnwrap(roRes.signedIPAURL)
        let roExtract = root.appendingPathComponent("ro-extract", isDirectory: true)
        try FastIPAArchive.extract(zipURL: roSignedIPAURL, to: roExtract)
        XCTAssertTrue(fm.fileExists(atPath: roExtract.appendingPathComponent("Payload/RODemo.app/RODemo").path))
        XCTAssertTrue(fm.fileExists(atPath: roExtract.appendingPathComponent("Payload/RODemo.app/Frameworks/ReadOnly.framework/ReadOnly").path))

        // 11. Scenario G: SigningOptions patching (all 6 ON vs factory defaults) + 7/7 post-sign verification
        let optsStage = root.appendingPathComponent("opts-unsigned", isDirectory: true)
        let optsAppDir = optsStage.appendingPathComponent("Payload/OptsDemo.app", isDirectory: true)
        try fm.createDirectory(at: optsAppDir, withIntermediateDirectories: true)

        let optsExecURL = optsAppDir.appendingPathComponent("OptsDemo")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", optsExecURL.path, mainC.path])
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: optsExecURL.path)

        let optsInfo: [String: Any] = [
            "CFBundleDisplayName": "OptsDemo",
            "CFBundleName": "OptsDemo",
            "CFBundleExecutable": "OptsDemo",
            "CFBundleIdentifier": "org.signa.optsdemo",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
            "UIDeviceFamily": [1],
            "CFBundleURLTypes": [
                ["CFBundleURLSchemes": ["optsdemo"]],
            ],
        ]
        try PropertyListSerialization.data(fromPropertyList: optsInfo, format: .xml, options: 0)
            .write(to: optsAppDir.appendingPathComponent("Info.plist"))

        let optsUnsignedIPA = root.appendingPathComponent("OptsDemo.ipa")
        try FastIPAArchive.archive(directory: optsStage, to: optsUnsignedIPA, compression: .store)

        let optsAppItem = ImportedAppItem(
            displayName: "OptsDemo",
            bundleIdentifier: "org.signa.optsdemo",
            version: "1.0.0",
            fileSizeBytes: 1024,
            ipaURL: optsUnsignedIPA
        )

        // G1: Factory defaults leave Info.plist untouched (URL schemes kept, new keys absent)
        let defaultOptsReq = SigningRequest(
            app: optsAppItem,
            displayName: "OptsDemo Default",
            bundleIdentifier: "org.signa.optsdemo",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll,
            compressionMode: .fastLocalOTA,
            signingOptions: .factoryDefaults
        )
        let defaultOptsRes = try await engine.sign(defaultOptsReq) { _ in }
        XCTAssertEqual(defaultOptsRes.verificationReport?.isVerified, true)
        XCTAssertEqual(defaultOptsRes.verificationReport?.passedCount, 7)
        let defaultExtract = root.appendingPathComponent("opts-default-extract", isDirectory: true)
        try FastIPAArchive.extract(zipURL: try XCTUnwrap(defaultOptsRes.signedIPAURL), to: defaultExtract)
        let defaultPlist = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: defaultExtract.appendingPathComponent("Payload/OptsDemo.app/Info.plist")),
                options: [],
                format: nil
            ) as? [String: Any]
        )
        XCTAssertNotNil(defaultPlist["CFBundleURLTypes"])
        XCTAssertNil(defaultPlist["UIFileSharingEnabled"])
        XCTAssertNil(defaultPlist["LSSupportsOpeningDocumentsInPlace"])
        XCTAssertNil(defaultPlist["CADisableMinimumFrameDurationOnPhone"])
        XCTAssertNil(defaultPlist["UIDesignRequiresCompatibility"])
        XCTAssertNil(defaultPlist["LSSupportsGameMode"])
        XCTAssertNil(defaultPlist["GCSupportsGameMode"])
        XCTAssertNil(defaultPlist["UIRequiresFullScreen"])
        XCTAssertEqual(defaultPlist["UIDeviceFamily"] as? [Int], [1])

        // G2: All 6 options enabled patch Info.plist and ensure Mach-O SDK >= 26.0.0
        let allOn = SigningOptions(
            enableFileSharing: true,
            removeURLSchemes: true,
            allowProMotion: true,
            enableGameMode: true,
            enableIPadFullscreen: true,
            enableLiquidGlass: true
        )
        let allOnReq = SigningRequest(
            app: optsAppItem,
            displayName: "OptsDemo AllOn",
            bundleIdentifier: "org.signa.optsdemo",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll,
            compressionMode: .fastLocalOTA,
            signingOptions: allOn
        )
        let allOnRes = try await engine.sign(allOnReq) { _ in }
        XCTAssertEqual(allOnRes.verificationReport?.isVerified, true)
        XCTAssertEqual(allOnRes.verificationReport?.passedCount, 7)
        let allOnExtract = root.appendingPathComponent("opts-allon-extract", isDirectory: true)
        try FastIPAArchive.extract(zipURL: try XCTUnwrap(allOnRes.signedIPAURL), to: allOnExtract)
        let allOnPlist = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: allOnExtract.appendingPathComponent("Payload/OptsDemo.app/Info.plist")),
                options: [],
                format: nil
            ) as? [String: Any]
        )
        XCTAssertEqual(allOnPlist["UIFileSharingEnabled"] as? Bool, true)
        XCTAssertEqual(allOnPlist["LSSupportsOpeningDocumentsInPlace"] as? Bool, true)
        XCTAssertNil(allOnPlist["CFBundleURLTypes"])
        XCTAssertEqual(allOnPlist["CADisableMinimumFrameDurationOnPhone"] as? Bool, true)
        XCTAssertEqual(allOnPlist["LSSupportsGameMode"] as? Bool, true)
        XCTAssertEqual(allOnPlist["GCSupportsGameMode"] as? Bool, true)
        XCTAssertEqual(allOnPlist["UIDeviceFamily"] as? [Int], [1, 2])
        XCTAssertEqual(allOnPlist["UIRequiresFullScreen"] as? Bool, true)
        XCTAssertEqual(allOnPlist["UIDesignRequiresCompatibility"] as? Bool, false)

        let signedExecData = try Data(contentsOf: allOnExtract.appendingPathComponent("Payload/OptsDemo.app/OptsDemo"))
        if let sdk = readLCBuildVersionSDK(fromThinMachO64: signedExecData) {
            XCTAssertGreaterThanOrEqual(sdk, SigningOptionsPatcher.sdkVersion26_0_0)
        }

        // 12. Scenario H: Pre-sign validation blocks encrypted main Mach-O & retained encrypted .appex
        func injectEncryptionInfo64(into machOURL: URL, cryptID: UInt32) throws {
            var data = try Data(contentsOf: machOURL)
            guard data.count >= 32 else { return }
            func readU32(_ i: Int) -> UInt32 {
                UInt32(data[i]) | (UInt32(data[i + 1]) << 8) | (UInt32(data[i + 2]) << 16) | (UInt32(data[i + 3]) << 24)
            }
            func writeU32(_ val: UInt32, at i: Int) {
                var le = val.littleEndian
                withUnsafeBytes(of: &le) { bytes in
                    for b in 0..<4 { data[i + b] = bytes[b] }
                }
            }
            let ncmds = readU32(16)
            let sizeofcmds = readU32(20)
            let insertAt = Int(32 + sizeofcmds)
            guard insertAt + 24 <= data.count else {
                XCTFail("No header padding space to insert LC_ENCRYPTION_INFO_64")
                return
            }
            writeU32(0x2C, at: insertAt)
            writeU32(24, at: insertAt + 4)
            writeU32(0x4000, at: insertAt + 8)
            writeU32(0x4000, at: insertAt + 12)
            writeU32(cryptID, at: insertAt + 16)
            writeU32(0, at: insertAt + 20)
            writeU32(ncmds + 1, at: 16)
            writeU32(sizeofcmds + 24, at: 20)
            try data.write(to: machOURL)
        }

        // H1: Encrypted main executable -> fails before .sign / .verify / .package
        let encStage = root.appendingPathComponent("enc-main", isDirectory: true)
        let encAppDir = encStage.appendingPathComponent("Payload/EncApp.app", isDirectory: true)
        try fm.createDirectory(at: encAppDir, withIntermediateDirectories: true)
        let encExecURL = encAppDir.appendingPathComponent("EncApp")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", encExecURL.path, mainC.path])
        try injectEncryptionInfo64(into: encExecURL, cryptID: 1)
        let encInfo: [String: Any] = [
            "CFBundleDisplayName": "EncApp",
            "CFBundleName": "EncApp",
            "CFBundleExecutable": "EncApp",
            "CFBundleIdentifier": "org.signa.encapp",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
        ]
        try PropertyListSerialization.data(fromPropertyList: encInfo, format: .xml, options: 0)
            .write(to: encAppDir.appendingPathComponent("Info.plist"))
        let encIPA = root.appendingPathComponent("EncApp.ipa")
        try FastIPAArchive.archive(directory: encStage, to: encIPA, compression: .store)
        let encItem = ImportedAppItem(
            displayName: "EncApp",
            bundleIdentifier: "org.signa.encapp",
            version: "1.0.0",
            fileSizeBytes: 1024,
            ipaURL: encIPA
        )
        let encReq = SigningRequest(
            app: encItem,
            displayName: "EncApp",
            bundleIdentifier: "org.signa.encapp",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll
        )
        final class PhaseRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [SigningPhase] = []
            func append(_ phase: SigningPhase) { lock.lock(); items.append(phase); lock.unlock() }
            func all() -> [SigningPhase] { lock.lock(); defer { lock.unlock() }; return items }
        }
        let recorder = PhaseRecorder()
        do {
            _ = try await engine.sign(encReq) { snap in recorder.append(snap.phase) }
            XCTFail("Expected preSignValidationFailed(.encryptedBinary)")
        } catch let error as SigningEngineError {
            XCTAssertEqual(error, .preSignValidationFailed(.encryptedBinary(binaryPaths: ["EncApp"])))
        }
        let seenPhases = recorder.all()
        XCTAssertFalse(seenPhases.contains(.sign))
        XCTAssertFalse(seenPhases.contains(.verify))
        XCTAssertFalse(seenPhases.contains(.package))

        // H2: Decrypted main + encrypted .appex -> .removeAll succeeds, .keepAll fails
        let encExtStage = root.appendingPathComponent("enc-ext", isDirectory: true)
        let encExtAppDir = encExtStage.appendingPathComponent("Payload/EncExtHost.app", isDirectory: true)
        let encExtPluginDir = encExtAppDir.appendingPathComponent("PlugIns/EncWidget.appex", isDirectory: true)
        try fm.createDirectory(at: encExtPluginDir, withIntermediateDirectories: true)
        let encExtMainURL = encExtAppDir.appendingPathComponent("EncExtHost")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", encExtMainURL.path, mainC.path])
        let encExtMainInfo: [String: Any] = [
            "CFBundleDisplayName": "EncExtHost",
            "CFBundleName": "EncExtHost",
            "CFBundleExecutable": "EncExtHost",
            "CFBundleIdentifier": "org.signa.encexthost",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
        ]
        try PropertyListSerialization.data(fromPropertyList: encExtMainInfo, format: .xml, options: 0)
            .write(to: encExtAppDir.appendingPathComponent("Info.plist"))
        let encWidgetExecURL = encExtPluginDir.appendingPathComponent("EncWidget")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", encWidgetExecURL.path, mainC.path])
        try injectEncryptionInfo64(into: encWidgetExecURL, cryptID: 1)
        let encWidgetInfo: [String: Any] = [
            "CFBundleDisplayName": "EncWidget",
            "CFBundleExecutable": "EncWidget",
            "CFBundleIdentifier": "org.signa.encexthost.widget",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
        ]
        try PropertyListSerialization.data(fromPropertyList: encWidgetInfo, format: .xml, options: 0)
            .write(to: encExtPluginDir.appendingPathComponent("Info.plist"))
        let encExtIPA = root.appendingPathComponent("EncExtHost.ipa")
        try FastIPAArchive.archive(directory: encExtStage, to: encExtIPA, compression: .store)
        let encExtItem = ImportedAppItem(
            displayName: "EncExtHost",
            bundleIdentifier: "org.signa.encexthost",
            version: "1.0.0",
            fileSizeBytes: 1024,
            ipaURL: encExtIPA
        )

        // Remove extensions -> succeeds cleanly
        let stripExtReq = SigningRequest(
            app: encExtItem,
            displayName: "EncExtHost Stripped",
            bundleIdentifier: "org.signa.encexthost",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll
        )
        let stripExtRes = try await engine.sign(stripExtReq) { _ in }
        XCTAssertEqual(stripExtRes.verificationReport?.isVerified, true)
        XCTAssertEqual(stripExtRes.verificationReport?.passedCount, 7)

        // Keep extensions -> blocked by pre-sign validator
        let keepExtReq = SigningRequest(
            app: encExtItem,
            displayName: "EncExtHost Kept",
            bundleIdentifier: "org.signa.encexthost",
            version: "1.0.0",
            identity: identity,
            profile: wildProfile,
            extensionPolicy: .keepAll
        )
        do {
            _ = try await engine.sign(keepExtReq) { _ in }
            XCTFail("Expected preSignValidationFailed for encrypted retained .appex")
        } catch let error as SigningEngineError {
            XCTAssertEqual(error, .preSignValidationFailed(.encryptedBinary(binaryPaths: ["PlugIns/EncWidget.appex/EncWidget"])))
        }
    }

    func testSigningOptionsPatcherMachOSDK26() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaSDK26Test-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func appendU32LE(_ val: UInt32, to data: inout Data) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendU32BE(_ val: UInt32, to data: inout Data) {
            var be = val.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }
        func makeThinMachO64(sdk: UInt32) -> Data {
            var d = Data()
            // mach_header_64 (32 bytes)
            appendU32LE(0xFEED_FACF, to: &d) // MH_MAGIC_64
            appendU32LE(0x0100_000C, to: &d) // CPU_TYPE_ARM64
            appendU32LE(0, to: &d)           // cpusubtype
            appendU32LE(2, to: &d)           // MH_EXECUTE
            appendU32LE(1, to: &d)           // ncmds
            appendU32LE(24, to: &d)          // sizeofcmds
            appendU32LE(0, to: &d)           // flags
            appendU32LE(0, to: &d)           // reserved
            // LC_BUILD_VERSION (24 bytes)
            appendU32LE(0x32, to: &d)        // LC_BUILD_VERSION
            appendU32LE(24, to: &d)          // cmdsize
            appendU32LE(2, to: &d)           // PLATFORM_IOS
            appendU32LE(0x0011_0000, to: &d) // minos 17.0
            appendU32LE(sdk, to: &d)         // sdk
            appendU32LE(0, to: &d)           // ntools
            return d
        }

        // 1. Thin Mach-O with SDK 18.0 -> patched to 26.0
        let oldURL = root.appendingPathComponent("thin-old")
        try makeThinMachO64(sdk: 0x0012_0000).write(to: oldURL)
        let patchedOld = try SigningOptionsPatcher.patchMachOForSDK26(at: oldURL)
        XCTAssertEqual(patchedOld, 1)
        XCTAssertEqual(readLCBuildVersionSDK(fromThinMachO64: try Data(contentsOf: oldURL)), SigningOptionsPatcher.sdkVersion26_0_0)

        // 2. Thin Mach-O with SDK 27.0 -> never downgraded
        let newerURL = root.appendingPathComponent("thin-new")
        try makeThinMachO64(sdk: 0x001B_0000).write(to: newerURL)
        let patchedNew = try SigningOptionsPatcher.patchMachOForSDK26(at: newerURL)
        XCTAssertEqual(patchedNew, 0)
        XCTAssertEqual(readLCBuildVersionSDK(fromThinMachO64: try Data(contentsOf: newerURL)), 0x001B_0000)

        // 3. Fat Mach-O with two slices (SDK 18.0 + SDK 27.0) -> only slice 0 upgraded
        let slice0 = makeThinMachO64(sdk: 0x0012_0000)
        let slice1 = makeThinMachO64(sdk: 0x001B_0000)
        let slice0Offset: UInt32 = 64
        let slice1Offset: UInt32 = 128
        var fat = Data()
        appendU32BE(0xCAFE_BABE, to: &fat) // FAT_MAGIC
        appendU32BE(2, to: &fat)           // nfat_arch
        // fat_arch 0 (20 bytes)
        appendU32BE(0x0100_000C, to: &fat)
        appendU32BE(0, to: &fat)
        appendU32BE(slice0Offset, to: &fat)
        appendU32BE(UInt32(slice0.count), to: &fat)
        appendU32BE(0, to: &fat)
        // fat_arch 1 (20 bytes)
        appendU32BE(0x0100_000C, to: &fat)
        appendU32BE(2, to: &fat)
        appendU32BE(slice1Offset, to: &fat)
        appendU32BE(UInt32(slice1.count), to: &fat)
        appendU32BE(0, to: &fat)
        fat.append(Data(count: Int(slice0Offset) - fat.count))
        fat.append(slice0)
        fat.append(Data(count: Int(slice1Offset) - fat.count))
        fat.append(slice1)

        let fatURL = root.appendingPathComponent("fat-bin")
        try fat.write(to: fatURL)
        let patchedFat = try SigningOptionsPatcher.patchMachOForSDK26(at: fatURL)
        XCTAssertEqual(patchedFat, 1)
        let afterFat = try Data(contentsOf: fatURL)
        XCTAssertEqual(
            readLCBuildVersionSDK(fromThinMachO64: afterFat.subdata(in: Int(slice0Offset)..<Int(slice0Offset) + slice0.count)),
            SigningOptionsPatcher.sdkVersion26_0_0
        )
        XCTAssertEqual(
            readLCBuildVersionSDK(fromThinMachO64: afterFat.subdata(in: Int(slice1Offset)..<Int(slice1Offset) + slice1.count)),
            0x001B_0000
        )
    }

    private func readLCBuildVersionSDK(fromThinMachO64 data: Data) -> UInt32? {
        let bytes = Array(data)
        guard bytes.count >= 32 else { return nil }
        func u32(_ i: Int) -> UInt32 {
            UInt32(bytes[i]) | (UInt32(bytes[i + 1]) << 8) | (UInt32(bytes[i + 2]) << 16) | (UInt32(bytes[i + 3]) << 24)
        }
        guard u32(0) == 0xFEED_FACF else { return nil }
        let ncmds = Int(u32(16))
        var cursor = 32
        for _ in 0..<ncmds {
            guard cursor + 8 <= bytes.count else { break }
            let cmd = u32(cursor)
            let cmdsize = Int(u32(cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= bytes.count else { break }
            if cmd == 0x32 && cmdsize >= 24 {
                return u32(cursor + 16)
            }
            cursor += cmdsize
        }
        return nil
    }
}
