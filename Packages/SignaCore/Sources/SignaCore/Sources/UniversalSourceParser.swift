import Foundation

/// Clean-room normalized parser for AltStore / SideStore v2 JSON and ESign / Feather / Scarlet-compatible community feeds.
public enum UniversalSourceParser {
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

        let parsedNews: [SourceNewsItem] = (root["news"] as? [Any] ?? []).enumerated().compactMap { idx, raw in
            guard let newsDict = raw as? [String: Any],
                  let title = sanitizePlainText(newsDict["title"] as? String) else { return nil }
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

        let rawApps = root["apps"] as? [Any]
        let rawTweaks = (root["tweaks"] as? [Any]) ?? (root["dylibs"] as? [Any]) ?? []
        guard rawApps != nil || !rawTweaks.isEmpty || !parsedNews.isEmpty else {
            throw SourceParserError.unsupportedFeedStructure
        }

        var detectedFormat: SourceFeedFormat = .communityCompat
        var parsedApps: [SourceAppEntry] = []
        var parsedDylibs: [SourceDylibEntry] = []
        var skippedReasons: [String] = []

        for raw in rawApps ?? [] {
            guard let item = raw as? [String: Any] else {
                skippedReasons.append("Invalid app entry")
                continue
            }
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
            let downloadURL: URL
            var resolvedMinOS: String?
            var parsedVersions: [SourceAppVersion] = []

            // An invalid sibling must not discard a version list or revive a stale flat URL.
            let versions = item["versions"] as? [Any]
            if versions != nil { detectedFormat = .altStoreV2 }
            if let versions, !versions.isEmpty {
                for rawVersion in versions {
                    guard let ver = rawVersion as? [String: Any],
                          let dlRaw = (ver["downloadURL"] as? String) ?? (ver["down"] as? String),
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
                guard let latest = parsedVersions.first else {
                    skippedReasons.append("\(name): no usable HTTPS download URL")
                    continue
                }
                resolvedVersion = latest.version
                resolvedDate = latest.date
                resolvedSize = latest.sizeBytes
                resolvedDesc = latest.localizedDescription
                resolvedMinOS = latest.minOSVersion
                downloadURL = latest.downloadURL
            } else {
                guard let raw = (item["downloadURL"] as? String) ?? (item["down"] as? String), !raw.isEmpty else {
                    skippedReasons.append("\(name): missing download URL")
                    continue
                }
                guard let verified = try? validateHTTPSURL(raw) else {
                    skippedReasons.append("\(name): non-HTTPS or invalid download URL")
                    continue
                }
                downloadURL = verified
                resolvedVersion = sanitizePlainText(item["version"] as? String)
                resolvedDate = sanitizePlainText(
                    (item["versionDate"] as? String) ?? (item["date"] as? String)
                )
                resolvedSize = int64Value(item["size"])
                resolvedDesc = sanitizePlainText(item["versionDescription"] as? String)
                resolvedMinOS = sanitizePlainText(item["minOSVersion"] as? String)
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

        for raw in rawTweaks {
            guard let tweak = raw as? [String: Any] else {
                skippedReasons.append("Invalid tweak entry")
                continue
            }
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
        if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
           let size = Int64(exactly: n), size >= 0 { return size }
        if let s = raw as? String, let size = Int64(s), size >= 0 { return size }
        return nil
    }
}

public enum SourceConflictDetector {
    /// Different feeds (including separate channels on one host) are distinct origins.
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
            guard candidates.count > 1, let first = candidates.first else { return false }
            return candidates.dropFirst().contains { $0.entry.sourceURL != first.entry.sourceURL }
        }
    }
}
