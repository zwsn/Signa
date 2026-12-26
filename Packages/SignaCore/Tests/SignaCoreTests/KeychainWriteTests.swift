import Foundation
import XCTest
@testable import SignaCore

final class KeychainWriteTests: XCTestCase {
    func testNewP12IsRemovedWhenPasswordWriteFailsWithoutReadingAnySecret() throws {
        struct FailingStore: KeychainStoreProtocol {
            let storage = InMemoryKeychainStore()
            func saveSecret(_ data: Data, account: String) throws { XCTFail("Expected insertion tracking") }
            func saveSecretReportingInsertion(_ data: Data, account: String) throws -> Bool {
                if account.hasSuffix(".password") { throw CocoaError(.fileWriteNoPermission) }
                return try storage.saveSecretReportingInsertion(data, account: account)
            }
            func deleteSecret(account: String) throws { try storage.deleteSecret(account: account) }
            func loadSecret(account: String) throws -> Data? { XCTFail("Unexpected read"); return nil }
        }
        let keys = FailingStore()
        XCTAssertThrowsError(try keys.storeCertificateMaterial(fingerprint: "demo", p12: Data([1]), password: "test") {
            XCTFail("Profiles must not be written after a failed password write")
        }) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission) }
        XCTAssertNil(try keys.storage.loadSecret(account: "demo.p12"))
    }

    func testProfileWriteFailureOnlyCleansUpNewCredentialPairs() throws {
        let keys = InMemoryKeychainStore()
        func failedImport() {
            XCTAssertThrowsError(try keys.storeCertificateMaterial(fingerprint: "demo", p12: Data([1]), password: "test") {
                throw CocoaError(.fileWriteOutOfSpace)
            }) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace) }
        }
        failedImport()
        XCTAssertNil(try keys.loadSecret(account: "demo.p12"))
        XCTAssertNil(try keys.loadSecret(account: "demo.password"))
        try keys.storeCertificateMaterial(fingerprint: "demo", p12: Data([1]), password: "test") {}
        failedImport()
        XCTAssertEqual(try keys.loadSecret(account: "demo.p12"), Data([1]))
        XCTAssertEqual(try keys.loadSecret(account: "demo.password"), Data("test".utf8))
    }
}
