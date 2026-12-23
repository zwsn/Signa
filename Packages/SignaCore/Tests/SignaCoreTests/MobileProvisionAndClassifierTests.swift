import CryptoKit
import Foundation
import XCTest
@testable import SignaCore

enum TestFixtures {
    static func wrapCMS(plist: [String: Any], constructedOctetString: Bool = false) throws -> Data {
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let eContentBytes: Data
        if constructedOctetString {
            let mid = xml.count / 2
            let part1 = DERParser.encodeOctetString(xml.subdata(in: 0..<mid))
            let part2 = DERParser.encodeOctetString(xml.subdata(in: mid..<xml.count))
            eContentBytes = DERParser.encodeTLV(tag: 0x24, content: part1 + part2)
        } else {
            eContentBytes = DERParser.encodeOctetString(xml)
        }

        let encapContentInfo = DERParser.encodeSequence([
            DERParser.encodeOID("1.2.840.113549.1.7.1"), // id-data
            DERParser.encodeExplicitContext(tagNumber: 0, content: eContentBytes),
        ])
        let signedData = DERParser.encodeSequence([
            DERParser.encodeInteger(Data([0x01])),
            DERParser.encodeTLV(tag: 0x31, content: Data()),
            encapContentInfo,
        ])
        return DERParser.encodeSequence([
            DERParser.encodeOID(CMSUnwrapper.signedDataOID),
            DERParser.encodeExplicitContext(tagNumber: 0, content: signedData),
        ])
    }

    static func makeSyntheticCertDER(
        serial: [UInt8] = [0x01, 0x23, 0x45],
        commonName: String = "Apple Distribution: North Studio",
        teamID: String? = "DEMO7K2Q9X",
        issuerCN: String = "Apple WWDR CA",
        ocspURL: String? = "http://ocsp.apple.com/ocsp03-wwdrg304",
        keyBytes: [UInt8] = [0x04, 0xAA, 0xBB, 0xCC]
    ) -> Data {
        let algNull = DERParser.encodeSequence([
            DERParser.encodeOID("1.2.840.113549.1.1.11"),
            DERParser.encodeNull(),
        ])
        let issuer = DERParser.encodeSequence([
            DERParser.encodeTLV(tag: 0x31, content: DERParser.encodeSequence([
                DERParser.encodeOID("2.5.4.3"),
                DERParser.encodeTLV(tag: 0x0C, content: Data(issuerCN.utf8)),
            ])),
        ])
        let validity = DERParser.encodeSequence([
            DERParser.encodeTLV(tag: 0x17, content: Data("260101000000Z".utf8)),
            DERParser.encodeTLV(tag: 0x17, content: Data("271231235959Z".utf8)),
        ])
        var subjectRDNs: [Data] = [
            DERParser.encodeTLV(tag: 0x31, content: DERParser.encodeSequence([
                DERParser.encodeOID("2.5.4.3"),
                DERParser.encodeTLV(tag: 0x0C, content: Data(commonName.utf8)),
            ])),
        ]
        if let teamID {
            subjectRDNs.append(
                DERParser.encodeTLV(tag: 0x31, content: DERParser.encodeSequence([
                    DERParser.encodeOID("2.5.4.11"),
                    DERParser.encodeTLV(tag: 0x0C, content: Data(teamID.utf8)),
                ]))
            )
        }
        let subject = DERParser.encodeSequence(subjectRDNs)
        let bitStringContent = Data([0x00]) + Data(keyBytes)
        let spki = DERParser.encodeSequence([
            algNull,
            DERParser.encodeTLV(tag: 0x03, content: bitStringContent),
        ])

        var tbsElements: [Data] = [
            DERParser.encodeExplicitContext(tagNumber: 0, content: DERParser.encodeInteger(Data([0x02]))),
            DERParser.encodeInteger(Data(serial)),
            algNull,
            issuer,
            validity,
            subject,
            spki,
        ]
        if let ocspURL {
            let accessDesc = DERParser.encodeSequence([
                DERParser.encodeOID("1.3.6.1.5.5.7.48.1"), // id-ad-ocsp
                DERParser.encodeTLV(tag: 0x86, content: Data(ocspURL.utf8)),
            ])
            let aiaExt = DERParser.encodeSequence([
                DERParser.encodeOID("1.3.6.1.5.5.7.1.1"),
                DERParser.encodeOctetString(DERParser.encodeSequence([accessDesc])),
            ])
            let extSeq = DERParser.encodeSequence([aiaExt])
            tbsElements.append(DERParser.encodeExplicitContext(tagNumber: 3, content: extSeq))
        }

        let tbs = DERParser.encodeSequence(tbsElements)
        return DERParser.encodeSequence([
            tbs,
            algNull,
            DERParser.encodeTLV(tag: 0x03, content: Data([0x00, 0xDE, 0xAD])),
        ])
    }

    static func makeProfilePlist(
        uuid: String = "11111111-2222-3333-4444-555555555555",
        name: String = "North Explicit",
        teamID: String = "DEMO7K2Q9X",
        appID: String = "DEMO7K2Q9X.app.demo.ridge",
        expirationDate: Date = Date().addingTimeInterval(86400 * 180),
        devices: [String] = ["00000000-A1B2C3D4E5F60708"],
        allDevices: Bool = false,
        certs: [Data] = [],
        entitlements: [String: Any]
    ) -> [String: Any] {
        var ents = entitlements
        ents["application-identifier"] = appID
        var dict: [String: Any] = [
            "UUID": uuid,
            "Name": name,
            "TeamIdentifier": [teamID],
            "TeamName": "North Studio",
            "ExpirationDate": expirationDate,
            "Entitlements": ents,
            "DeveloperCertificates": certs,
        ]
        if allDevices {
            dict["ProvisionsAllDevices"] = true
        } else {
            dict["ProvisionedDevices"] = devices
        }
        return dict
    }
}

