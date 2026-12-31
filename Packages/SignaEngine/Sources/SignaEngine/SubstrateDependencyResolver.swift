import Darwin
import Foundation
import SignaCore

/// Detects Substrate/ElleKit/Substitute/libhooker dependencies inside injected `.dylib` files,
/// reuses an existing runtime in the target app bundle (or copies Signa's bundled `libSignaSubstrate.dylib`),
/// and rewrites load paths on temporary copies so the user's original `.dylib` files stay untouched.
enum SubstrateDependencyResolver {
    static let bundledShimFileName = "libSignaSubstrate.dylib"

    private static let recognizedPrefixes: [String] = [
        "/library/frameworks/",
        "/usr/lib/",
        "/usr/local/lib/",
        "/var/jb/library/frameworks/",
        "/var/jb/usr/lib/",
        "/var/jb/usr/local/lib/",
        "@rpath/",
        "@loader_path/",
        "@executable_path/",
    ]

    private static let providedDylibNames: Set<String> = [
        "libsubstrate.dylib",
        "libsignasubstrate.dylib",
        "libellekit.dylib",
        "libsubstitute.dylib",
        "libhooker.dylib",
    ]

    private static let frameworkSuffixes: [String] = [
        "cydiasubstrate.framework/cydiasubstrate",
        "ellekit.framework/ellekit",
    ]

    static func isSubstrateDependencyPath(_ loadPath: String) -> Bool {
        let lower = loadPath.lowercased()
        guard !lower.isEmpty, !lower.hasPrefix("/system/library/") else { return false }
        guard recognizedPrefixes.contains(where: { lower.hasPrefix($0) }) else { return false }

        if frameworkSuffixes.contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        let fileName = (lower as NSString).lastPathComponent
        return providedDylibNames.contains(fileName)
    }

    static func prepareInjectedDylibs(
        _ dylibURLs: [URL],
        forAppBundleAt appBundleURL: URL,
        workDir: URL,
        substrateShimProvider: () -> URL?,
        checkCancellation: () throws -> Void = {}
    ) throws -> [URL] {
        guard !dylibURLs.isEmpty else { return [] }

        var dependentIndices = Set<Int>()
        for (index, url) in dylibURLs.enumerated() {
            try checkCancellation()
            let dependencies = try MachODylibDependencyRewriter.listDependencies(at: url)
            if dependencies.contains(where: isSubstrateDependencyPath) {
                dependentIndices.insert(index)
            }
        }

        // Self-contained plugins pay zero overhead and add nothing to Frameworks/.
        guard !dependentIndices.isEmpty else { return dylibURLs }

        try checkCancellation()
        let targetLoadPath = try resolveRuntimeLoadPath(
            selectedDylibURLs: dylibURLs,
            appBundleURL: appBundleURL,
            substrateShimProvider: substrateShimProvider
        )

        let fm = FileManager.default
        let patchedDir = workDir.appendingPathComponent("patched-dylibs", isDirectory: true)
        try fm.createDirectory(at: patchedDir, withIntermediateDirectories: true)

        var resolved = dylibURLs
        for index in dependentIndices.sorted() {
            try checkCancellation()
            let originalURL = dylibURLs[index]
            let destURL = patchedDir.appendingPathComponent(originalURL.lastPathComponent, isDirectory: false)
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.copyItem(at: originalURL, to: destURL)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destURL.path)
            _ = try MachODylibDependencyRewriter.rewriteDependencies(at: destURL) { loadPath in
                isSubstrateDependencyPath(loadPath) ? targetLoadPath : nil
            }
            resolved[index] = destURL
        }

