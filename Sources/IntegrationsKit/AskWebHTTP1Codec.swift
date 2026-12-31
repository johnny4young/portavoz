import Foundation
import PortavozCore

/// Minimal strict HTTP/1.1 request encoder and bounded streaming response
/// decoder for pinned remote Web Ask connections.
internal enum AskWebHTTP1Codec {
    static let maximumHeaderBytes = 64 * 1_024
    static let maximumInterimResponses = 5

    static func encodeRequest(_ request: URLRequest, hostname: String) throws -> Data {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              isVisibleASCII(hostname),
              !hostname.isEmpty
        else {
            throw AskWebRetrievalError.transport
        }
        let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        let target = components.percentEncodedQuery.map { "\(path)?\($0)" } ?? path
        guard isVisibleASCII(target) else {
            throw AskWebRetrievalError.transport
        }

        let accept = request.value(forHTTPHeaderField: "Accept")
            ?? "text/html, application/xhtml+xml, text/plain;q=0.9"
        let userAgent = request.value(forHTTPHeaderField: "User-Agent")
            ?? "Portavoz/1.0 Web Ask"
        guard isValidHeaderValue(accept), isValidHeaderValue(userAgent) else {
            throw AskWebRetrievalError.transport
        }

        let lines = [
            "GET \(target) HTTP/1.1",
            "Host: \(hostname)",
            "Accept: \(accept)",
            "Cache-Control: no-cache",
            "User-Agent: \(userAgent)",
            "Accept-Encoding: identity",
            "Connection: close",
            "",
            ""
        ]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    private static func isVisibleASCII(_ value: String) -> Bool {
        value.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }

    private static func isValidHeaderValue(_ value: String) -> Bool {
        value.utf8.allSatisfy { byte in
            byte == 0x09 || (0x20...0x7E).contains(byte)
        }
    }
}

internal struct AskWebHTTP1ResponseDecoder {
    enum Step {
        case needMoreData
        case complete(DataEgressResponse)
    }

    private enum ChunkState {
        case sizeLine
        case data(remaining: Int)
        case dataCRLF
        case trailers
    }

    private enum Phase {
        case readingHeaders
        case readingFixedBody(remaining: Int)
        case readingChunked(ChunkState)
        case readingEOFBody
    }

    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
    private static let lineDelimiter = Data([0x0D, 0x0A])

    private let maximumBodyBytes: Int
    private var buffer = Data()
    private var totalHeaderBytes = 0
    private var totalTrailerBytes = 0
    private var totalChunkLineBytes = 0
    private var interimCount = 0
    private var phase: Phase = .readingHeaders
    private var statusCode = 0
    private var headers: [String: String] = [:]
    private var body = Data()

    init(maximumBodyBytes: Int) {
        self.maximumBodyBytes = maximumBodyBytes
    }

    mutating func append(_ chunk: Data) throws -> Step {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }
        while true {
            switch phase {
            case .readingHeaders:
                guard let step = try processHeaders() else { continue }
                return step
            case .readingFixedBody(let remaining):
                return processFixedBody(remaining: remaining)
            case .readingChunked(let state):
                guard let step = try processChunked(state) else { continue }
                return step
            case .readingEOFBody:
                try processEOFBody()
                return .needMoreData
            }
        }
    }

    mutating func finishOnEOF() throws -> DataEgressResponse {
        switch phase {
        case .readingEOFBody:
            return DataEgressResponse(data: body, statusCode: statusCode, headers: headers)
        case .readingHeaders, .readingFixedBody, .readingChunked:
            throw AskWebRetrievalError.transport
        }
    }

