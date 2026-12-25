import Foundation

public enum RemoteIPAValidationError: Equatable, Error, Sendable {
    case invalidURL
    case notIPAURL
    case httpStatus(Int)
    case notIPAFile
    case unreachable
}

/// Validates HTTPS `.ipa` download URLs before starting a full download.
public enum RemoteIPAURLValidator {
    private static let disallowedMIMETypes: Set<String> = [
        "application/json",
        "application/xml",
        "application/xhtml+xml",
        "application/pdf",
        "application/javascript",
        "application/x-javascript",
    ]

    private static let disallowedMIMEPrefixes: [String] = [
        "text/",
        "image/",
        "video/",
        "audio/",
        "font/",
    ]

    /// Synchronously rejects non-HTTPS URLs, root/empty paths, and explicit non-`.ipa` file extensions.
    /// Allows `.ipa` URLs and extensionless redirect endpoints (verified by `preflightRemoteIPA`).
    public static func validateCandidateURL(_ rawString: String) throws -> URL {
        let url: URL
        do {
            url = try UniversalSourceParser.validateHTTPSURL(rawString)
        } catch {
            throw RemoteIPAValidationError.invalidURL
        }

        let trimmedPath = url.path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty, trimmedPath != "/" else {
            throw RemoteIPAValidationError.notIPAURL
        }

        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty && ext != "ipa" {
            throw RemoteIPAValidationError.notIPAURL
        }
        return url
    }

    public static func isValidResponseMetadata(
        requestURL: URL,
        finalURL: URL?,
        suggestedFilename: String?,
        mimeType: String?
    ) -> Bool {
        if let rawMIME = mimeType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawMIME.isEmpty {
            let cleanMIME = rawMIME.split(separator: ";").first.map(String.init) ?? rawMIME
            if disallowedMIMETypes.contains(cleanMIME)
                || disallowedMIMEPrefixes.contains(where: { cleanMIME.hasPrefix($0) }) {
                return false
            }
        }

        let requestIsIPA = requestURL.pathExtension.lowercased() == "ipa"
        let finalIsIPA = finalURL?.pathExtension.lowercased() == "ipa"
        let suggestedIsIPA = suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .hasSuffix(".ipa") == true

        return requestIsIPA || finalIsIPA || suggestedIsIPA
    }

    public static func hasZIPMagicHeader(_ prefix: [UInt8]) -> Bool {
        prefix.count >= 4
            && prefix[0] == 0x50
            && prefix[1] == 0x4B
            && prefix[2] == 0x03
            && prefix[3] == 0x04
    }

    /// Probes the remote HTTPS URL with a 4-byte ranged GET and checks MIME type, `.ipa` filename/URL,
    /// and ZIP magic header (`PK\x03\x04`) before starting a full download.
    @discardableResult
    public static func preflightRemoteIPA(url: URL, session: URLSession = .shared) async throws -> URL {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.setValue("bytes=0-3", forHTTPHeaderField: "Range")

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw RemoteIPAValidationError.unreachable
        }

        guard let http = response as? HTTPURLResponse else {
            throw RemoteIPAValidationError.unreachable
        }
        guard (200...299).contains(http.statusCode) else {
            throw RemoteIPAValidationError.httpStatus(http.statusCode)
        }
        guard isValidResponseMetadata(
            requestURL: url,
            finalURL: http.url,
            suggestedFilename: http.suggestedFilename,
            mimeType: http.mimeType
        ) else {
            throw RemoteIPAValidationError.notIPAFile
        }

        var prefix: [UInt8] = []
        prefix.reserveCapacity(4)
        do {
            for try await byte in bytes {
                prefix.append(byte)
                if prefix.count == 4 {
                    break
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw RemoteIPAValidationError.unreachable
        }

        guard hasZIPMagicHeader(prefix) else {
            throw RemoteIPAValidationError.notIPAFile
        }
        return url
    }
}
