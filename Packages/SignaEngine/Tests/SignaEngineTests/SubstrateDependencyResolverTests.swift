import Foundation
import SignaCore
import XCTest
@testable import SignaEngine

extension SignaEngineTests {
    func testSubstratePathClassificationCoversRootfulRootlessAndRelativePaths() {
        let matching = [
            "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            "/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            "@rpath/CydiaSubstrate.framework/CydiaSubstrate",
            "/usr/lib/libsubstrate.dylib",
            "/var/jb/usr/lib/libsubstrate.dylib",
            "@loader_path/libsubstrate.dylib",
            "/var/jb/usr/lib/libellekit.dylib",
            "@rpath/ElleKit.framework/ElleKit",
            "/usr/lib/libsubstitute.dylib",
            "/var/jb/usr/lib/libhooker.dylib",
            "@executable_path/Frameworks/libSignaSubstrate.dylib",
            "@loader_path/libSignaSubstrate.dylib",
        ]
        for path in matching {
            XCTAssertTrue(SubstrateDependencyResolver.isSubstrateDependencyPath(path), path)
        }

        let nonMatching = [
            "/System/Library/Frameworks/UIKit.framework/UIKit",
            "/System/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            "/usr/lib/libSystem.B.dylib",
            "/usr/lib/libobjc.A.dylib",
            "@rpath/MyCustomKit.framework/MyCustomKit",
            "/tmp/custom/libsubstrate.dylib",
        ]
        for path in nonMatching {
            XCTAssertFalse(SubstrateDependencyResolver.isSubstrateDependencyPath(path), path)
        }
    }

    func testSubstrateResolverCopiesShimRewritesAllAliasesAndPreservesOriginalDylib() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaSubstrateTest-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Demo.app", isDirectory: true)
        let workDir = root.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let shimURL = try buildArm64Dylib(
            in: root,
            name: "libSignaSubstrate.dylib",
            installName: "@executable_path/Frameworks/libSignaSubstrate.dylib"
        )
        let selfContained = try buildArm64Dylib(in: root, name: "Clean.dylib", installName: "@executable_path/Clean.dylib")

        // Self-contained plugin must not touch Frameworks/.
        let unchanged = try SubstrateDependencyResolver.prepareInjectedDylibs(
            [selfContained],
            forAppBundleAt: app,
            workDir: workDir,
            substrateShimProvider: { shimURL }
        )
        XCTAssertEqual(unchanged, [selfContained])
        XCTAssertFalse(fm.fileExists(atPath: app.appendingPathComponent("Frameworks/libSignaSubstrate.dylib").path))

        // Build a dylib referencing multiple Substrate/ElleKit paths (including short /usr/lib/libsubstrate.dylib).
        let aliases = [
            "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            "/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            "@rpath/CydiaSubstrate.framework/CydiaSubstrate",
            "/usr/lib/libsubstrate.dylib",
            "/var/jb/usr/lib/libellekit.dylib",
        ]
        let plugin = try buildDependentDylib(in: root, name: "Tweak.dylib", depPaths: aliases)
        let originalBytes = try Data(contentsOf: plugin)

        let resolved = try SubstrateDependencyResolver.prepareInjectedDylibs(
            [plugin],
            forAppBundleAt: app,
            workDir: workDir,
            substrateShimProvider: { shimURL }
        )
        XCTAssertEqual(resolved.count, 1)
        XCTAssertNotEqual(resolved[0], plugin)
        // Original user file must stay byte-for-byte untouched.
        XCTAssertEqual(try Data(contentsOf: plugin), originalBytes)
        // Bundled shim must be copied into App.app/Frameworks/.
        XCTAssertTrue(fm.fileExists(atPath: app.appendingPathComponent("Frameworks/libSignaSubstrate.dylib").path))