final class MobileProvisionAndClassifierTests: XCTestCase {
    func testParsesExplicitFullAndWildcardProfilesIncludingConstructedCMS() throws {
        let certDER = TestFixtures.makeSyntheticCertDER()
        let certSHA256 = HexEncoding.lowercaseHex(SHA256.hash(data: certDER))

        let fullPlist = TestFixtures.makeProfilePlist(
            uuid: "aaaa-full",
            name: "Full Profile",
            appID: "DEMO7K2Q9X.app.demo.ridge",
            certs: [certDER],
            entitlements: [
                "com.apple.security.application-groups": ["group.app.demo.ridge"],
                "aps-environment": "production",
                "com.apple.developer.kernel.increased-memory-limit": true,
                "com.apple.developer.networking.networkextension": ["packet-tunnel-provider"],
                "com.apple.developer.ubiquity-kvstore-identifier": "DEMO7K2Q9X.app.demo.ridge",
                "keychain-access-groups": ["DEMO7K2Q9X.*"],
            ]
        )
        let wildPlist = TestFixtures.makeProfilePlist(
            uuid: "bbbb-wild",
            name: "Wildcard Profile",
            appID: "DEMO7K2Q9X.*",
            certs: [certDER],
            entitlements: [
                "keychain-access-groups": ["DEMO7K2Q9X.*"],
            ]
        )

        let fullCMS = try TestFixtures.wrapCMS(plist: fullPlist, constructedOctetString: false)
        let wildCMS = try TestFixtures.wrapCMS(plist: wildPlist, constructedOctetString: true)

        let full = try MobileProvisionParser.parse(data: fullCMS)
        let wild = try MobileProvisionParser.parse(data: wildCMS)

        XCTAssertEqual(full.bundleIdentifierPattern, "app.demo.ridge")
        XCTAssertFalse(full.isWildcard)
        XCTAssertTrue(full.matches(bundleIdentifier: "app.demo.ridge"))
        XCTAssertFalse(full.matches(bundleIdentifier: "app.demo.other"))
        XCTAssertTrue(full.authorizes(deviceUDID: "00000000-a1b2c3d4e5f60708"))
        XCTAssertFalse(full.authorizes(deviceUDID: "FFFFFFFF-0000000000000000"))
        XCTAssertTrue(full.matchesCertificate(sha1: nil, sha256: certSHA256))

        XCTAssertEqual(wild.bundleIdentifierPattern, "*")
        XCTAssertTrue(wild.isWildcard)
        XCTAssertTrue(wild.matches(bundleIdentifier: "app.demo.ridge.widget"))

        let fullClass = ProfileClassifier.classify(full)
        let wildClass = ProfileClassifier.classify(wild)
        XCTAssertEqual(fullClass.kind, .fullEntitlement)
        XCTAssertFalse(fullClass.supportsEmbeddedExtensions)
        XCTAssertEqual(wildClass.kind, .wildcard)
        XCTAssertTrue(wildClass.supportsEmbeddedExtensions)

        let delta = ProfileClassifier.compare(explicit: full, wildcard: wild)
        XCTAssertEqual(
            Set(delta.lostWhenSwitchingToWildcard),
            [.appGroups, .pushNotifications, .increasedMemoryLimit, .vpnNetworkExtensions, .iCloud]
        )
        XCTAssertEqual(delta.retainedInWildcard, [.keychainSharing])
    }

    func testParsesX509CertificateFieldsAndOCSPURL() throws {
        let certDER = TestFixtures.makeSyntheticCertDER(
            serial: [0x0A, 0x0B, 0x0C],
            commonName: "Apple Distribution: Signa Lab",
            teamID: "TEAM123456",
            ocspURL: "http://ocsp.example.com/responder"
        )
        let info = try X509CertificateParser.parse(der: certDER)
        XCTAssertEqual(info.commonName, "Apple Distribution: Signa Lab")
        XCTAssertEqual(info.teamID, "TEAM123456")
        XCTAssertEqual(info.serialNumber, Data([0x0A, 0x0B, 0x0C]))
        XCTAssertEqual(info.ocspResponderURLs, [URL(string: "http://ocsp.example.com/responder")!])
        XCTAssertEqual(info.sha1Fingerprint.count, 40)
        XCTAssertEqual(info.sha256Fingerprint.count, 64)
        XCTAssertNotNil(info.notBefore)
        XCTAssertNotNil(info.notAfter)
    }

    func testInMemoryKeychainStoreRoundTrip() throws {
        let store = InMemoryKeychainStore()
        XCTAssertNil(try store.loadSecret(account: "cert-1"))
        try store.saveSecret(Data("secret".utf8), account: "cert-1")
        XCTAssertEqual(try store.loadSecret(account: "cert-1"), Data("secret".utf8))
        try store.deleteSecret(account: "cert-1")
        XCTAssertNil(try store.loadSecret(account: "cert-1"))
    }
}
