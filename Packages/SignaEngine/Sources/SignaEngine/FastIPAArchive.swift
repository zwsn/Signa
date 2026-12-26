import CMinizip
import Foundation

public enum FastArchiveCompression: Int32, Sendable, Equatable {
    /// True ZIP Store (method 0, zero CPU deflate) — optimal for transient Mode 1 local zero-upload OTA installs.
    case store = 0
    /// Fast Deflate level 1.
    case fast = 1
    /// Balanced Deflate level 6 for user-exported/shared `.ipa` files.
    case standard = 6
}

public enum FastArchiveError: LocalizedError, Equatable {
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .failed(let message):
            message
        }
    }
}

private struct ArchiveProgress {
    let handler: (UInt64, UInt64) throws -> Void
    var error: Error?

    static func run(
        _ handler: ((UInt64, UInt64) throws -> Void)?,
        operation: (SignaZipProgressCallback?, UnsafeMutableRawPointer?) -> Int32
    ) throws -> Int32 {
        guard let handler else { return operation(nil, nil) }
        var progress = ArchiveProgress(handler: handler)
        let result = withUnsafeMutablePointer(to: &progress) { operation(zipProgressTrampoline, $0) }
        if let error = progress.error { throw error }
        return result
    }
}

private func zipProgressTrampoline(processed: UInt64, total: UInt64, context: UnsafeMutableRawPointer?) -> Int32 {
    guard let progress = context?.assumingMemoryBound(to: ArchiveProgress.self) else { return 0 }
    do {
        try progress.pointee.handler(processed, total)
        return 0
    } catch {
        progress.pointee.error = error
        return 1
    }
}

public enum FastIPAArchive {
    public static func extract(
        zipURL: URL,
        to destinationDir: URL,
        writableForSigning: Bool = false,
        progressInterval: UInt64 = 1,
        onProgress: ((UInt64, UInt64) throws -> Void)? = nil
    ) throws {
        var errBuf = [CChar](repeating: 0, count: 1024)
        let rc = try ArchiveProgress.run(onProgress) { callback, context in
            zipURL.withUnsafeFileSystemRepresentation { zipPath in
                destinationDir.withUnsafeFileSystemRepresentation { destPath in
                    guard let zipPath, let destPath else { return -1 }
                    return signa_fast_unzip(
                        zipPath, destPath, writableForSigning, progressInterval, callback, context, &errBuf, errBuf.count
                    )
                }
            }
        }
        if rc != 0 {
            let msg = String(cString: errBuf)
            throw FastArchiveError.failed(msg.isEmpty ? "Fast unzip failed (code \(rc))." : msg)
        }
    }

    public static func archive(
        directory: URL,
        to outputZipURL: URL,
        compression: FastArchiveCompression = .store,
        progressInterval: UInt64 = 1,
        onProgress: ((UInt64, UInt64) throws -> Void)? = nil
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: outputZipURL.path) {
            try fm.removeItem(at: outputZipURL)
        }
        let parent = outputZipURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }

        var errBuf = [CChar](repeating: 0, count: 1024)
        let rc = try ArchiveProgress.run(onProgress) { callback, context in
            directory.withUnsafeFileSystemRepresentation { srcPath in
                outputZipURL.withUnsafeFileSystemRepresentation { outPath in
                    guard let srcPath, let outPath else { return -1 }
                    return signa_fast_zip(
                        srcPath, outPath, compression.rawValue, progressInterval, callback, context, &errBuf, errBuf.count
                    )
                }
            }
        }
        if rc != 0 {
            let msg = String(cString: errBuf)
            throw FastArchiveError.failed(msg.isEmpty ? "Fast zip failed (code \(rc))." : msg)
        }
    }
}
