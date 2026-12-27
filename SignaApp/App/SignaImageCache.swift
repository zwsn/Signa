import CryptoKit
import Darwin
import Foundation
import SignaCore

/// Pure HTTPS image URL & redirect validation shared with hostless tests.
enum SignaImageURLPolicy {
    static func validatedImageURL(_ url: URL) throws -> URL {
        try UniversalSourceParser.validateHTTPSURL(url.absoluteString)
    }

    static func validatedRedirectRequest(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url, (try? validatedImageURL(url)) != nil else {
            return nil
        }
        return request
    }
}

/// Flat, single-writer cache, owned by SignaImageCache. All file operations
/// are relative to the opened directory; neither lookup nor cleanup follows links.
struct SignaDiskImageCacheStore {
    static let maximumImageBytes = 16 * 1024 * 1024
    let diskDirectory: URL
    let maxDiskBytes: Int64
    let targetDiskBytes: Int64
    private let touchInterval: TimeInterval

    // Avoid a directory scan on every download. Count replacements as full
    // writes (a conservative upper bound); only an actual scan can evict files.
    private var headroom: Int64 = 0
    private var lastDirectoryVersion: DirectoryVersion?

    init(
        diskDirectory: URL,
        maxDiskBytes: Int64 = 150 * 1024 * 1024,
        targetDiskBytes: Int64 = 120 * 1024 * 1024,
        touchInterval: TimeInterval = 60
    ) {
        self.diskDirectory = diskDirectory
        self.maxDiskBytes = max(0, maxDiskBytes)
        self.targetDiskBytes = min(self.maxDiskBytes, max(0, targetDiskBytes))
        self.touchInterval = max(0, touchInterval)
    }

    func fileName(for url: URL) -> String {
        HexEncoding.lowercaseHex(SHA256.hash(data: Data(url.absoluteString.utf8))) + ".img"
    }

    func read(for url: URL) -> Data? {
        let dir = openDirectory()
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        let fd = openat(dir, fileName(for: url), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, Self.isImageFile(info), info.st_size <= Self.maximumImageBytes,
              let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() else { return nil }
        if Date().timeIntervalSince1970 - Self.modified(info) >= touchInterval {
            _ = futimens(fd, nil)
        }
        return data
    }

    mutating func write(_ data: Data, for url: URL) {
        guard !data.isEmpty, data.count <= Self.maximumImageBytes, data.count <= maxDiskBytes else { return }
        let dir = openDirectory(create: true)
        guard dir >= 0 else { return }
        defer { close(dir) }
        let name = fileName(for: url)
        var info = stat()
        if fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard Self.isImageFile(info) else { return }
        } else if errno != ENOENT { return }

        let unchanged = lastDirectoryVersion != nil && lastDirectoryVersion == DirectoryVersion(dir)
        let temp = ".\(UUID().uuidString).tmp"
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        do {
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: data)
            try file.close()
        } catch {
            _ = unlinkat(dir, temp, 0)
            return
        }
        guard renameat(dir, temp, dir, name) == 0 else {
            _ = unlinkat(dir, temp, 0)
            return
        }

