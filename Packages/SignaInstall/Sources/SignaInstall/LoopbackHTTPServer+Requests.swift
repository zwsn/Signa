import Foundation
import Network

extension LoopbackHTTPServer {
    private static let maxHeaderBytes = 16 * 1024

    func receiveRequestHeaders(connection: NWConnection, buffer: Data, remoteAddress: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, self.activeConnections[ObjectIdentifier(connection)] != nil else { return }
            if let error {
                self.emitLog(
                    RequestLogEntry(
                        remoteAddress: remoteAddress,
                        method: "-",
                        path: "-",
                        userAgent: "-",
                        rangeHeader: nil,
                        statusCode: 0,
                        bytesSent: 0,
                        note: "Receive error: \(error.localizedDescription)"
                    )
                )
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }

            let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8))
            // Count the terminator but not any following bytes in the same read.
            if (headerEnd?.upperBound ?? accumulated.count) > Self.maxHeaderBytes {
                let isHead = String(decoding: accumulated.prefix(5), as: UTF8.self).uppercased() == "HEAD "
                self.sendSimpleResponse(
                    connection: connection,
                    statusCode: 431,
                    reason: "Request Header Fields Too Large",
                    body: Data("Header too large\n".utf8),
                    method: isHead ? "HEAD" : "GET"
                )
                return
            }

            if let headerEnd {
                let headerData = accumulated.subdata(in: 0..<headerEnd.lowerBound)
                self.processHTTPRequest(headerData: headerData, connection: connection, remoteAddress: remoteAddress)
                return
            }

            if isComplete {
                connection.cancel()
                return
            }

            self.receiveRequestHeaders(connection: connection, buffer: accumulated, remoteAddress: remoteAddress)
        }
    }

    private func processHTTPRequest(headerData: Data, connection: NWConnection, remoteAddress: String) {
        guard let rawHeader = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else {
            sendSimpleResponse(connection: connection, statusCode: 400, reason: "Bad Request", body: Data(), method: "GET")
            return
        }

        let lines = rawHeader.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimpleResponse(connection: connection, statusCode: 400, reason: "Bad Request", body: Data(), method: "GET")
            return
        }

        let parts = requestLine.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else {
            sendSimpleResponse(connection: connection, statusCode: 400, reason: "Bad Request", body: Data(), method: "GET")
            return
        }

        let method = parts[0].uppercased()
        let rawTarget = parts[1]
        let pathOnly = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if name == "range", headers[name] != nil {
                    // Keep repeated fields subject to our single-interval policy.
                    headers[name, default: ""] += ",\(value)"
                } else {
                    headers[name] = value
                }
            }
        }
        let userAgent = headers["user-agent"] ?? "-"
        let rangeHeader = headers["range"]

        guard method == "GET" || method == "HEAD" else {
            sendSimpleResponse(
                connection: connection,
                statusCode: 405,
                reason: "Method Not Allowed",
                body: Data("Method Not Allowed\n".utf8),
                method: method
            )
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: rawTarget,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: 405,
                    bytesSent: 0,
                    note: "Unsupported method"
                )
            )
            return
        }

        // Icons are independent responses, never part of IPA range accounting.
        if let icon, pathOnly == icon.path {
            sendSimpleResponse(
                connection: connection, statusCode: 200, reason: "OK",
                body: icon.data, method: method, contentType: "image/png"
            )
            emitLog(RequestLogEntry(
                remoteAddress: remoteAddress, method: method, path: rawTarget, userAgent: userAgent,
                rangeHeader: rangeHeader, statusCode: 200, bytesSent: method == "HEAD" ? 0 : Int64(icon.data.count),
                note: "App icon"
            ))
            return
        }

        guard pathOnly == routePath else {
            sendSimpleResponse(
                connection: connection,
                statusCode: 404,
                reason: "Not Found",
                body: Data("Not Found\n".utf8),
                method: method
            )
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: rawTarget,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: 404,
                    bytesSent: 0,
                    note: "Route mismatch (expected \(routePath))"
                )
            )
            return
        }

        guard let fileURL else {
            sendSimpleResponse(
                connection: connection,
                statusCode: 500,
                reason: "Internal Server Error",
                body: Data(),
                method: method
            )
            return
        }

        let total = fileSize
        var startByte: Int64 = 0
        var endByte: Int64 = max(total - 1, 0)
        var statusCode = 200
        var reason = "OK"
        var contentRangeHeader: String?

        if let rangeHeader, method == "GET" {
            switch parseByteRange(rangeHeader, totalSize: total) {
            case .valid(let start, let end):
                startByte = start
                endByte = end
                statusCode = 206
                reason = "Partial Content"
                contentRangeHeader = "bytes \(start)-\(end)/\(total)"
            case .invalid:
                let response = "HTTP/1.1 416 Range Not Satisfiable\r\n"
                    + "Accept-Ranges: bytes\r\n"
                    + "Content-Range: bytes */\(total)\r\n"
                    + "Content-Length: 0\r\n"
                    + "Cache-Control: no-store\r\n"
                    + "Connection: close\r\n\r\n"
                sendAndClose(connection: connection, data: Data(response.utf8))
                emitLog(
                    RequestLogEntry(
                        remoteAddress: remoteAddress,
                        method: method,
                        path: rawTarget,
                        userAgent: userAgent,
                        rangeHeader: rangeHeader,
                        statusCode: 416,
                        bytesSent: 0,
                        note: "Range not satisfiable"
                    )
                )
                return
            }
        }

        let contentLength: Int64 = total == 0 ? 0 : (endByte - startByte + 1)
        var responseHeader = "HTTP/1.1 \(statusCode) \(reason)\r\n"
            + "Content-Type: application/octet-stream\r\n"
            + "Accept-Ranges: bytes\r\n"
            + "Content-Length: \(contentLength)\r\n"
            + "Cache-Control: no-store\r\n"
            + "X-Content-Type-Options: nosniff\r\n"
            + "Connection: close\r\n"
        if let contentRangeHeader {
            responseHeader += "Content-Range: \(contentRangeHeader)\r\n"
        }
        responseHeader += "\r\n"

        if method == "HEAD" || contentLength == 0 {
            sendAndClose(connection: connection, data: Data(responseHeader.utf8))
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: rawTarget,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: statusCode,
                    bytesSent: 0,
                    note: method == "HEAD" ? "HEAD OK" : "Empty file"
                )
            )
            return
        }

        let key = ObjectIdentifier(connection)
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            activeConnections[key]?.file = handle
            try handle.seek(toOffset: UInt64(startByte))
        } catch {
            activeConnections[key]?.closeFile()
            sendSimpleResponse(
                connection: connection,
                statusCode: 500,
                reason: "Internal Server Error",
                body: Data(),
                method: method
            )
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: rawTarget,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: 500,
                    bytesSent: 0,
                    note: "File open error: \(error.localizedDescription)"
                )
            )
            return
        }

        let finalStatusCode = statusCode
        connection.send(content: Data(responseHeader.utf8), completion: .contentProcessed { [weak self, weak connection, startByte] error in
            guard let self, let connection, self.activeConnections[key] != nil else { return }
            if let error {
                self.activeConnections[key]?.closeFile()
                self.emitLog(
                    RequestLogEntry(
                        remoteAddress: remoteAddress,
                        method: method,
                        path: rawTarget,
                        userAgent: userAgent,
                        rangeHeader: rangeHeader,
                        statusCode: finalStatusCode,
                        bytesSent: 0,
                        note: "Header send error: \(error.localizedDescription)"
                    )
                )
                connection.cancel()
                return
            }

            self.streamBody(
                connection: connection,
                currentOffset: startByte,
                remaining: contentLength,
                sentSoFar: 0,
                remoteAddress: remoteAddress,
                method: method,
                path: rawTarget,
                userAgent: userAgent,
                rangeHeader: rangeHeader,
                statusCode: finalStatusCode
            )
        })
    }

    // MARK: - Non-streaming responses

    private func sendSimpleResponse(
        connection: NWConnection,
        statusCode: Int,
        reason: String,
        body: Data,
        method: String,
        contentType: String = "text/plain; charset=utf-8"
    ) {
        let header = "HTTP/1.1 \(statusCode) \(reason)\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "X-Content-Type-Options: nosniff\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n"
        var payload = Data(header.utf8)
        if method != "HEAD" {
            payload.append(body)
        }
        sendAndClose(connection: connection, data: payload)
    }

    private func sendAndClose(connection: NWConnection, data: Data) {
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Byte ranges

    private enum RangeParseResult {
        case valid(start: Int64, end: Int64)
        case invalid
    }

    private func parseByteRange(_ header: String, totalSize: Int64) -> RangeParseResult {
        guard totalSize > 0, header.prefix(6).lowercased() == "bytes=" else { return .invalid }
        let spec = header.dropFirst(6)
        guard let separator = spec.firstIndex(of: "-") else { return .invalid }
        let startText = spec[..<separator]
        let endText = spec[spec.index(after: separator)...]

        // A single interval contains only ASCII digits and one hyphen. Saturate
        // oversized decimal values: a start is unsatisfiable, an end/suffix clips.
        func position(_ text: Substring) -> Int64? {
            guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int64(text) ?? .max
        }

        if startText.isEmpty {
            guard let suffix = position(endText), suffix > 0 else { return .invalid }
            return .valid(start: max(totalSize - suffix, 0), end: totalSize - 1)
        }

        guard let start = position(startText), start < totalSize else { return .invalid }
        if endText.isEmpty { return .valid(start: start, end: totalSize - 1) }
        guard let end = position(endText), end >= start else { return .invalid }
        return .valid(start: start, end: min(end, totalSize - 1))
    }
}
