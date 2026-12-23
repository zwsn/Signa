import Foundation

public enum SourceFeedFormat: String, Sendable, Equatable, Codable {
    case altStoreV2
    case communityCompat
}

public enum SourceCompatibilityStatus: Sendable, Equatable {
    case full
    case partial(skippedCount: Int, reasons: [String])
    case empty
}

public enum SourceParserError: LocalizedError, Equatable {
    case insecureSchemeBlocked(String)
    case invalidURL(String)
    case credentialsForbidden
    case invalidJSON
    case unsupportedFeedStructure

    public var errorDescription: String? {
        switch self {
        case .insecureSchemeBlocked(let raw):
            "Blocked insecure non-HTTPS URL: \(raw)"
        case .invalidURL(let raw):
            "Invalid URL: \(raw)"
        case .credentialsForbidden:
            "URLs with embedded credentials are not allowed."
        case .invalidJSON:
            "Source feed is not valid JSON."
        case .unsupportedFeedStructure:
            "Source JSON format is not recognized."
        }
    }
}

public struct SourceNewsItem: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let title: String
    public let caption: String?
    public let date: String?
    public let tintColorHex: String?
    public let imageURL: URL?
    public let url: URL?
    public let appID: String?
    public let notify: Bool

    public init(
        id: String,
        title: String,
        caption: String? = nil,
        date: String? = nil,
        tintColorHex: String? = nil,
        imageURL: URL? = nil,
        url: URL? = nil,
        appID: String? = nil,
        notify: Bool = false
    ) {
        self.id = id
        self.title = title
        self.caption = caption
        self.date = date
        self.tintColorHex = tintColorHex
        self.imageURL = imageURL
        self.url = url
        self.appID = appID
        self.notify = notify
    }
}

public struct SourceAppVersion: Identifiable, Sendable, Equatable, Codable {
    public var id: String { "\(version)::\(buildVersion ?? "")::\(downloadURL.absoluteString)" }
    public let version: String
    public let buildVersion: String?
    public let date: String?
    public let downloadURL: URL
    public let sizeBytes: Int64?
    public let sha256: String?
    public let minOSVersion: String?
    public let localizedDescription: String?

    public init(
        version: String,
        buildVersion: String? = nil,
        date: String? = nil,
        downloadURL: URL,
        sizeBytes: Int64? = nil,
        sha256: String? = nil,
        minOSVersion: String? = nil,
        localizedDescription: String? = nil
    ) {
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.downloadURL = downloadURL
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.minOSVersion = minOSVersion
        self.localizedDescription = localizedDescription
    }
}

public struct SourceAppPermissions: Sendable, Equatable, Codable {
    public let entitlements: [String]
    public let privacy: [String: String]

    public var isEmpty: Bool { entitlements.isEmpty && privacy.isEmpty }

    public init(entitlements: [String] = [], privacy: [String: String] = [:]) {
        self.entitlements = entitlements
        self.privacy = privacy
    }
}

public struct SourceAppEntry: Identifiable, Sendable, Equatable {
    public var id: String { "\(sourceHostname)::\(bundleIdentifier)::\(version)" }
    public let name: String
    public let bundleIdentifier: String
    public let version: String
    public let versionDate: String?
    public let sizeBytes: Int64?
    public let downloadURL: URL
    public let iconURL: URL?
    public let developerName: String?
    public let subtitle: String?
    public let localizedDescription: String?
    public let versionDescription: String?
    public let sourceURL: URL
    public let sourceHostname: String
    public let sourceName: String
    public let category: String?
    public let tintColorHex: String?
    public let minOSVersion: String?
    public let screenshotURLs: [URL]
    public let versions: [SourceAppVersion]
    public let permissions: SourceAppPermissions?

    public init(
        name: String,
        bundleIdentifier: String,
        version: String,
        versionDate: String?,
        sizeBytes: Int64?,
        downloadURL: URL,
        iconURL: URL?,
        developerName: String?,
        subtitle: String?,
        localizedDescription: String?,
        versionDescription: String?,
        sourceURL: URL,
        sourceHostname: String,
        sourceName: String,
        category: String? = nil,
        tintColorHex: String? = nil,
        minOSVersion: String? = nil,
        screenshotURLs: [URL] = [],
        versions: [SourceAppVersion] = [],
        permissions: SourceAppPermissions? = nil
    ) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.versionDate = versionDate
        self.sizeBytes = sizeBytes
        self.downloadURL = downloadURL
        self.iconURL = iconURL
        self.developerName = developerName
        self.subtitle = subtitle
        self.localizedDescription = localizedDescription
        self.versionDescription = versionDescription
        self.sourceURL = sourceURL
        self.sourceHostname = sourceHostname
        self.sourceName = sourceName
        self.category = category
        self.tintColorHex = tintColorHex
        self.minOSVersion = minOSVersion
        self.screenshotURLs = screenshotURLs
        self.versions = versions
        self.permissions = permissions
    }
}

