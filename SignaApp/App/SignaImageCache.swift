import CryptoKit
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
    private let diskDirectory: URL
    private let session: URLSession

    init() {
        let caches = (try? FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        self.diskDirectory = caches.appendingPathComponent("SignaImages", isDirectory: true)
        memory.countLimit = 180
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)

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
        let path = diskURL(for: url)
        guard let data = try? Data(contentsOf: path),
              let img = UIImage(data: data) else {
            return nil
        }
        memory.setObject(img, forKey: url as NSURL)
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

        let targetDiskURL = diskURL(for: verified)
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
            guard data.count <= 16 * 1024 * 1024, let image = UIImage(data: data) else {
                throw SignaImageCacheError.invalidImageData
            }
            try? FileManager.default.createDirectory(at: targetDiskURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: targetDiskURL, options: .atomic)
            return image
        }

        inFlight[verified] = task
        defer { inFlight.removeValue(forKey: verified) }
        let image = try await task.value
        memory.setObject(image, forKey: verified as NSURL)
        return image
    }

    func diskCacheSizeBytes() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: diskDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               vals.isRegularFile == true,
               let size = vals.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func clearDiskCache() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    private func diskURL(for url: URL) -> URL {
        let hash = HexEncoding.lowercaseHex(SHA256.hash(data: Data(url.absoluteString.utf8)))
        return diskDirectory.appendingPathComponent("\(hash).img")
    }
}
#endif
