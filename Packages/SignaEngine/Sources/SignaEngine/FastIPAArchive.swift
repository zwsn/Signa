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

private final class ProgressBox {
    let handler: (UInt64, UInt64) -> Void
    init(_ handler: @escaping (UInt64, UInt64) -> Void) {
        self.handler = handler
    }
}

private func zipProgressTrampoline(processed: UInt64, total: UInt64, context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let box = Unmanaged<ProgressBox>.fromOpaque(context).takeUnretainedValue()
    box.handler(processed, total)
}

public enum FastIPAArchive {
    public static func extract(
        zipURL: URL,
        to destinationDir: URL,
        onProgress: ((UInt64, UInt64) -> Void)? = nil
    ) throws {
        var errBuf = [CChar](repeating: 0, count: 1024)
        let box = onProgress.map(ProgressBox.init)
        let ctx: UnsafeMutableRawPointer? = box.map { Unmanaged.passUnretained($0).toOpaque() }

        let rc: Int32 = zipURL.withUnsafeFileSystemRepresentation { zipPath in
            destinationDir.withUnsafeFileSystemRepresentation { destPath in
                guard let zipPath, let destPath else { return -1 }
                if box != nil {
                    return signa_fast_unzip(
                        zipPath,
                        destPath,
                        zipProgressTrampoline,
                        ctx,
                        &errBuf,
                        errBuf.count
                    )
                }
                return signa_fast_unzip(
                    zipPath,
                    destPath,
                    nil,
                    nil,
                    &errBuf,
                    errBuf.count
                )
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
        onProgress: ((UInt64, UInt64) -> Void)? = nil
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
        let box = onProgress.map(ProgressBox.init)
        let ctx: UnsafeMutableRawPointer? = box.map { Unmanaged.passUnretained($0).toOpaque() }

        let rc: Int32 = directory.withUnsafeFileSystemRepresentation { srcPath in
            outputZipURL.withUnsafeFileSystemRepresentation { outPath in
                guard let srcPath, let outPath else { return -1 }
                if box != nil {
                    return signa_fast_zip(
                        srcPath,
                        outPath,
                        compression.rawValue,
                        zipProgressTrampoline,
                        ctx,
                        &errBuf,
                        errBuf.count
                    )
                }
                return signa_fast_zip(
                    srcPath,
                    outPath,
                    compression.rawValue,
                    nil,
                    nil,
                    &errBuf,
                    errBuf.count
                )
            }
        }
        if rc != 0 {
            let msg = String(cString: errBuf)
            throw FastArchiveError.failed(msg.isEmpty ? "Fast zip failed (code \(rc))." : msg)
        }
    }
}
