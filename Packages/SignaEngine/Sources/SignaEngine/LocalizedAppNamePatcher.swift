import Darwin
import Foundation
import SignaCore

/// Apply an explicit rename to existing localization overrides before CodeResources is sealed.
enum LocalizedAppNamePatcher {
    static func apply(
        _ name: String,
        toAppBundleAt appBundleURL: URL,
        checkCancellation: () throws -> Void = {}
    ) throws {
        try checkCancellation()
        guard try entryType(at: appBundleURL) == S_IFDIR else {
            throw SigningEngineError.preSignValidationFailed(.invalidAppBundle)
        }
        let root = appBundleURL.resolvingSymlinksInPath().standardizedFileURL
        let children = try FileManager.default.contentsOfDirectory(atPath: root.path)
        for child in children where child.lowercased().hasSuffix(".lproj") {
            try checkCancellation()
            let directory = root.appendingPathComponent(child, isDirectory: true)
            guard try entryType(at: directory, inside: root) == S_IFDIR else { continue }
            let strings = directory.appendingPathComponent("InfoPlist.strings", isDirectory: false)
            guard try entryType(at: strings, inside: root) == S_IFREG else { continue }

            let data = try Data(contentsOf: strings)
            var format = PropertyListSerialization.PropertyListFormat.xml
            guard var values = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: &format
            ) as? [String: Any],
            values["CFBundleName"] != nil || values["CFBundleDisplayName"] != nil else { continue }

            if values["CFBundleName"] != nil { values["CFBundleName"] = name }
            values["CFBundleDisplayName"] = name
            let updated = try PropertyListSerialization.data(
                fromPropertyList: values, format: format == .openStep ? .xml : format, options: 0
            )
            try updated.write(to: strings, options: .atomic)
        }
    }

    /// Inspect each component before descending, including dangling and in-bundle links.
    private static func entryType(at url: URL, inside root: URL? = nil) throws -> mode_t? {
        var status = stat()
        guard lstat(url.path, &status) == 0 else {
            if errno == ENOENT { return nil }
            throw SigningEngineError.preSignValidationFailed(.invalidAppBundle)
        }
        let type = status.st_mode & S_IFMT
        guard type != S_IFLNK else { throw SigningEngineError.preSignValidationFailed(.invalidAppBundle) }
        if let root, !url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root.path + "/") {
            throw SigningEngineError.preSignValidationFailed(.invalidAppBundle)
        }
        return type
    }
}
