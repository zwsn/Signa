import Foundation
import SignaCore

struct PersistedSourceRecord: Codable {
    let feedURL: URL
    let hostname: String
    let name: String
    let subtitle: String?
    let lastRefreshedAt: Date?
    let lastError: String?
    private let feed: PersistedParsedSourceFeed?

    init(_ source: SubscribedSource) {
        self.feedURL = source.feedURL
        self.hostname = source.hostname
        self.name = source.name
        self.subtitle = source.subtitle
        self.lastRefreshedAt = source.lastRefreshedAt
        self.lastError = source.lastError
        self.feed = source.feed.map(PersistedParsedSourceFeed.init)
    }

    var model: SubscribedSource {
        SubscribedSource(
            feedURL: feedURL,
            hostname: hostname,
            name: name,
            subtitle: subtitle,
            lastRefreshedAt: lastRefreshedAt,
            lastError: lastError,
            feed: feed?.model
        )
    }
}

private struct PersistedParsedSourceFeed: Codable {
    let sourceURL: URL
    let sourceHostname: String
    let name: String
    let subtitle: String?
    let iconURL: URL?
    let detectedFormat: SourceFeedFormat
    let compatibility: PersistedSourceCompatibility
    let apps: [PersistedSourceAppEntry]
    let dylibs: [PersistedSourceDylibEntry]
    let identifier: String?
    let descriptionText: String?
    let headerURL: URL?
    let tintColorHex: String?
    let websiteURL: URL?
    let isNSFW: Bool?
    let featuredAppIDs: [String]?
    let news: [SourceNewsItem]?

    init(_ feed: ParsedSourceFeed) {
        self.sourceURL = feed.sourceURL
        self.sourceHostname = feed.sourceHostname
        self.name = feed.name
        self.subtitle = feed.subtitle
        self.iconURL = feed.iconURL
        self.detectedFormat = feed.detectedFormat
        self.compatibility = PersistedSourceCompatibility(feed.compatibility)
        self.apps = feed.apps.map(PersistedSourceAppEntry.init)
        self.dylibs = feed.dylibs.map(PersistedSourceDylibEntry.init)
        self.identifier = feed.identifier
        self.descriptionText = feed.descriptionText
        self.headerURL = feed.headerURL
        self.tintColorHex = feed.tintColorHex
        self.websiteURL = feed.websiteURL
        self.isNSFW = feed.isNSFW
        self.featuredAppIDs = feed.featuredAppIDs
        self.news = feed.news
    }

    var model: ParsedSourceFeed {
        ParsedSourceFeed(
            sourceURL: sourceURL,
            sourceHostname: sourceHostname,
            name: name,
            subtitle: subtitle,
            iconURL: iconURL,
            detectedFormat: detectedFormat,
            compatibility: compatibility.model,
            apps: apps.map(\.model),
            dylibs: dylibs.map(\.model),
            identifier: identifier,
            descriptionText: descriptionText,
            headerURL: headerURL,
            tintColorHex: tintColorHex,
            websiteURL: websiteURL,
            isNSFW: isNSFW ?? false,
            featuredAppIDs: featuredAppIDs ?? [],
            news: news ?? []
        )
    }
}

private enum PersistedSourceCompatibility: Codable {
    case full
    case partial(skippedCount: Int, reasons: [String])
    case empty

    init(_ status: SourceCompatibilityStatus) {
        switch status {
        case .full:
            self = .full
        case .partial(let count, let reasons):
            self = .partial(skippedCount: count, reasons: reasons)
        case .empty:
            self = .empty
        }
    }

    var model: SourceCompatibilityStatus {
        switch self {
        case .full: .full
        case .partial(let count, let reasons): .partial(skippedCount: count, reasons: reasons)
        case .empty: .empty
        }
    }
}

private struct PersistedSourceAppEntry: Codable {
    let name: String
    let bundleIdentifier: String
    let version: String
    let versionDate: String?
    let sizeBytes: Int64?
    let downloadURL: URL
    let iconURL: URL?
    let developerName: String?
    let subtitle: String?
    let localizedDescription: String?
    let versionDescription: String?
    let sourceURL: URL
    let sourceHostname: String
    let sourceName: String
    let category: String?
    let tintColorHex: String?
    let minOSVersion: String?
    let screenshotURLs: [URL]?
    let versions: [SourceAppVersion]?
    let permissions: SourceAppPermissions?

    init(_ entry: SourceAppEntry) {
        self.name = entry.name
        self.bundleIdentifier = entry.bundleIdentifier
        self.version = entry.version
        self.versionDate = entry.versionDate
        self.sizeBytes = entry.sizeBytes
        self.downloadURL = entry.downloadURL
        self.iconURL = entry.iconURL
        self.developerName = entry.developerName
        self.subtitle = entry.subtitle
        self.localizedDescription = entry.localizedDescription
        self.versionDescription = entry.versionDescription
        self.sourceURL = entry.sourceURL
        self.sourceHostname = entry.sourceHostname
        self.sourceName = entry.sourceName
        self.category = entry.category
        self.tintColorHex = entry.tintColorHex
        self.minOSVersion = entry.minOSVersion
        self.screenshotURLs = entry.screenshotURLs
        self.versions = entry.versions
        self.permissions = entry.permissions
    }

    var model: SourceAppEntry {
        SourceAppEntry(
            name: name,
            bundleIdentifier: bundleIdentifier,
            version: version,
            versionDate: versionDate,
            sizeBytes: sizeBytes,
            downloadURL: downloadURL,
            iconURL: iconURL,
            developerName: developerName,
            subtitle: subtitle,
            localizedDescription: localizedDescription,
            versionDescription: versionDescription,
            sourceURL: sourceURL,
            sourceHostname: sourceHostname,
            sourceName: sourceName,
            category: category,
            tintColorHex: tintColorHex,
            minOSVersion: minOSVersion,
            screenshotURLs: screenshotURLs ?? [],
            versions: versions ?? [],
            permissions: permissions
        )
    }
}

private struct PersistedSourceDylibEntry: Codable {
    let name: String
    let version: String?
    let downloadURL: URL
    let localizedDescription: String?
    let sourceHostname: String

    init(_ entry: SourceDylibEntry) {
        self.name = entry.name
        self.version = entry.version
        self.downloadURL = entry.downloadURL
        self.localizedDescription = entry.localizedDescription
        self.sourceHostname = entry.sourceHostname
    }

    var model: SourceDylibEntry {
        SourceDylibEntry(
            name: name,
            version: version,
            downloadURL: downloadURL,
            localizedDescription: localizedDescription,
            sourceHostname: sourceHostname
        )
    }
}
