import Foundation
import SignaCore
import XCTest
@testable import SignaEngine

extension SignaEngineTests {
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

    func wrapCMS(plist: [String: Any]) throws -> Data {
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

    func testWWDRIntermediatePEMsAvailable() {
        let g3 = ZSignBridge.appleWWDRIntermediatePEM(generation: 3)
        XCTAssertNotNil(g3)
        XCTAssertTrue(g3?.contains("BEGIN CERTIFICATE") == true)
        XCTAssertNil(ZSignBridge.appleWWDRIntermediatePEM(generation: 99))
    }
}
