import Darwin
import Foundation

/// Lexical checks only: no DNS lookups. Local OTA uses its own loopback transport.
enum RemoteHTTPSHost {
    static func isValid(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              var host = url.host, !host.isEmpty else { return false }
        if let port = url.port {
            guard (1...65535).contains(port) else { return false }
        } else {
            // Foundation also reports a nil port for an empty or overflowing field.
            let authority = url.absoluteString.utf8.dropFirst("https://".utf8.count).prefix {
                $0 != UInt8(ascii: "/") && $0 != UInt8(ascii: "?") && $0 != UInt8(ascii: "#")
            }
            if authority.contains(UInt8(ascii: ":")), authority.last != UInt8(ascii: "]") { return false }
        }

        if host.contains(":") {
            if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
            var address = in6_addr()
            guard !host.utf8.contains(0), inet_pton(AF_INET6, host, &address) == 1 else { return false }
            return withUnsafeBytes(of: address) { bytes in
                guard bytes.prefix(10).allSatisfy({ $0 == 0 }) else { return true }
                if bytes[10] == 0xff && bytes[11] == 0xff {
                    return bytes[12] != 127 && bytes.suffix(4).contains { $0 != 0 }
                }
                return !bytes.prefix(15).allSatisfy { $0 == 0 } || bytes[15] > 1
            }
        }

        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        if host.utf8.last == UInt8(ascii: "t") || host.utf8.last == UInt8(ascii: "T") {
            let name = host.lowercased()
            guard name != "localhost", !name.hasSuffix(".localhost") else { return false }
        }

        var labelLength = 0
        var endsInHyphen = false
        for byte in host.utf8 {
            switch byte {
            case UInt8(ascii: "."):
                guard labelLength > 0, !endsInHyphen else { return false }
                labelLength = 0
                continue
            case UInt8(ascii: "-"):
                guard labelLength > 0 else { return false }
                endsInHyphen = true
            case 65...90, 97...122, 48...57:
                endsInHyphen = false
            default:
                return false
            }
            labelLength += 1
            guard labelLength <= 63 else { return false }
        }
        guard labelLength > 0, !endsInHyphen else { return false }

        // inet_aton also recognizes shortened numeric addresses such as 127.1.
        if let first = host.utf8.first, (48...57).contains(first) {
            var address = in_addr()
            if inet_aton(host, &address) == 1 {
                return address.s_addr != 0 && (address.s_addr.bigEndian >> 24) != 127
            }
            if host.utf8.allSatisfy({ (48...57).contains($0) || $0 == UInt8(ascii: ".") }) { return false }
        }
        return true
    }
}
