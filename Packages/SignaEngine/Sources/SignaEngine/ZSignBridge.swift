import CZSign
import Foundation

public struct ZSignInvocation: Sendable, Equatable {
    public let appFolderURL: URL
    public let p12URL: URL
    public let p12Password: String
    public let mobileProvisionURL: URL
    public let bundleID: String?
    public let displayName: String?
    public let bundleVersion: String?
    public let iconURL: URL?
    public let dylibURLs: [URL]
    public let removeDylibLoadPaths: [String]
    public let weakInject: Bool
    public let removeExtensions: Bool
    public let removeWatchApp: Bool
    public let removeUISupportedDevices: Bool
    public let enableDocuments: Bool
    public let forceSign: Bool
    public let minOSVersion: String?

    public init(
        appFolderURL: URL,
        p12URL: URL,
        p12Password: String,
        mobileProvisionURL: URL,
        bundleID: String? = nil,
        displayName: String? = nil,
        bundleVersion: String? = nil,
        iconURL: URL? = nil,
        dylibURLs: [URL] = [],
        removeDylibLoadPaths: [String] = [],
        weakInject: Bool = false,
        removeExtensions: Bool = false,
        removeWatchApp: Bool = false,
        removeUISupportedDevices: Bool = false,
        enableDocuments: Bool = false,
        forceSign: Bool = true,
        minOSVersion: String? = nil
    ) {
        self.appFolderURL = appFolderURL
        self.p12URL = p12URL
        self.p12Password = p12Password
        self.mobileProvisionURL = mobileProvisionURL
        self.bundleID = bundleID
        self.displayName = displayName
        self.bundleVersion = bundleVersion
        self.iconURL = iconURL
        self.dylibURLs = dylibURLs
        self.removeDylibLoadPaths = removeDylibLoadPaths
        self.weakInject = weakInject
        self.removeExtensions = removeExtensions
        self.removeWatchApp = removeWatchApp
        self.removeUISupportedDevices = removeUISupportedDevices
        self.enableDocuments = enableDocuments
        self.forceSign = forceSign
        self.minOSVersion = minOSVersion
    }
}

public enum ZSignBridgeError: LocalizedError, Equatable {
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .failed(let message):
            message
        }
    }
}

private struct SigningProgress {
    let handler: @Sendable (Double) -> Void
}

private func reportSigningProgress(_ fraction: Double, _ context: UnsafeMutableRawPointer?) {
    context?.assumingMemoryBound(to: SigningProgress.self).pointee.handler(fraction)
}

public enum ZSignBridge {
    public static func signFolder(
        _ invocation: ZSignInvocation,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) throws {
        try signFolder(invocation, checkCancellation: nil, onProgress: onProgress)
    }

    static func signFolder(
        _ invocation: ZSignInvocation,
        checkCancellation: (() throws -> Void)?,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) throws {
        var errBuf = [CChar](repeating: 0, count: 1024)
        let rc = try NativeCancellation.run(checkCancellation) { poll, context in
            guard let onProgress else {
                return invoke(invocation, poll: poll, context: context, errBuf: &errBuf)
            }
            // zsign borrows both contexts synchronously and never stores them past this call.
            var progress = SigningProgress(handler: onProgress)
            return withUnsafeMutablePointer(to: &progress) { progressContext in
                invoke(invocation, poll: poll, context: context, progress: reportSigningProgress,
                       progressContext: progressContext, errBuf: &errBuf)
            }
        }
        if rc != 0 {
            let bytes = errBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let msg = String(decoding: bytes, as: UTF8.self)
            throw ZSignBridgeError.failed(msg.isEmpty ? "zsign failed with code \(rc)." : msg)
        }
    }

    private static func invoke(
        _ invocation: ZSignInvocation,
        poll: NativeCancellation.Callback?,
        context: UnsafeMutableRawPointer?,
        progress: SignaZSignProgressCallback? = nil,
        progressContext: UnsafeMutableRawPointer? = nil,
        errBuf: inout [CChar]
    ) -> Int32 {
        withOptionalCString(invocation.bundleID) { bundleIdPtr in
            withOptionalCString(invocation.displayName) { displayNamePtr in
                withOptionalCString(invocation.bundleVersion) { versionPtr in
                    withOptionalCString(invocation.iconURL?.path) { iconPtr in
                        withOptionalCString(invocation.minOSVersion) { minOSPtr in
                            let dupedDylibs = invocation.dylibURLs.map { strdup($0.path) }
                            defer { dupedDylibs.forEach { free($0) } }
                            let constDylibs: [UnsafePointer<CChar>?] = dupedDylibs.map { UnsafePointer($0) }

                            let dupedRemovals = invocation.removeDylibLoadPaths.map { strdup($0) }
                            defer { dupedRemovals.forEach { free($0) } }
                            let constRemovals: [UnsafePointer<CChar>?] = dupedRemovals.map { UnsafePointer($0) }

                            return invocation.appFolderURL.path.withCString { appPath in
                                invocation.p12URL.path.withCString { p12Path in
                                    invocation.p12Password.withCString { pwdPtr in
                                        invocation.mobileProvisionURL.path.withCString { provPath in
                                            constDylibs.withUnsafeBufferPointer { dylibBuf in
                                                constRemovals.withUnsafeBufferPointer { removeBuf in
                                                    var opts = SignaZSignOptions(
                                                        app_folder_path: appPath,
                                                        p12_path: p12Path,
                                                        p12_password: pwdPtr,
                                                        mobileprovision_path: provPath,
                                                        bundle_id: bundleIdPtr,
                                                        display_name: displayNamePtr,
                                                        bundle_version: versionPtr,
                                                        icon_path: iconPtr,
                                                        dylib_paths: dylibBuf.baseAddress,
                                                        dylib_count: dylibBuf.count,
                                                        remove_dylib_paths: removeBuf.baseAddress,
                                                        remove_dylib_count: removeBuf.count,
                                                        weak_inject: invocation.weakInject,
                                                        remove_extensions: invocation.removeExtensions,
                                                        remove_watch_app: invocation.removeWatchApp,
                                                        remove_ui_supported_devices: invocation.removeUISupportedDevices,
                                                        enable_documents: invocation.enableDocuments,
                                                        force_sign: invocation.forceSign,
                                                        min_os_version: minOSPtr
                                                    )
                                                    return signa_zsign_sign_folder_with_callbacks(
                                                        &opts, poll, context, progress, progressContext,
                                                        &errBuf, errBuf.count
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    public static func appleWWDRIntermediatePEM(generation: Int) -> String? {
        guard let cStr = signa_zsign_wwdr_pem_for_generation(Int32(generation)) else {
            return nil
        }
        return String(cString: cStr)
    }

    private static func withOptionalCString<R>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
        guard let value, !value.isEmpty else {
            return body(nil)
        }
        return value.withCString { body($0) }
    }
}