        return resolved
    }

    private static func resolveRuntimeLoadPath(
        selectedDylibURLs: [URL],
        appBundleURL: URL,
        substrateShimProvider: () -> URL?
    ) throws -> String {
        // 1. Prefer a Substrate/ElleKit/Substitute runtime explicitly selected by the user.
        for url in selectedDylibURLs {
            if providedDylibNames.contains(url.lastPathComponent.lowercased()) {
                return "@executable_path/\(url.lastPathComponent)"
            }
        }

        // 2. Reuse any existing runtime already embedded inside App.app/Frameworks/.
        let bundleRoot = appBundleURL.resolvingSymlinksInPath().standardizedFileURL
        let frameworksURL = bundleRoot.appendingPathComponent("Frameworks", isDirectory: true)
        let hasFrameworks = try directoryIfPresent(at: frameworksURL, inside: bundleRoot)
        if hasFrameworks {
            if let path = existingFrameworkExecutablePath(
                name: "CydiaSubstrate.framework",
                fallbackExecutable: "CydiaSubstrate",
                in: frameworksURL,
                inside: bundleRoot
            ) {
                return path
            }
            for dylibName in ["libsubstrate.dylib", bundledShimFileName] {
                if regularFile(named: dylibName, inside: frameworksURL, bundleRoot: bundleRoot) != nil {
                    return "@executable_path/Frameworks/\(dylibName)"
                }
            }
            if let path = existingFrameworkExecutablePath(
                name: "ElleKit.framework",
                fallbackExecutable: "ElleKit",
                in: frameworksURL,
                inside: bundleRoot
            ) {
                return path
            }
            if regularFile(named: "libellekit.dylib", inside: frameworksURL, bundleRoot: bundleRoot) != nil {
                return "@executable_path/Frameworks/libellekit.dylib"
            }
        }

        // 3. Copy Signa's clean-room source-built libSignaSubstrate.dylib into Frameworks/.
        guard let shimURL = substrateShimProvider(), isReadableRegularFile(at: shimURL) else {
            throw SigningEngineError.failed(
                "Bundled Substrate compatibility runtime (libSignaSubstrate.dylib) is missing or unreadable."
            )
        }

        let fm = FileManager.default
        if !hasFrameworks {
            try fm.createDirectory(at: frameworksURL, withIntermediateDirectories: true)
        }
        let targetURL = frameworksURL.appendingPathComponent(bundledShimFileName, isDirectory: false)
        let shimData = try Data(contentsOf: shimURL)
        try shimData.write(to: targetURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: targetURL.path)
        return "@executable_path/Frameworks/\(bundledShimFileName)"
    }

    private static func existingFrameworkExecutablePath(
        name frameworkName: String,
        fallbackExecutable: String,
        in frameworksURL: URL,
        inside bundleRoot: URL
    ) -> String? {
        let frameworkURL = frameworksURL.appendingPathComponent(frameworkName, isDirectory: true)
        guard (try? directoryIfPresent(at: frameworkURL, inside: bundleRoot)) == true else { return nil }
        let plist = infoPlist(in: frameworkURL, inside: bundleRoot)
        let configured = (plist?["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let executableName = configured.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackExecutable
        guard regularFile(named: executableName, inside: frameworkURL, bundleRoot: bundleRoot) != nil else { return nil }
        return "@executable_path/Frameworks/\(frameworkName)/\(executableName)"
    }

    private static func directoryIfPresent(at url: URL, inside root: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw SigningEngineError.preSignValidationFailed(.invalidAppBundle)
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            throw SigningEngineError.preSignValidationFailed(.invalidAppBundle)
        }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard resolved == root.path || resolved.hasPrefix(prefix) else {
            throw SigningEngineError.preSignValidationFailed(.invalidAppBundle)
        }
        return true
    }

    private static func infoPlist(in directory: URL, inside bundleRoot: URL) -> [String: Any]? {
        guard let plistURL = regularFile(named: "Info.plist", inside: directory, bundleRoot: bundleRoot),
              let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return plist
    }

    private static func regularFile(named relativePath: String, inside directory: URL, bundleRoot: URL) -> URL? {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\0") else {
            return nil
        }
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        var current = directory
        for (idx, part) in parts.enumerated() {
            current.appendPathComponent(String(part), isDirectory: idx < parts.count - 1)
            var info = stat()
            guard lstat(current.path, &info) == 0 else { return nil }
            let mode = info.st_mode & S_IFMT
            if idx < parts.count - 1 {
                guard mode == S_IFDIR else { return nil }
            } else {
                guard mode == S_IFREG else { return nil }
            }
        }
        let resolved = current.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = bundleRoot.path.hasSuffix("/") ? bundleRoot.path : bundleRoot.path + "/"
        guard resolved.hasPrefix(prefix) else { return nil }
        return current
    }

    private static func isReadableRegularFile(at url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return false
        }
        return FileManager.default.isReadableFile(atPath: url.path)
    }
}