        let deps = try MachODylibDependencyRewriter.listDependencies(at: resolved[0])
        XCTAssertTrue(deps.contains("@loader_path/libSignaSubstrate.dylib"))
        for alias in aliases {
            XCTAssertFalse(deps.contains(alias), "Alias \(alias) should have been rewritten")
        }
    }

    func testSubstrateResolverReusesExistingAppRuntimeAndRejectsSymlinkFrameworks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaSubstrateReuse-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Demo.app", isDirectory: true)
        let frameworks = app.appendingPathComponent("Frameworks", isDirectory: true)
        let existingFW = frameworks.appendingPathComponent("CydiaSubstrate.framework", isDirectory: true)
        let workDir = root.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: existingFW, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let existingExec = existingFW.appendingPathComponent("CydiaSubstrate")
        try Data("existing".utf8).write(to: existingExec)
        let plugin = try buildDependentDylib(
            in: root,
            name: "Hook.dylib",
            depPaths: ["/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"]
        )

        var shimInvoked = false
        let resolved = try SubstrateDependencyResolver.prepareInjectedDylibs(
            [plugin],
            forAppBundleAt: app,
            workDir: workDir,
            substrateShimProvider: {
                shimInvoked = true
                return nil
            }
        )
        XCTAssertFalse(shimInvoked)
        XCTAssertFalse(fm.fileExists(atPath: frameworks.appendingPathComponent("libSignaSubstrate.dylib").path))
        let deps = try MachODylibDependencyRewriter.listDependencies(at: resolved[0])
        XCTAssertTrue(deps.contains("@loader_path/CydiaSubstrate.framework/CydiaSubstrate"))

        // Symlink Frameworks directory must be rejected safely.
        let evilApp = root.appendingPathComponent("Evil.app", isDirectory: true)
        try fm.createDirectory(at: evilApp, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: evilApp.appendingPathComponent("Frameworks"), withDestinationURL: frameworks)
        XCTAssertThrowsError(try SubstrateDependencyResolver.prepareInjectedDylibs(
            [plugin],
            forAppBundleAt: evilApp,
            workDir: workDir,
            substrateShimProvider: { nil }
        ))
    }

    func testSigningEngineAutomaticallyBundlesAndRewritesSubstrateShimEndToEnd() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaSubstrateE2E-\(UUID().uuidString)")
        let stage = root.appendingPathComponent("input")
        let app = stage.appendingPathComponent("Payload/Demo.app", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let material = try makeSigningFixture(in: root)
        let certificate = try X509CertificateParser.parse(der: material.certificate)
        let profile = try MobileProvisionParser.parse(data: material.provision)
        let device = try XCTUnwrap(profile.provisionedDevices.first)
        let identity = CertificateIdentity(
            commonName: certificate.commonName,
            teamID: try XCTUnwrap(profile.primaryTeamID),
            sha1Fingerprint: certificate.sha1Fingerprint,
            sha256Fingerprint: certificate.sha256Fingerprint,
            notBefore: certificate.notBefore,
            notAfter: certificate.notAfter,
            ocspResponderURLs: [],
            ocspStatus: .active,
            profiles: [profile],
            defaultProfileUUID: profile.uuid
        )
        let keys = InMemoryKeychainStore()
        try keys.storeCertificateMaterial(
            fingerprint: identity.materialKey, p12: Data(contentsOf: material.p12URL), password: "testpass"
        ) {}

        let shimURL = try buildArm64Dylib(
            in: root,
            name: "libSignaSubstrate.dylib",
            installName: "@executable_path/Frameworks/libSignaSubstrate.dylib"
        )
        let plugin = try buildDependentDylib(
            in: root,
            name: "DemoTweak.dylib",
            depPaths: ["/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"]
        )
        let originalPluginBytes = try Data(contentsOf: plugin)

        let mainC = root.appendingPathComponent("main.c")
        try Data("int main(void) { return 0; }\n".utf8).write(to: mainC)
        try runTool("/usr/bin/clang", args: [
            "-arch", "arm64", "-Wl,-headerpad,0x200",
            "-o", app.appendingPathComponent("Demo").path, mainC.path,
        ])
        let info: [String: Any] = [
            "CFBundleName": "Demo",
            "CFBundleExecutable": "Demo",
            "CFBundleIdentifier": "org.example.demo",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))

        let ipa = root.appendingPathComponent("Demo.ipa")
        try FastIPAArchive.archive(directory: stage, to: ipa)
        let item = ImportedAppItem(
            displayName: "Demo",
            bundleIdentifier: "org.example.demo",
            version: "1.0",
            fileSizeBytes: Int64(try Data(contentsOf: ipa).count),
            ipaURL: ipa
        )

        let engine = SignaSigningEngine(
            keychainStore: keys,
            signedOutputDirectory: root.appendingPathComponent("signed"),
            deviceUDIDProvider: { device },
            profileDataLoader: { _, _ in material.provision },
            substrateShimProvider: { shimURL }
        )
        let request = SigningRequest(
            app: item,
            displayName: "Demo",
            bundleIdentifier: profile.bundleIdentifierPattern,
            version: "1.0",
            identity: identity,
            profile: profile,
            injectedDylibURLs: [plugin]
        )

        let result = try await engine.sign(request) { _ in }
        XCTAssertEqual(result.verificationReport?.isVerified, true)
        XCTAssertEqual(try Data(contentsOf: plugin), originalPluginBytes)

        let out = root.appendingPathComponent("out")
        try FastIPAArchive.extract(zipURL: XCTUnwrap(result.signedIPAURL), to: out)
        let signedApp = out.appendingPathComponent("Payload/Demo.app")
        XCTAssertTrue(fm.fileExists(atPath: signedApp.appendingPathComponent("Frameworks/libSignaSubstrate.dylib").path))
        XCTAssertTrue(fm.fileExists(atPath: signedApp.appendingPathComponent("Frameworks/DemoTweak.dylib").path))
        XCTAssertFalse(fm.fileExists(atPath: signedApp.appendingPathComponent("DemoTweak.dylib").path))
        let signedPluginDeps = try MachODylibDependencyRewriter.listDependencies(
            at: signedApp.appendingPathComponent("Frameworks/DemoTweak.dylib")
        )
        XCTAssertTrue(signedPluginDeps.contains("@loader_path/libSignaSubstrate.dylib"))
        XCTAssertFalse(signedPluginDeps.contains("/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"))
        let mainDeps = try MachODylibDependencyRewriter.listDependencies(at: signedApp.appendingPathComponent("Demo"))
        XCTAssertTrue(mainDeps.contains("@executable_path/Frameworks/DemoTweak.dylib"))
    }

    private func buildArm64Dylib(in root: URL, name: String, installName: String) throws -> URL {
        let src = root.appendingPathComponent("\(name).c")
        let out = root.appendingPathComponent(name)
        try Data("void signa_dummy_export(void) {}\n".utf8).write(to: src)
        try runTool("/usr/bin/clang", args: [
            "-arch", "arm64", "-dynamiclib",
            "-install_name", installName,
            "-o", out.path, src.path,
        ])
        return out
    }

    private func buildDependentDylib(in root: URL, name: String, depPaths: [String]) throws -> URL {
        var linkerArgs: [String] = []
        let subRoot = root.appendingPathComponent("stub_deps")
        try FileManager.default.createDirectory(at: subRoot, withIntermediateDirectories: true)
        for (idx, depPath) in depPaths.enumerated() {
            let stub = subRoot.appendingPathComponent("stub_\(idx).dylib")
            try Data("void ms_stub_sym_\(idx)(void) {}\n".utf8).write(to: root.appendingPathComponent("stub_\(idx).c"))
            try runTool("/usr/bin/clang", args: [
                "-arch", "arm64", "-dynamiclib",
                "-install_name", depPath,
                "-o", stub.path, root.appendingPathComponent("stub_\(idx).c").path,
            ])
            linkerArgs.append(stub.path)
        }

        let callerSource = root.appendingPathComponent("\(name).c")
        var body = ""
        for idx in depPaths.indices {
            body += "extern void ms_stub_sym_\(idx)(void);\n"
        }
        body += "void call_all(void) {\n"
        for idx in depPaths.indices {
            body += "    ms_stub_sym_\(idx)();\n"
        }
        body += "}\n"
        try Data(body.utf8).write(to: callerSource)

        let out = root.appendingPathComponent(name)
        try runTool("/usr/bin/clang", args: [
            "-arch", "arm64", "-dynamiclib",
            "-install_name", "@executable_path/\(name)",
            "-headerpad_max_install_names",
            "-o", out.path, callerSource.path,
        ] + linkerArgs)
        return out
    }
}