    private mutating func processHeaders() throws -> Step? {
        guard let range = buffer.range(of: Self.headerDelimiter) else {
            if totalHeaderBytes + buffer.count > AskWebHTTP1Codec.maximumHeaderBytes {
                throw AskWebRetrievalError.transport
            }
            return .needMoreData
        }
        let headerBytes = range.upperBound - buffer.startIndex
        totalHeaderBytes += headerBytes
        guard totalHeaderBytes <= AskWebHTTP1Codec.maximumHeaderBytes else {
            throw AskWebRetrievalError.transport
        }
        let rawBlock = buffer[buffer.startIndex..<range.lowerBound]
        buffer = Data(buffer[range.upperBound...])

        let parsed = try Self.parseHeaderBlock(rawBlock)
        if (100...199).contains(parsed.statusCode) {
            guard parsed.statusCode != 101 else {
                throw AskWebRetrievalError.transport
            }
            interimCount += 1
            guard interimCount <= AskWebHTTP1Codec.maximumInterimResponses else {
                throw AskWebRetrievalError.transport
            }
            return nil
        }
        guard (200...599).contains(parsed.statusCode) else {
            throw AskWebRetrievalError.transport
        }
        statusCode = parsed.statusCode
        headers = parsed.headers

        if statusCode == 204 || statusCode == 304 || (300...399).contains(statusCode) {
            return .complete(DataEgressResponse(data: Data(), statusCode: statusCode, headers: headers))
        }
        if parsed.isChunked {
            phase = .readingChunked(.sizeLine)
            return nil
        }
        if let contentLength = parsed.contentLength {
            guard contentLength <= maximumBodyBytes else {
                throw DataEgressGatewayError.responseTooLarge(
                    actualBytes: contentLength,
                    maximumBytes: maximumBodyBytes)
            }
            if contentLength == 0 {
                return .complete(DataEgressResponse(data: Data(), statusCode: statusCode, headers: headers))
            }
            phase = .readingFixedBody(remaining: contentLength)
            return nil
        }
        phase = .readingEOFBody
        return nil
    }

    private mutating func processFixedBody(remaining: Int) -> Step {
        let take = min(remaining, buffer.count)
        if take > 0 {
            body.append(buffer[buffer.startIndex..<(buffer.startIndex + take)])
            buffer = Data(buffer[(buffer.startIndex + take)...])
        }
        let left = remaining - take
        if left == 0 {
            return .complete(DataEgressResponse(data: body, statusCode: statusCode, headers: headers))
        }
        phase = .readingFixedBody(remaining: left)
        return .needMoreData
    }

    private mutating func processEOFBody() throws {
        guard buffer.count <= maximumBodyBytes - body.count else {
            throw DataEgressGatewayError.responseTooLarge(
                actualBytes: maximumBodyBytes + 1,
                maximumBytes: maximumBodyBytes)
        }
        if !buffer.isEmpty {
            body.append(buffer)
            buffer.removeAll(keepingCapacity: true)
        }
    }

    private mutating func processChunked(_ state: ChunkState) throws -> Step? {
        switch state {
        case .sizeLine:
            guard let range = buffer.range(of: Self.lineDelimiter) else {
                guard totalChunkLineBytes + buffer.count <= AskWebHTTP1Codec.maximumHeaderBytes else {
                    throw AskWebRetrievalError.transport
                }
                return .needMoreData
            }
            let lineBytes = range.upperBound - buffer.startIndex
            totalChunkLineBytes += lineBytes
            guard totalChunkLineBytes <= AskWebHTTP1Codec.maximumHeaderBytes else {
                throw AskWebRetrievalError.transport
            }
            let sizeBytes = buffer[buffer.startIndex..<range.lowerBound]
            buffer = Data(buffer[range.upperBound...])
            let chunkSize = try Self.parseChunkSize(sizeBytes)
            if chunkSize == 0 {
                phase = .readingChunked(.trailers)
                return nil
            }
            guard chunkSize <= maximumBodyBytes - body.count else {
                throw DataEgressGatewayError.responseTooLarge(
                    actualBytes: maximumBodyBytes + 1,
                    maximumBytes: maximumBodyBytes)
            }
            phase = .readingChunked(.data(remaining: chunkSize))
            return nil
        case .data(let remaining):
            let take = min(remaining, buffer.count)
            if take == 0 { return .needMoreData }
            body.append(buffer[buffer.startIndex..<(buffer.startIndex + take)])
            buffer = Data(buffer[(buffer.startIndex + take)...])
            let left = remaining - take
            phase = .readingChunked(left == 0 ? .dataCRLF : .data(remaining: left))
            return nil
        case .dataCRLF:
            guard buffer.count >= 2 else { return .needMoreData }
            let start = buffer.startIndex
            guard buffer[start] == 0x0D, buffer[start + 1] == 0x0A else {
                throw AskWebRetrievalError.transport
            }
            buffer = Data(buffer[(start + 2)...])
            phase = .readingChunked(.sizeLine)
            return nil
        case .trailers:
            return try processTrailers()
        }
    }