        if unchanged && data.count <= headroom {
            headroom -= Int64(data.count)
        } else {
            headroom = trim(in: dir)
        }
        lastDirectoryVersion = DirectoryVersion(dir)
    }

    func sizeBytes() -> Int64 {
        let dir = openDirectory()
        guard dir >= 0 else { return 0 }
        defer { close(dir) }
        return entries(in: dir)?.reduce(0) { $0 + $1.size } ?? 0
    }

    mutating func clear() {
        lastDirectoryVersion = nil
        let dir = openDirectory()
        guard dir >= 0 else { return }
        defer { close(dir) }
        for entry in entries(in: dir) ?? [] { _ = unlinkat(dir, entry.name, 0) }
    }

    private func openDirectory(create: Bool = false) -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let fd = open(diskDirectory.path, flags)
        guard fd < 0, create, errno == ENOENT else { return fd }
        _ = mkdir(diskDirectory.path, 0o700)
        return open(diskDirectory.path, flags)
    }

    private struct DirectoryVersion: Equatable {
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ dir: Int32) {
            var info = stat()
            guard fstat(dir, &info) == 0 else { return nil }
            inode = info.st_ino
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private static func isImageFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1
    }

    private static func modified(_ info: stat) -> TimeInterval {
        Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
    }

    private struct Entry {
        let name: String
        let size: Int64
        let modified: TimeInterval
    }

    private func entries(in dir: Int32) -> [Entry]? {
        let fd = dup(dir)
        guard fd >= 0 else { return nil }
        guard let stream = fdopendir(fd) else { close(fd); return nil }
        defer { closedir(stream) }
        var result: [Entry] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 ? result : nil }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }
            var info = stat()
            guard let name, name.hasSuffix(".img"),
                  fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0, Self.isImageFile(info) else { continue }
            result.append(Entry(name: name, size: info.st_size, modified: Self.modified(info)))
        }
    }

    private func trim(in dir: Int32) -> Int64 {
        guard let files = entries(in: dir) else { return 0 }
        var total = files.reduce(Int64(0)) { $0 + $1.size }
        if total > maxDiskBytes {
            for file in files.sorted(by: { ($0.modified, $0.name) < ($1.modified, $1.name) }) {
                if total <= targetDiskBytes { break }
                if unlinkat(dir, file.name, 0) == 0 { total -= file.size }
            }
        }
        return max(0, maxDiskBytes - total)
    }
}

#if canImport(UIKit)
import UIKit

enum SignaImageCacheError: Error {
    case invalidImageData
    case httpStatus(Int)
}

private final class ImageHTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(SignaImageURLPolicy.validatedRedirectRequest(request))
    }
}

/// Actor-isolated HTTPS-only memory + disk image cache for source icons, banners, news art, and screenshots.
/// Shares a single URLSession to avoid per-image session creation/invalidation churn.
actor SignaImageCache {
    static let shared = SignaImageCache()

    private let memory = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage, Error>] = [:]
    private var disk: SignaDiskImageCacheStore
    private let session: URLSession

    init() {
        let caches = (try? FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        disk = SignaDiskImageCacheStore(diskDirectory: caches.appendingPathComponent("SignaImages", isDirectory: true))
        memory.countLimit = 180
        memory.totalCostLimit = 64 * 1024 * 1024

        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: ImageHTTPSRedirectDelegate(), delegateQueue: nil)
    }

    func cachedImage(for url: URL) -> UIImage? {
        if let img = memory.object(forKey: url as NSURL) {
            return img
        }
        guard let data = disk.read(for: url),
              let img = UIImage(data: data) else {
            return nil
        }
        remember(img, for: url)
        return img
    }

    func loadImage(from url: URL) async throws -> UIImage {
        let verified = try SignaImageURLPolicy.validatedImageURL(url)
        if let cached = cachedImage(for: verified) {
            return cached
        }
        if let existingTask = inFlight[verified] {
            return try await existingTask.value
        }

        let session = self.session
        let task = Task<UIImage, Error> {
            var request = URLRequest(url: verified)
            request.timeoutInterval = 15
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw SignaImageCacheError.httpStatus(http.statusCode)
            }
            if let finalURL = response.url {
                _ = try SignaImageURLPolicy.validatedImageURL(finalURL)
            }
            guard data.count <= SignaDiskImageCacheStore.maximumImageBytes, let image = UIImage(data: data) else {
                throw SignaImageCacheError.invalidImageData
            }
            disk.write(data, for: verified)
            return image
        }

        inFlight[verified] = task
        defer { inFlight.removeValue(forKey: verified) }
        let image = try await task.value
        remember(image, for: verified)
        return image
    }

    private func remember(_ image: UIImage, for url: URL) {
        let bytes: CGFloat
        if let cg = image.cgImage {
            bytes = CGFloat(cg.bytesPerRow) * CGFloat(cg.height)
        } else {
            bytes = image.size.width * image.scale * image.size.height * image.scale * 4
        }
        guard bytes > 0, bytes <= CGFloat(memory.totalCostLimit) else { return }
        memory.setObject(image, forKey: url as NSURL, cost: Int(bytes))
    }

    func diskCacheSizeBytes() -> Int64 {
        disk.sizeBytes()
    }

    func clearDiskCache() {
        memory.removeAllObjects()
        disk.clear()
    }
}
#endif
