import Foundation
import XCTest
@testable import SignaCore

final class KeychainWriteTests: XCTestCase {
    func testNewP12IsRemovedWhenPasswordWriteFailsWithoutReadingAnySecret() throws {
        struct FailingStore: KeychainStoreProtocol {
            let storage = InMemoryKeychainStore()
            func saveSecret(_ data: Data, account: String) throws { XCTFail("Expected insertion tracking") }
            func insertSecretIfAbsent(_ data: Data, account: String) throws -> Bool {
                if account.hasSuffix(".password") { throw CocoaError(.fileWriteNoPermission) }
                return try storage.insertSecretIfAbsent(data, account: account)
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

    func testProfileWriteFailureRestoresBothValuesAndTheirOriginalPresence() throws {
        let keys = InMemoryKeychainStore()
        for oldKey in [nil, Data([4, 5])] as [Data?] {
            for oldPassword in [nil, Data(), Data([7])] as [Data?] {
                if let oldKey { try keys.saveSecret(oldKey, account: "demo.p12") }
                if let oldPassword { try keys.saveSecret(oldPassword, account: "demo.password") }
                XCTAssertThrowsError(try keys.storeCertificateMaterial(fingerprint: "demo", p12: Data([9]), password: "new") {
                    throw CocoaError(.fileWriteOutOfSpace)
                })
                XCTAssertTrue(try keys.loadSecret(account: "demo.p12") == oldKey)
                XCTAssertTrue(try keys.loadSecret(account: "demo.password") == oldPassword)
                try keys.deleteSecret(account: "demo.p12")
                try keys.deleteSecret(account: "demo.password")
            }
        }
    }

    func testOverwrittenP12IsRestoredIfThePasswordWriteFails() throws {
        struct PasswordFailure: KeychainStoreProtocol {
            let storage = InMemoryKeychainStore()
            func saveSecret(_ data: Data, account: String) throws {
                if account.hasSuffix(".password") { throw CocoaError(.fileWriteNoPermission) }
                try storage.saveSecret(data, account: account)
            }
            func deleteSecret(account: String) throws { try storage.deleteSecret(account: account) }
            func loadSecret(account: String) throws -> Data? { try storage.loadSecret(account: account) }
        }
        let keys = PasswordFailure()
        try keys.storage.saveSecret(Data([2]), account: "demo.p12")
        try keys.storage.saveSecret(Data([3]), account: "demo.password")
        XCTAssertThrowsError(try keys.storeCertificateMaterial(fingerprint: "demo", p12: Data([1]), password: "new") {
            XCTFail("Password failure must abort publication")
        })
        XCTAssertTrue(try keys.loadSecret(account: "demo.p12") == Data([2]))
        XCTAssertTrue(try keys.loadSecret(account: "demo.password") == Data([3]))
    }

    func testCleanupFailureIsReportedAndDoesNotSkipTheOtherAccount() throws {
        struct LockedPassword: KeychainStoreProtocol {
            let storage = InMemoryKeychainStore()
            func saveSecret(_ data: Data, account: String) throws { try storage.saveSecret(data, account: account) }
            func loadSecret(account: String) throws -> Data? { try storage.loadSecret(account: account) }
            func deleteSecret(account: String) throws {
                if account.hasSuffix(".password") { throw CocoaError(.fileWriteNoPermission) }
                try storage.deleteSecret(account: account)
            }
        }
        let keys = LockedPassword()
        XCTAssertThrowsError(try keys.storeCertificateMaterial(fingerprint: "demo", p12: Data([1]), password: "test") {
            throw CocoaError(.fileWriteOutOfSpace)
        }) { XCTAssertEqual($0 as? KeychainStoreError, .rollbackFailed) }
        XCTAssertNil(try keys.loadSecret(account: "demo.p12"))
    }

    func testReimportWithUnchangedCredentialsKeepsThePairOnFailure() throws {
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