    private mutating func processTrailers() throws -> Step {
        if buffer.count >= 2 {
            let start = buffer.startIndex
            if buffer[start] == 0x0D, buffer[start + 1] == 0x0A {
                buffer = Data(buffer[(start + 2)...])
                return .complete(DataEgressResponse(data: body, statusCode: statusCode, headers: headers))
            }
        }
        guard let range = buffer.range(of: Self.headerDelimiter) else {
            if totalTrailerBytes + buffer.count > AskWebHTTP1Codec.maximumHeaderBytes {
                throw AskWebRetrievalError.transport
            }
            return .needMoreData
        }
        totalTrailerBytes += range.upperBound - buffer.startIndex
        guard totalTrailerBytes <= AskWebHTTP1Codec.maximumHeaderBytes else {
            throw AskWebRetrievalError.transport
        }
        let rawTrailers = buffer[buffer.startIndex..<range.lowerBound]
        buffer = Data(buffer[range.upperBound...])
        try Self.validateHeaderLines(Self.splitCRLF(rawTrailers))
        return .complete(DataEgressResponse(data: body, statusCode: statusCode, headers: headers))
    }
}

private extension AskWebHTTP1ResponseDecoder {
    struct ParsedHeaderBlock {
        let statusCode: Int
        let headers: [String: String]
        let isChunked: Bool
        let contentLength: Int?
    }

    static func parseHeaderBlock(_ raw: Data.SubSequence) throws -> ParsedHeaderBlock {
        let lines = try splitCRLF(raw)
        guard let statusLine = lines.first else {
            throw AskWebRetrievalError.transport
        }
        let statusCode = try parseStatusLine(statusLine)
        let rawHeaders = try validateHeaderLines(Array(lines.dropFirst()))

        var normalized: [String: String] = [:]
        var transferEncodings: [String] = []
        var contentLengths: [String] = []
        var contentEncodings: [String] = []

        for (key, value) in rawHeaders {
            if key == "transfer-encoding" {
                transferEncodings.append(value)
            } else if key == "content-length" {
                contentLengths.append(value)
            } else if key == "content-encoding" {
                contentEncodings.append(value)
            }
            normalized[key] = value
        }

        try validateContentEncodings(contentEncodings)
        guard transferEncodings.isEmpty || contentLengths.isEmpty else {
            throw AskWebRetrievalError.transport
        }
        let isChunked = try parseTransferEncoding(transferEncodings)
        let contentLength = try parseContentLengths(contentLengths)
        return ParsedHeaderBlock(
            statusCode: statusCode,
            headers: normalized,
            isChunked: isChunked,
            contentLength: contentLength)
    }

    static func splitCRLF(_ raw: Data.SubSequence) throws -> [String] {
        guard let text = String(data: Data(raw), encoding: .isoLatin1) else {
            throw AskWebRetrievalError.transport
        }
        let lines = text.components(separatedBy: "\r\n")
        for line in lines where line.contains("\r") || line.contains("\n") {
            throw AskWebRetrievalError.transport
        }
        return lines
    }

