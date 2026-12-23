import CryptoKit
import Foundation
import SignaCore
import XCTest
@testable import SignaEngine

final class SignaEngineTests: XCTestCase {
    private func runTool(_ path: String, args: [String], cwd: URL? = nil) throws {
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

        let p12Data = try Data(contentsOf: p12URL)
        let certDERData = try Data(contentsOf: certDER)
        let certInfo = try X509CertificateParser.parse(der: certDERData)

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
        let provData = try wrapCMS(plist: profPlist)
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
        let identity = CertificateIdentity(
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

        // 5. Re-inspect final signed IPA via SignaCore.IPAInspector
        let inspected = try IPAInspector.inspect(ipaURL: signedIPAURL)
        XCTAssertEqual(inspected.displayName, "Demo Signed")
        XCTAssertEqual(inspected.bundleIdentifier, "org.signa.signeddemo")
        XCTAssertEqual(inspected.version, "2.0.0")
        XCTAssertTrue(inspected.extensions.isEmpty, "Extensions should be stripped cleanly under removeAll policy")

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
    }
}
