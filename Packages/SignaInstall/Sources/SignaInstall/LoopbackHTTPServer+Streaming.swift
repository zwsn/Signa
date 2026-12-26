import Foundation
import Network

/// Sorted disjoint ranges, using exclusive upper bounds. Consecutive chunks
/// extend the tail in place without sorting or rebuilding an array.
struct DeliveredRanges {
    private var ranges: [Range<Int64>] = []

    mutating func record(_ chunk: Range<Int64>) -> Int64 {
        var lower = chunk.lowerBound
        var upper = chunk.upperBound
        var limit = ranges.count
        while limit > 0, ranges[limit - 1].lowerBound > upper { limit -= 1 }
        var first = limit
        while first > 0, ranges[first - 1].upperBound >= lower {
            first -= 1
            lower = min(lower, ranges[first].lowerBound)
            upper = max(upper, ranges[first].upperBound)
        }
        if first == limit {
            ranges.insert(lower..<upper, at: first)
        } else {
            ranges[first] = lower..<upper
            if first + 1 < limit { ranges.removeSubrange((first + 1)..<limit) }
        }
        return ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }
}

extension LoopbackHTTPServer {
    private static let streamChunkBytes = 256 * 1024

    func streamBody(
        connection: NWConnection,
        currentOffset: Int64,
        remaining: Int64,
        sentSoFar: Int64,
        remoteAddress: String,
        method: String,
        path: String,
        userAgent: String,
        rangeHeader: String?,
        statusCode: Int
    ) {
        let key = ObjectIdentifier(connection)
        // A progress callback may have stopped or replaced this session.
        guard let handle = activeConnections[key]?.file else { return }
        if remaining <= 0 {
            activeConnections[key]?.closeFile()
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: path,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: statusCode,
                    bytesSent: sentSoFar,
                    note: statusCode == 206 ? "Partial stream complete" : "Stream complete"
                )
            )
            return
        }

        let toRead = Int(min(Int64(Self.streamChunkBytes), remaining))
        let chunk: Data
        do {
            chunk = try handle.read(upToCount: toRead) ?? Data()
        } catch {
            activeConnections[key]?.closeFile()
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: path,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: statusCode,
                    bytesSent: sentSoFar,
                    note: "File read error: \(error.localizedDescription)"
                )
            )
            connection.cancel()
            return
        }

        if chunk.isEmpty {
            activeConnections[key]?.closeFile()
            connection.cancel()
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: path,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: statusCode,
                    bytesSent: sentSoFar,
                    note: "Unexpected EOF"
                )
            )
            return
        }

        let chunkCount = Int64(chunk.count)
        let nextOffset = currentOffset + chunkCount
        let nextRemaining = remaining - chunkCount
        let nextSent = sentSoFar + chunkCount
        connection.send(content: chunk, completion: .contentProcessed { [weak self, weak connection] error in
            guard let self, let connection, self.activeConnections[key] != nil else { return }
            if let error {
                self.activeConnections[key]?.closeFile()
                self.emitLog(
                    RequestLogEntry(
                        remoteAddress: remoteAddress,
                        method: method,
                        path: path,
                        userAgent: userAgent,
                        rangeHeader: rangeHeader,
                        statusCode: statusCode,
                        bytesSent: sentSoFar,
                        note: "Body send error: \(error.localizedDescription)"
                    )
                )
                connection.cancel()
                return
            }
            self.recordDeliveredRange(
                start: currentOffset,
                end: nextOffset - 1,
                isFinalChunk: nextRemaining <= 0
            )
            self.streamBody(
                connection: connection,
                currentOffset: nextOffset,
                remaining: nextRemaining,
                sentSoFar: nextSent,
                remoteAddress: remoteAddress,
                method: method,
                path: path,
                userAgent: userAgent,
                rangeHeader: rangeHeader,
                statusCode: statusCode
            )
        })
    }

    private func recordDeliveredRange(start: Int64, end: Int64, isFinalChunk: Bool) {
        guard let onProgress, fileSize > 0, end >= start else { return }
        let clampedStart = max(0, start)
        let clampedEnd = min(fileSize - 1, end)
        guard clampedEnd >= clampedStart else { return }

        let uniqueBytes = deliveredRanges.record(clampedStart..<(clampedEnd + 1))
        guard uniqueBytes > lastReportedBytes else { return }

        let nowNanos = DispatchTime.now().uptimeNanoseconds
        let minIntervalNanos: UInt64 = 80_000_000
        let shouldEmit = isFinalChunk
            || uniqueBytes >= fileSize
            || lastProgressReportUptimeNanos == 0
            || nowNanos >= lastProgressReportUptimeNanos &+ minIntervalNanos
        if shouldEmit {
            lastReportedBytes = uniqueBytes
            lastProgressReportUptimeNanos = nowNanos
            onProgress(uniqueBytes, fileSize)
        }
    }
}
