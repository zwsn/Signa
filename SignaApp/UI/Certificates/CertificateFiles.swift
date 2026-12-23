import Foundation

/// Build a selection across Files providers without reading the security-scoped URLs here.
struct CertificateFiles {
    private(set) var archive: URL?
    private(set) var certificate: URL?
    private(set) var profiles: [URL] = []

    var isEmpty: Bool { archive == nil && certificate == nil && profiles.isEmpty }
    var ready: Bool { archive != nil || (certificate != nil && !profiles.isEmpty) }

    enum SelectionError: Error { case invalid }

    mutating func add(_ selection: [URL]) throws {
        guard !selection.isEmpty, selection.allSatisfy(\.isFileURL) else { throw SelectionError.invalid }
        if selection.count == 1, let url = selection.first, url.pathExtension.lowercased() == "zip" {
            self = CertificateFiles(archive: url)
            return
        }

        var updated = archive == nil ? self : CertificateFiles()
        var newCertificate: URL?
        for url in selection {
            switch url.pathExtension.lowercased() {
            case "p12", "pfx":
                guard newCertificate == nil else { throw SelectionError.invalid }
                newCertificate = url
            case "mobileprovision":
                if !updated.profiles.contains(url) { updated.profiles.append(url) }
            default:
                throw SelectionError.invalid
            }
        }
        if let newCertificate { updated.certificate = newCertificate }
        self = updated
    }
}