public struct SourceDylibEntry: Identifiable, Sendable, Equatable {
    public var id: String { "\(sourceHostname)::\(name)::\(downloadURL.absoluteString)" }
    public let name: String
    public let version: String?
    public let downloadURL: URL
    public let localizedDescription: String?
    public let sourceHostname: String

    public init(
        name: String,
        version: String?,
        downloadURL: URL,
        localizedDescription: String?,
        sourceHostname: String
    ) {
        self.name = name
        self.version = version
        self.downloadURL = downloadURL
        self.localizedDescription = localizedDescription
        self.sourceHostname = sourceHostname
    }
}

public struct ParsedSourceFeed: Identifiable, Sendable, Equatable {
    public var id: String { sourceURL.absoluteString }
    public let sourceURL: URL
    public let sourceHostname: String
    public let name: String
    public let subtitle: String?
    public let iconURL: URL?
    public let detectedFormat: SourceFeedFormat
    public let compatibility: SourceCompatibilityStatus
    public let apps: [SourceAppEntry]
    public let dylibs: [SourceDylibEntry]
    public let identifier: String?
    public let descriptionText: String?
    public let headerURL: URL?
    public let tintColorHex: String?
    public let websiteURL: URL?
    public let isNSFW: Bool
    public let featuredAppIDs: [String]
    public let news: [SourceNewsItem]

    public init(
        sourceURL: URL,
        sourceHostname: String,
        name: String,
        subtitle: String?,
        iconURL: URL?,
        detectedFormat: SourceFeedFormat,
        compatibility: SourceCompatibilityStatus,
        apps: [SourceAppEntry],
        dylibs: [SourceDylibEntry],
        identifier: String? = nil,
        descriptionText: String? = nil,
        headerURL: URL? = nil,
        tintColorHex: String? = nil,
        websiteURL: URL? = nil,
        isNSFW: Bool = false,
        featuredAppIDs: [String] = [],
        news: [SourceNewsItem] = []
    ) {
        self.sourceURL = sourceURL
        self.sourceHostname = sourceHostname
        self.name = name
        self.subtitle = subtitle
        self.iconURL = iconURL
        self.detectedFormat = detectedFormat
        self.compatibility = compatibility
        self.apps = apps
        self.dylibs = dylibs
        self.identifier = identifier
        self.descriptionText = descriptionText
        self.headerURL = headerURL
        self.tintColorHex = tintColorHex
        self.websiteURL = websiteURL
        self.isNSFW = isNSFW
        self.featuredAppIDs = featuredAppIDs
        self.news = news
    }
}

public struct SourceAppCandidate: Sendable, Equatable {
    public let bundleIdentifier: String
    public let version: String
    public let sourceHostname: String
    public let sourceName: String
    public let entry: SourceAppEntry
}

