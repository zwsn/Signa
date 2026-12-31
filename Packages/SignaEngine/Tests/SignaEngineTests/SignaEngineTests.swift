import CryptoKit
import Foundation
import os
import SignaCore
import XCTest
@testable import SignaEngine

final class SignaEngineTests: XCTestCase {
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

        func assertSigningProgress(_ events: [SigningJobSnapshot], nested: Bool) throws {
            let verify = try XCTUnwrap(events.firstIndex { $0.phase == .verify })
            XCTAssertEqual(events[verify].fractionCompleted, 0.74)
            XCTAssertFalse(events[verify...].contains { $0.phase == .sign })
            let steps = events[..<verify].filter { $0.phase == .sign }
            XCTAssertTrue(steps.allSatisfy { $0.canCancel && $0.jobID == events[verify].jobID })
            let values = steps.map(\.fractionCompleted)
            XCTAssertEqual(values.first, 0.48)
            XCTAssertEqual(values.last, 0.73)
            XCTAssertTrue(zip(values, values.dropFirst()).allSatisfy { $0 < $1 })
            let fractions = values.map { ($0 - 0.48) / 0.25 }
            XCTAssertEqual(try XCTUnwrap(fractions.dropFirst().first), 0.05, accuracy: 1e-9)
            let resourcesEnd = nested ? 0.90 : 0.85
            XCTAssertEqual(try XCTUnwrap(fractions.dropLast().last), resourcesEnd, accuracy: 1e-9)
            // The stripped fixture hashes Info.plist and the profile; the retained
            // fixture signs the widget binary and bundle before hashing main resources.
            if nested {
                XCTAssertTrue(fractions.contains { abs($0 - 0.30) < 1e-9 })
                XCTAssertTrue(fractions.contains { abs($0 - 0.55) < 1e-9 })
                XCTAssertTrue(fractions.contains { $0 > 0.56 && $0 < 0.89 })
            } else {
                XCTAssertTrue(fractions.contains { abs($0 - 0.45) < 1e-9 })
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

        let collector = OSAllocatedUnfairLock(initialState: [SigningJobSnapshot]())
        let result = try await engine.sign(req) { snap in
            collector.withLock { $0.append(snap) }
        }

        XCTAssertEqual(result.verificationReport?.isVerified, true)
        XCTAssertEqual(result.verificationReport?.passedCount, 7)
        let signedIPAURL = try XCTUnwrap(result.signedIPAURL)
        XCTAssertTrue(fm.fileExists(atPath: signedIPAURL.path))
        let events = collector.withLock { $0 }
        XCTAssertTrue(events.contains { $0.phase == .unpack })
        XCTAssertTrue(events.contains { $0.phase == .package })
        try assertSigningProgress(events, nested: false)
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
        let keepCollector = OSAllocatedUnfairLock(initialState: [SigningJobSnapshot]())
        let keepResult = try await engine.sign(keepReq) { snap in
            keepCollector.withLock { $0.append(snap) }
        }
        try assertSigningProgress(keepCollector.withLock { $0 }, nested: true)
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
        XCTAssertEqual(targetLoadPath, "@executable_path/Frameworks/CustomTweak.dylib")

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
        let strippedOut = root.appendingPathComponent("stripped-out", isDirectory: true)
        try FastIPAArchive.extract(zipURL: strippedIPAURL, to: strippedOut)
        XCTAssertFalse(fm.fileExists(atPath: strippedOut.appendingPathComponent("Payload/Demo.app/Frameworks/CustomTweak.dylib").path))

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

        try await assertSigningOptionsAndPreflight(
            fm: fm, root: root, mainC: mainC, engine: engine,
            identity: identity, profile: profile, wildProfile: wildProfile
        )
    }
}
