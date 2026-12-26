import Darwin
import Foundation

/// Check each directory before descending into the private, unpacked signing tree.
/// Only absent optional directories may be treated as empty.
enum BundleEntry {
    static func directoryIfPresent(_ url: URL) throws -> Bool {
        var status = stat()
        guard lstat(url.path, &status) == 0 else {
            if errno == ENOENT { return false }
            throw PreSignValidationIssue.invalidAppBundle
        }
        guard status.st_mode & S_IFMT == S_IFDIR else { throw PreSignValidationIssue.invalidAppBundle }
        return true
    }

    /// Bundle metadata names one child, not a relative path. Preserve internal
    /// framework links, but reject links that resolve outside the supplied directory.
    static func regularFile(named name: String, inside directory: URL) -> URL? {
        guard !name.isEmpty, name != ".", name != "..",
              !name.utf8.contains(0), !name.utf8.contains(UInt8(ascii: "/")) else { return nil }
        let file = directory.appendingPathComponent(name, isDirectory: false)
        var status = stat()
        guard lstat(file.path, &status) == 0 else { return nil }
        if status.st_mode & S_IFMT == S_IFREG { return file }
        guard status.st_mode & S_IFMT == S_IFLNK else { return nil }
        let resolved = file.resolvingSymlinksInPath().standardizedFileURL
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(root.path + "/"),
              lstat(resolved.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { return nil }
        return resolved
    }

    static func info(in bundle: URL) -> [String: Any]? {
        guard let file = regularFile(named: "Info.plist", inside: bundle),
              let data = try? Data(contentsOf: file) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
    }

    static func codeResources(in bundle: URL) -> URL? {
        let directory = bundle.appendingPathComponent("_CodeSignature", isDirectory: true)
        guard (try? directoryIfPresent(directory)) == true else { return nil }
        return regularFile(named: "CodeResources", inside: directory)
    }
}