/// Clean-room normalized parser for AltStore / SideStore v2 JSON and ESign / Feather / Scarlet-compatible community feeds.
public enum UniversalSourceParser {
    public static func validateHTTPSURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            throw SourceParserError.invalidURL(raw)
        }
        guard let scheme = url.scheme?.lowercased() else {
            throw SourceParserError.invalidURL(raw)
        }
        guard scheme == "https" else {
            throw SourceParserError.insecureSchemeBlocked(raw)
        }
        guard let host = url.host, !host.isEmpty else {
            throw SourceParserError.invalidURL(raw)
        }
        if url.user != nil || url.password != nil {
            throw SourceParserError.credentialsForbidden
        }
        return url
    }

    /// Treats feed text strictly as untrusted plain text — strips HTML tags and decodes common entities.
    public static func sanitizePlainText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let withoutTags = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let decoded = withoutTags
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        let normalized = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    public static func parse(data: Data, sourceURL: URL) throws -> ParsedSourceFeed {
        let verifiedSourceURL = try validateHTTPSURL(sourceURL.absoluteString)
        let hostname = verifiedSourceURL.host ?? verifiedSourceURL.absoluteString

        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw SourceParserError.invalidJSON
        }
        guard let root = object as? [String: Any] else {
            throw SourceParserError.unsupportedFeedStructure
        }

        let feedName = sanitizePlainText(root["name"] as? String) ?? hostname
        let feedIdentifier = sanitizePlainText(root["identifier"] as? String)
        let feedSubtitle = sanitizePlainText(root["subtitle"] as? String)
            ?? sanitizePlainText(root["description"] as? String)
        let feedDescription = sanitizePlainText(root["description"] as? String)
        let feedIconURL = ((root["iconURL"] as? String) ?? (root["icon"] as? String))
            .flatMap { try? validateHTTPSURL($0) }
        let feedHeaderURL = (root["headerURL"] as? String).flatMap { try? validateHTTPSURL($0) }
        let feedTintHex = normalizeHexColor(root["tintColor"] as? String)
        let feedWebsiteURL = (root["website"] as? String).flatMap { try? validateHTTPSURL($0) }
        let feedIsNSFW = (root["nsfw"] as? Bool) ?? false
        let featuredAppIDs: [String] = (root["featuredApps"] as? [String] ?? [])
            .compactMap(sanitizePlainText(_:))

        let parsedNews: [SourceNewsItem] = (root["news"] as? [[String: Any]] ?? []).enumerated().compactMap { idx, newsDict in
            guard let title = sanitizePlainText(newsDict["title"] as? String) else { return nil }
            let identifier = sanitizePlainText(newsDict["identifier"] as? String) ?? "\(hostname)-news-\(idx)"
            let caption = sanitizePlainText(newsDict["caption"] as? String)
            let date = sanitizePlainText(newsDict["date"] as? String)
            let tint = normalizeHexColor(newsDict["tintColor"] as? String)
            let imageURL = (newsDict["imageURL"] as? String).flatMap { try? validateHTTPSURL($0) }
            let linkURL = (newsDict["url"] as? String).flatMap { try? validateHTTPSURL($0) }
            let appID = sanitizePlainText(newsDict["appID"] as? String)
            let notify = (newsDict["notify"] as? Bool) ?? false
            return SourceNewsItem(
                id: identifier,
                title: title,
                caption: caption,
                date: date,
                tintColorHex: tint,
                imageURL: imageURL,
                url: linkURL,
                appID: appID,
                notify: notify
            )
        }

        let rawApps = root["apps"] as? [[String: Any]]
        let rawTweaks = (root["tweaks"] as? [[String: Any]]) ?? (root["dylibs"] as? [[String: Any]]) ?? []
        let rawNewsOnly = rawApps == nil && rawTweaks.isEmpty && parsedNews.isEmpty
        if rawNewsOnly {
            throw SourceParserError.unsupportedFeedStructure
        }

        let hasAltStoreV2Versions = (rawApps ?? []).contains { ($0["versions"] as? [[String: Any]]) != nil }
        let detectedFormat: SourceFeedFormat = hasAltStoreV2Versions ? .altStoreV2 : .communityCompat

        var parsedApps: [SourceAppEntry] = []
        var parsedDylibs: [SourceDylibEntry] = []
        var skippedReasons: [String] = []

        for item in rawApps ?? [] {
            let name = sanitizePlainText(item["name"] as? String) ?? "Untitled"
            let bundleID = sanitizePlainText(
                (item["bundleIdentifier"] as? String)
                    ?? (item["bundleID"] as? String)
                    ?? (item["identifier"] as? String)
            )
            let devName = sanitizePlainText(item["developerName"] as? String)
            let subtitle = sanitizePlainText(item["subtitle"] as? String)
            let localizedDesc = sanitizePlainText(
                (item["localizedDescription"] as? String) ?? (item["description"] as? String)
            )
            let iconURL = ((item["iconURL"] as? String) ?? (item["icon"] as? String))
                .flatMap { try? validateHTTPSURL($0) }
            let category = sanitizePlainText(item["category"] as? String)
            let appTintHex = normalizeHexColor(item["tintColor"] as? String)
            let screenshots = parseScreenshotURLs(from: item)
            let permissions = parsePermissions(from: item["appPermissions"] as? [String: Any])

            // AltStore / SideStore v2 style: apps[].versions[]
            var resolvedVersion: String?
            var resolvedDate: String?
            var resolvedSize: Int64?
            var resolvedDesc: String?
            var resolvedDownloadRaw: String?
            var resolvedMinOS: String?
            var parsedVersions: [SourceAppVersion] = []

            if let versions = item["versions"] as? [[String: Any]], !versions.isEmpty {
                for ver in versions {
                    guard let dlRaw = (ver["downloadURL"] as? String) ?? (ver["down"] as? String),
                          let dlURL = try? validateHTTPSURL(dlRaw)
                    else {
                        continue
                    }
                    let verStr = sanitizePlainText(ver["version"] as? String) ?? "1.0"
                    let buildStr = sanitizePlainText(ver["buildVersion"] as? String)
                    let dateStr = sanitizePlainText(ver["date"] as? String)
                    let sizeVal = int64Value(ver["size"])
                    let sha256Val = sanitizePlainText(ver["sha256"] as? String)?.lowercased()
                    let minOS = sanitizePlainText(ver["minOSVersion"] as? String)
                    let descStr = sanitizePlainText(ver["localizedDescription"] as? String)
                    parsedVersions.append(
                        SourceAppVersion(
                            version: verStr,
                            buildVersion: buildStr,
                            date: dateStr,
                            downloadURL: dlURL,
                            sizeBytes: sizeVal,
                            sha256: sha256Val,
                            minOSVersion: minOS,
                            localizedDescription: descStr
                        )
                    )
                }
                if let latest = versions.first {
                    resolvedVersion = sanitizePlainText(latest["version"] as? String)
                    resolvedDate = sanitizePlainText(latest["date"] as? String)
                    resolvedSize = int64Value(latest["size"])
                    resolvedDesc = sanitizePlainText(latest["localizedDescription"] as? String)
                    resolvedMinOS = sanitizePlainText(latest["minOSVersion"] as? String)
                    resolvedDownloadRaw = (latest["downloadURL"] as? String) ?? (latest["down"] as? String)
                }
            } else {
                resolvedVersion = sanitizePlainText(item["version"] as? String)
                resolvedDate = sanitizePlainText(
                    (item["versionDate"] as? String) ?? (item["date"] as? String)
                )
                resolvedSize = int64Value(item["size"])
                resolvedDesc = sanitizePlainText(item["versionDescription"] as? String)
                resolvedMinOS = sanitizePlainText(item["minOSVersion"] as? String)
                resolvedDownloadRaw = (item["downloadURL"] as? String) ?? (item["down"] as? String)
            }

            guard let downloadRaw = resolvedDownloadRaw, !downloadRaw.isEmpty else {
                skippedReasons.append("\(name): missing download URL")
                continue
            }

            let downloadURL: URL
            do {
                downloadURL = try validateHTTPSURL(downloadRaw)
            } catch {
                skippedReasons.append("\(name): non-HTTPS or invalid download URL")
                continue
            }

            if parsedVersions.isEmpty {
                parsedVersions = [
                    SourceAppVersion(
                        version: resolvedVersion ?? "1.0",
                        buildVersion: nil,
                        date: resolvedDate,
                        downloadURL: downloadURL,
                        sizeBytes: resolvedSize,
                        sha256: sanitizePlainText(item["sha256"] as? String)?.lowercased(),
                        minOSVersion: resolvedMinOS,
                        localizedDescription: resolvedDesc
                    ),
                ]
            }

            let ext = downloadURL.pathExtension.lowercased()
            if ext == "dylib" || ext == "deb" {
                parsedDylibs.append(
                    SourceDylibEntry(
                        name: name,
                        version: resolvedVersion,
                        downloadURL: downloadURL,
                        localizedDescription: localizedDesc,
                        sourceHostname: hostname
                    )
                )
                continue
            }

            guard let bundleID, !bundleID.isEmpty else {
                skippedReasons.append("\(name): missing bundle identifier")
                continue
            }

            parsedApps.append(
                SourceAppEntry(
                    name: name,
                    bundleIdentifier: bundleID,
                    version: resolvedVersion ?? "1.0",
                    versionDate: resolvedDate,
                    sizeBytes: resolvedSize,
                    downloadURL: downloadURL,
                    iconURL: iconURL,
                    developerName: devName,
                    subtitle: subtitle,
                    localizedDescription: localizedDesc,
                    versionDescription: resolvedDesc,
                    sourceURL: verifiedSourceURL,
                    sourceHostname: hostname,
                    sourceName: feedName,
                    category: category,
                    tintColorHex: appTintHex,
                    minOSVersion: resolvedMinOS,
                    screenshotURLs: screenshots,
                    versions: parsedVersions,
                    permissions: permissions
                )
            )
        }

        for tweak in rawTweaks {
            let name = sanitizePlainText(tweak["name"] as? String) ?? "Untitled Tweak"
            let version = sanitizePlainText(tweak["version"] as? String)
            let desc = sanitizePlainText(
                (tweak["localizedDescription"] as? String) ?? (tweak["description"] as? String)
            )
            guard let downloadRaw = (tweak["downloadURL"] as? String) ?? (tweak["down"] as? String),
                  let downloadURL = try? validateHTTPSURL(downloadRaw)
            else {
                skippedReasons.append("\(name): skipped non-HTTPS or invalid tweak URL")
                continue
            }
            parsedDylibs.append(
                SourceDylibEntry(
                    name: name,
                    version: version,
                    downloadURL: downloadURL,
                    localizedDescription: desc,
                    sourceHostname: hostname
                )
            )
        }

        let compatibility: SourceCompatibilityStatus
        if parsedApps.isEmpty && parsedDylibs.isEmpty && skippedReasons.isEmpty {
            compatibility = .empty
        } else if !skippedReasons.isEmpty {
            compatibility = .partial(skippedCount: skippedReasons.count, reasons: skippedReasons)
        } else {
            compatibility = .full
        }

        return ParsedSourceFeed(
            sourceURL: verifiedSourceURL,
            sourceHostname: hostname,
            name: feedName,
            subtitle: feedSubtitle,
            iconURL: feedIconURL,
            detectedFormat: detectedFormat,
            compatibility: compatibility,
            apps: parsedApps,
            dylibs: parsedDylibs,
            identifier: feedIdentifier,
            descriptionText: feedDescription,
            headerURL: feedHeaderURL,
            tintColorHex: feedTintHex,
            websiteURL: feedWebsiteURL,
            isNSFW: feedIsNSFW,
            featuredAppIDs: featuredAppIDs,
            news: parsedNews
        )
    }

    private static func normalizeHexColor(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let cleaned = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard cleaned.count == 6 || cleaned.count == 8,
              cleaned.allSatisfy({ $0.isHexDigit })
        else {
            return nil
        }
        return "#" + String(cleaned.prefix(6)).uppercased()
    }

    private static func parseScreenshotURLs(from item: [String: Any]) -> [URL] {
        var urls: [URL] = []
        if let legacy = item["screenshotURLs"] as? [String] {
            for raw in legacy {
                if let url = try? validateHTTPSURL(raw) {
                    urls.append(url)
                }
            }
        }
        if let dict = item["screenshots"] as? [String: Any] {
            let candidates = (dict["iphone"] as? [Any]) ?? (dict["ipad"] as? [Any]) ?? []
            for entry in candidates {
                if let raw = entry as? String, let url = try? validateHTTPSURL(raw) {
                    urls.append(url)
                } else if let obj = entry as? [String: Any],
                          let raw = obj["imageURL"] as? String,
                          let url = try? validateHTTPSURL(raw) {
                    urls.append(url)
                }
            }
        } else if let list = item["screenshots"] as? [Any] {
            for entry in list {
                if let raw = entry as? String, let url = try? validateHTTPSURL(raw) {
                    urls.append(url)
                } else if let obj = entry as? [String: Any],
                          let raw = obj["imageURL"] as? String,
                          let url = try? validateHTTPSURL(raw) {
                    urls.append(url)
                }
            }
        }
        var seen = Set<URL>()
        return urls.filter { seen.insert($0).inserted }
    }

    private static func parsePermissions(from dict: [String: Any]?) -> SourceAppPermissions? {
        guard let dict else { return nil }
        let entitlements = (dict["entitlements"] as? [String] ?? [])
            .compactMap(sanitizePlainText(_:))
        var privacy: [String: String] = [:]
        if let rawPrivacy = dict["privacy"] as? [String: String] {
            for (k, v) in rawPrivacy {
                if let cleanKey = sanitizePlainText(k), let cleanVal = sanitizePlainText(v) {
                    privacy[cleanKey] = cleanVal
                }
            }
        }
        let perms = SourceAppPermissions(entitlements: entitlements, privacy: privacy)
        return perms.isEmpty ? nil : perms
    }

    private static func int64Value(_ raw: Any?) -> Int64? {
        if let n = raw as? NSNumber {
            return n.int64Value
        }
        if let s = raw as? String {
            return Int64(s)
        }
        return nil
    }
}

public enum SourceConflictDetector {
    /// Returns every `bundleIdentifier` offered by more than one distinct source hostname.
    public static func findConflicts(in feeds: [ParsedSourceFeed]) -> [String: [SourceAppCandidate]] {
        var grouped: [String: [SourceAppCandidate]] = [:]
        for feed in feeds {
            for app in feed.apps {
                grouped[app.bundleIdentifier, default: []].append(
                    SourceAppCandidate(
                        bundleIdentifier: app.bundleIdentifier,
                        version: app.version,
                        sourceHostname: app.sourceHostname,
                        sourceName: app.sourceName,
                        entry: app
                    )
                )
            }
        }
        return grouped.filter { _, candidates in
            Set(candidates.map(\.sourceHostname)).count > 1
        }
    }
}