    static func parseStatusLine(_ line: String) throws -> Int {
        guard line.hasPrefix("HTTP/1.1 ") || line.hasPrefix("HTTP/1.0 ") else {
            throw AskWebRetrievalError.transport
        }
        let remainder = line.dropFirst(9)
        let codePart = remainder.prefix(3)
        guard codePart.count == 3,
              codePart.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              let code = Int(codePart)
        else {
            throw AskWebRetrievalError.transport
        }
        let afterCode = remainder.dropFirst(3)
        guard afterCode.isEmpty || afterCode.hasPrefix(" ") else {
            throw AskWebRetrievalError.transport
        }
        return code
    }

    @discardableResult
    static func validateHeaderLines(_ lines: [String]) throws -> [(String, String)] {
        var parsed: [(String, String)] = []
        parsed.reserveCapacity(lines.count)
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else {
                throw AskWebRetrievalError.transport
            }
            let rawName = line[..<colon]
            guard !rawName.isEmpty, isToken(rawName) else {
                throw AskWebRetrievalError.transport
            }
            let rawValue = line[line.index(after: colon)...]
            guard rawValue.utf8.allSatisfy({ $0 == 0x09 || (0x20...0x7E).contains($0) || $0 >= 0x80 }) else {
                throw AskWebRetrievalError.transport
            }
            let key = rawName.lowercased()
            let value = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            parsed.append((key, value))
        }
        return parsed
    }

    static func isToken(_ text: Substring) -> Bool {
        text.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte)
                || (0x41...0x5A).contains(byte)
                || (0x61...0x7A).contains(byte)
                || "!#$%&'*+-.^_`|~".utf8.contains(byte)
        }
    }

    static func validateContentEncodings(_ values: [String]) throws {
        for raw in values {
            let encodings = raw.split(separator: ",").map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).lowercased()
            }
            for encoding in encodings where !encoding.isEmpty && encoding != "identity" {
                throw AskWebRetrievalError.transport
            }
        }
    }

    static func parseTransferEncoding(_ values: [String]) throws -> Bool {
        guard !values.isEmpty else { return false }
        let parts = values.flatMap { raw in
            raw.split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).lowercased()
            }
        }
        guard parts.count == 1, parts[0] == "chunked" else {
            throw AskWebRetrievalError.transport
        }
        return true
    }

    static func parseContentLengths(_ values: [String]) throws -> Int? {
        guard !values.isEmpty else { return nil }
        var resolved: Int?
        for raw in values {
            let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            }
            for part in parts {
                guard !part.isEmpty,
                      part.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
                      let value = Int(part)
                else {
                    throw AskWebRetrievalError.transport
                }
                if let existing = resolved, existing != value {
                    throw AskWebRetrievalError.transport
                }
                resolved = value
            }
        }
        return resolved
    }

    static func parseChunkSize(_ raw: Data.SubSequence) throws -> Int {
        guard raw.allSatisfy({ $0 == 0x09 || (0x20...0x7E).contains($0) }),
              let line = String(data: Data(raw), encoding: .ascii)
        else {
            throw AskWebRetrievalError.transport
        }
        let hexPart = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard !hexPart.isEmpty else {
            throw AskWebRetrievalError.transport
        }
        var value = 0
        for byte in hexPart.utf8 {
            let digit: Int
            if (0x30...0x39).contains(byte) {
                digit = Int(byte - 0x30)
            } else if (0x41...0x46).contains(byte) {
                digit = Int(byte - 0x41 + 10)
            } else if (0x61...0x66).contains(byte) {
                digit = Int(byte - 0x61 + 10)
            } else {
                throw AskWebRetrievalError.transport
            }
            let (shifted, shiftOverflow) = value.multipliedReportingOverflow(by: 16)
            let (added, addOverflow) = shifted.addingReportingOverflow(digit)
            guard !shiftOverflow, !addOverflow else {
                throw AskWebRetrievalError.transport
            }
            value = added
        }
        return value
    }
}
