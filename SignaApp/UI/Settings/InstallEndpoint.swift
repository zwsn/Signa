import Foundation
import SignaCore

enum InstallEndpoint {
    /// The manifest worker is an HTTPS base, not a share link. Use the same
    /// gate for Test Connection, install eligibility and the actual handoff.
    static func validated(_ raw: String) -> URL? {
        guard let url = try? UniversalSourceParser.validateHTTPSURL(raw),
              url.query == nil, url.fragment == nil, (1...65535).contains(url.port ?? 443)
        else { return nil }
        return url
    }
}
