import Foundation
import PortavozCore
import StorageKit

/// Streams `.portavoz` v2 archives as uncompressed (store-mode) ZIP containers
/// with `meeting.json` plus raw binary audio entries (`audio/<channel>.<ext>`),
/// keeping peak memory bounded by the chunk size instead of base64-encoding
/// gigabytes of WAV/CAF audio in RAM. Legacy v1 JSON bundles remain readable
/// up to a bounded size limit.
public enum MeetingBundleArchive {
    public struct SourceAudioFile: Equatable, Sendable {
        public let name: String
        public let fileExtension: String
        public let sourceURL: URL

        public init(name: String, fileExtension: String, sourceURL: URL) {
            self.name = name
            self.fileExtension = fileExtension
            self.sourceURL = sourceURL
        }
    }

    public struct ExtractedAudioFile: Equatable, Sendable {
        public let name: String
        public let fileExtension: String
        public let fileURL: URL

        public init(name: String, fileExtension: String, fileURL: URL) {
            self.name = name
            self.fileExtension = fileExtension
            self.fileURL = fileURL
        }
    }

    public struct ReadResult: Sendable {
        public let bundle: MeetingBundle
        public let extractedAudio: [ExtractedAudioFile]
    }

    public static let chunkSize = 64 * 1024
    /// Decoding base64 JSON holds the file and its audio in memory. Released
    /// versions wrote these files without a limit, so only this Mac's memory
    /// bounds reading them back.
    public static let defaultLegacyMaxBytes = ProcessInfo.processInfo.physicalMemory / 2
    public static let maxMetadataBytes: UInt64 = 32 * 1024 * 1024

    private static let localHeaderSignature: UInt32 = 0x0403_4B50
    private static let centralHeaderSignature: UInt32 = 0x0201_4B50
    private static let endOfCentralDirectorySignature: UInt32 = 0x0605_4B50
    private static let maxUncompressedEntryBytes = UInt64(UInt32.max)

    /// True when the file begins with the PKZIP local-header magic bytes.
    public static func isV2Archive(at url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let magic = try handle.read(upToCount: 4) ?? Data()
        return magic.count == 4 && readUInt32LE(magic, at: 0) == localHeaderSignature
    }

    /// Streams `bundle` metadata and raw audio files into a store-mode ZIP v2
    /// archive at `destinationURL`, using an atomic mode-`0600` stage file.
    public static func writeV2(
        bundle: MeetingBundle,
        audioFiles: [SourceAudioFile],
        to destinationURL: URL
    ) throws {
        let manager = FileManager.default
        let parent = destinationURL.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)

        let (manifest, validatedAudio) = try prepareAudioEntries(audioFiles, manager: manager)
        var v2Bundle = bundle
        v2Bundle.formatVersion = MeetingBundle.archiveFormatVersion
        v2Bundle.audioFiles = nil
        v2Bundle.audioManifest = manifest.isEmpty ? nil : manifest
        let metadataData = try v2Bundle.encoded()
        guard UInt64(metadataData.count) <= maxMetadataBytes else {
            throw MeetingBundle.BundleError.unreadableArchive("bundle metadata exceeds size limit")
        }

        let stageURL = parent.appendingPathComponent(".\(UUID().uuidString).portavoz.tmp")
        guard manager.createFile(
            atPath: stageURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600])
        else {
            throw MeetingBundle.BundleError.unreadableArchive("could not create staging archive")
        }
        defer { try? manager.removeItem(at: stageURL) }

        try writeStagedArchive(
            metadataData: metadataData,
            audio: validatedAudio,
            to: stageURL)

        if manager.fileExists(atPath: destinationURL.path) {
            _ = try manager.replaceItemAt(destinationURL, withItemAt: stageURL)
        } else {
            try manager.moveItem(at: stageURL, to: destinationURL)
        }
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
    }

    /// Reads either a v2 streaming archive or a legacy v1 JSON bundle.
    /// When `stagingDirectory` is provided, binary audio is streamed directly
    /// onto disk without holding full audio files in memory.
    public static func readBundle(
        from sourceURL: URL,
        extractAudioTo stagingDirectory: URL? = nil,
        maxLegacyBytes: UInt64 = defaultLegacyMaxBytes
    ) throws -> ReadResult {
        if try isV2Archive(at: sourceURL) {
            return try readV2(from: sourceURL, extractAudioTo: stagingDirectory)
        }
        let resolvedURL = sourceURL.resolvingSymlinksInPath()
        let attributes = try FileManager.default.attributesOfItem(atPath: resolvedURL.path)
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        guard size <= maxLegacyBytes else {
            throw MeetingBundle.BundleError.legacyBundleTooLarge(bytes: size, limit: maxLegacyBytes)
        }
        let data = try Data(contentsOf: resolvedURL, options: .mappedIfSafe)
        let bundle = try MeetingBundle.decode(data)
        return ReadResult(bundle: bundle, extractedAudio: [])
    }

    // MARK: - v2 ZIP reader

    private struct CentralDirectoryRecord {
        let name: String
        let crc32: UInt32
        let size: UInt32
        let localHeaderOffset: UInt32
    }

    private static func readV2(
        from sourceURL: URL,
        extractAudioTo stagingDirectory: URL?
    ) throws -> ReadResult {
        let handle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        let entries = try parseCentralDirectory(handle: handle, fileSize: fileSize)
        var entriesByName: [String: CentralDirectoryRecord] = [:]
        for entry in entries {
            guard entriesByName[entry.name] == nil else {
                throw MeetingBundle.BundleError.unreadableArchive("duplicate entry name")
            }
            entriesByName[entry.name] = entry
        }

        guard let metadataEntry = entriesByName["meeting.json"] else {
            throw MeetingBundle.BundleError.unreadableArchive("missing meeting.json")
        }
        guard UInt64(metadataEntry.size) <= maxMetadataBytes else {
            throw MeetingBundle.BundleError.unreadableArchive("meeting.json exceeds size limit")
        }
        let metadataData = try readEntryBytes(metadataEntry, from: handle)
        let bundle = try MeetingBundle.decode(metadataData)

        guard let stagingDirectory, let manifest = bundle.audioManifest, !manifest.isEmpty else {
            return ReadResult(bundle: bundle, extractedAudio: [])
        }
        let manager = FileManager.default
        try manager.createDirectory(
            at: stagingDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])

        var extracted: [ExtractedAudioFile] = []
        var seenManifestPaths: Set<String> = []
        do {
            for item in manifest {
                let normalizedName = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let normalizedExt = item.fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let expectedPath = "audio/\(normalizedName).\(normalizedExt)"
                guard isSafeAudioEntryPath(item.entryPath),
                      item.entryPath == expectedPath,
                      seenManifestPaths.insert(item.entryPath).inserted,
                      let entry = entriesByName[item.entryPath],
                      item.byteCount == UInt64(entry.size)
                else {
                    throw MeetingBundle.BundleError.unreadableArchive("invalid audio entry \(item.entryPath)")
                }
                let fileURL = stagingDirectory.appendingPathComponent(
                    "\(normalizedName).\(normalizedExt)")
                try extractEntry(entry, from: handle, to: fileURL)
                extracted.append(ExtractedAudioFile(
                    name: normalizedName,
                    fileExtension: normalizedExt,
                    fileURL: fileURL))
            }
        } catch {
            for file in extracted { try? manager.removeItem(at: file.fileURL) }
            throw error
        }
        return ReadResult(bundle: bundle, extractedAudio: extracted)
    }
}

// MARK: - ZIP helpers

private extension MeetingBundleArchive {
    /// 1 January 1980. Zero would be month 0, which is not a date.
    static let firstDOSDate: UInt16 = 0x0021

    struct ValidatedAudioItem {
        let entryPath: String
        let file: SourceAudioFile
        let size: UInt64
    }

    static func prepareAudioEntries(
        _ audioFiles: [SourceAudioFile],
        manager: FileManager
    ) throws -> ([MeetingBundle.AudioManifestEntry], [ValidatedAudioItem]) {
        var manifest: [MeetingBundle.AudioManifestEntry] = []
        var validated: [ValidatedAudioItem] = []
        for file in audioFiles {
            let normalizedName = file.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normalizedExt = file.fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard normalizedName == AudioChannel.system.rawValue
                || normalizedName == AudioChannel.microphone.rawValue,
                MeetingAudioLayout.channelExtensions.contains(normalizedExt)
            else {
                throw MeetingBundle.BundleError.unreadableArchive("unsupported audio attachment")
            }
            let resolvedURL = file.sourceURL.resolvingSymlinksInPath()
            let attributes = try manager.attributesOfItem(atPath: resolvedURL.path)
            let byteCount = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            guard byteCount <= maxUncompressedEntryBytes else {
                throw MeetingBundle.BundleError.audioTooLarge
            }
            let entryPath = "audio/\(normalizedName).\(normalizedExt)"
            manifest.append(MeetingBundle.AudioManifestEntry(
                name: normalizedName,
                fileExtension: normalizedExt,
                entryPath: entryPath,
                byteCount: byteCount))
            validated.append(ValidatedAudioItem(entryPath: entryPath, file: file, size: byteCount))
        }
        let totalAudio = validated.reduce(UInt64(0)) { $0 &+ $1.size }
        guard totalAudio < maxUncompressedEntryBytes - maxMetadataBytes else {
            throw MeetingBundle.BundleError.audioTooLarge
        }
        return (manifest, validated)
    }

    static func writeStagedArchive(
        metadataData: Data,
        audio: [ValidatedAudioItem],
        to stageURL: URL
    ) throws {
        let writer = try FileHandle(forWritingTo: stageURL)
        var records: [CentralDirectoryRecord] = []
        var offset: UInt64 = 0
        do {
            records.append(try writeDataEntry(
                name: "meeting.json", data: metadataData, to: writer, offset: &offset))
            for item in audio {
                records.append(try writeStreamedFileEntry(
                    name: item.entryPath,
                    sourceURL: item.file.sourceURL,
                    expectedSize: item.size,
                    to: writer,
                    offset: &offset))
            }
            try writeCentralDirectory(records: records, offset: offset, to: writer)
            try writer.close()
        } catch {
            try? writer.close()
            throw error
        }
    }

    private static func isSafeAudioEntryPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "audio" else { return false }
        let filename = String(parts[1])
        guard !filename.isEmpty,
              filename != ".",
              filename != "..",
              !filename.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else { return false }
        let dotParts = filename.split(separator: ".", omittingEmptySubsequences: false)
        guard dotParts.count == 2 else { return false }
        let stem = String(dotParts[0]).lowercased()
        let ext = String(dotParts[1]).lowercased()
        return (stem == AudioChannel.system.rawValue || stem == AudioChannel.microphone.rawValue)
            && MeetingAudioLayout.channelExtensions.contains(ext)
    }

    private static func parseCentralDirectory(
        handle: FileHandle,
        fileSize: UInt64
    ) throws -> [CentralDirectoryRecord] {
        let (entryCount, cdSize, cdOffset) = try locateCentralDirectory(
            handle: handle, fileSize: fileSize)
        try handle.seek(toOffset: cdOffset)
        let cdData = try handle.read(upToCount: Int(cdSize)) ?? Data()
        var cursor = 0
        var records: [CentralDirectoryRecord] = []
        records.reserveCapacity(entryCount)
        for _ in 0..<entryCount {
            let (record, nextCursor) = try parseCentralDirectoryEntry(cdData, at: cursor)
            records.append(record)
            cursor = nextCursor
        }
        return records
    }

    private static func locateCentralDirectory(
        handle: FileHandle,
        fileSize: UInt64
    ) throws -> (entryCount: Int, cdSize: UInt64, cdOffset: UInt64) {
        guard fileSize >= 22 else {
            throw MeetingBundle.BundleError.unreadableArchive("truncated archive")
        }
        let tailLength = min(fileSize, 65_557)
        try handle.seek(toOffset: fileSize - tailLength)
        let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()
        var eocdIndex: Int?
        var idx = tail.count - 22
        while idx >= 0 {
            if readUInt32LE(tail, at: idx) == endOfCentralDirectorySignature {
                eocdIndex = idx
                break
            }
            idx -= 1
        }
        guard let eocd = eocdIndex else {
            throw MeetingBundle.BundleError.unreadableArchive("missing central directory")
        }
        let entryCount = Int(readUInt16LE(tail, at: eocd + 10))
        let cdSize = UInt64(readUInt32LE(tail, at: eocd + 12))
        let cdOffset = UInt64(readUInt32LE(tail, at: eocd + 16))
        guard cdOffset + cdSize <= fileSize, cdSize <= maxMetadataBytes else {
            throw MeetingBundle.BundleError.unreadableArchive("corrupt central directory bounds")
        }
        return (entryCount, cdSize, cdOffset)
    }

    private static func parseCentralDirectoryEntry(
        _ cdData: Data,
        at cursor: Int
    ) throws -> (CentralDirectoryRecord, Int) {
        guard cursor + 46 <= cdData.count,
              readUInt32LE(cdData, at: cursor) == centralHeaderSignature
        else {
            throw MeetingBundle.BundleError.unreadableArchive("corrupt central directory entry")
        }
        let method = readUInt16LE(cdData, at: cursor + 10)
        guard method == 0 else {
            throw MeetingBundle.BundleError.unreadableArchive("unsupported compression method \(method)")
        }
        let crc = readUInt32LE(cdData, at: cursor + 16)
        let compSize = readUInt32LE(cdData, at: cursor + 20)
        let uncompSize = readUInt32LE(cdData, at: cursor + 24)
        guard compSize == uncompSize else {
            throw MeetingBundle.BundleError.unreadableArchive("mismatched entry sizes")
        }
        let nameLength = Int(readUInt16LE(cdData, at: cursor + 28))
        let extraLength = Int(readUInt16LE(cdData, at: cursor + 30))
        let commentLength = Int(readUInt16LE(cdData, at: cursor + 32))
        let localOffset = readUInt32LE(cdData, at: cursor + 42)
        let nameStart = cursor + 46
        let nameEnd = nameStart + nameLength
        guard nameEnd + extraLength + commentLength <= cdData.count,
              let name = String(data: cdData[nameStart..<nameEnd], encoding: .utf8)
        else {
            throw MeetingBundle.BundleError.unreadableArchive("invalid entry name")
        }
        let record = CentralDirectoryRecord(
            name: name, crc32: crc, size: uncompSize, localHeaderOffset: localOffset)
        return (record, nameEnd + extraLength + commentLength)
    }

    private static func seekToEntryData(_ entry: CentralDirectoryRecord, in handle: FileHandle) throws {
        try handle.seek(toOffset: UInt64(entry.localHeaderOffset))
        let header = try handle.read(upToCount: 30) ?? Data()
        guard header.count == 30, readUInt32LE(header, at: 0) == localHeaderSignature else {
            throw MeetingBundle.BundleError.unreadableArchive("corrupt local header")
        }
        let nameLen = UInt64(readUInt16LE(header, at: 26))
        let extraLen = UInt64(readUInt16LE(header, at: 28))
        try handle.seek(toOffset: UInt64(entry.localHeaderOffset) + 30 + nameLen + extraLen)
    }

    private static func readEntryBytes(_ entry: CentralDirectoryRecord, from handle: FileHandle) throws -> Data {
        try seekToEntryData(entry, in: handle)
        let data = try handle.read(upToCount: Int(entry.size)) ?? Data()
        guard data.count == Int(entry.size), CRC32.compute(data) == entry.crc32 else {
            throw MeetingBundle.BundleError.unreadableArchive("checksum mismatch for \(entry.name)")
        }
        return data
    }

    private static func extractEntry(
        _ entry: CentralDirectoryRecord,
        from handle: FileHandle,
        to destinationURL: URL
    ) throws {
        try seekToEntryData(entry, in: handle)
        let manager = FileManager.default
        guard manager.createFile(
            atPath: destinationURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600])
        else {
            throw MeetingBundle.BundleError.unreadableArchive("could not stage extracted audio")
        }
        let writer = try FileHandle(forWritingTo: destinationURL)
        var crc: UInt32 = 0xFFFF_FFFF
        var remaining = UInt64(entry.size)
        do {
            while remaining > 0 {
                let bytesRead = try autoreleasepool { () -> UInt64 in
                    let toRead = Int(min(UInt64(chunkSize), remaining))
                    guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                        throw MeetingBundle.BundleError.unreadableArchive("truncated entry \(entry.name)")
                    }
                    crc = CRC32.update(crc, with: chunk)
                    try writer.write(contentsOf: chunk)
                    return UInt64(chunk.count)
                }
                remaining -= bytesRead
            }
            try writer.close()
        } catch {
            try? writer.close()
            try? manager.removeItem(at: destinationURL)
            throw error
        }
        guard (crc ^ 0xFFFF_FFFF) == entry.crc32 else {
            try? manager.removeItem(at: destinationURL)
            throw MeetingBundle.BundleError.unreadableArchive("checksum mismatch for \(entry.name)")
        }
    }

    // MARK: - v2 ZIP writer

    private static func writeDataEntry(
        name: String,
        data: Data,
        to writer: FileHandle,
        offset: inout UInt64
    ) throws -> CentralDirectoryRecord {
        guard UInt64(data.count) <= maxUncompressedEntryBytes,
              offset <= maxUncompressedEntryBytes else {
            throw MeetingBundle.BundleError.unreadableArchive("archive exceeds 4 GiB ZIP32 limit")
        }
        let crc = CRC32.compute(data)
        let size = UInt32(data.count)
        let localOffset = UInt32(offset)
        let header = makeLocalHeader(name: name, crc32: crc, size: size)
        guard offset + UInt64(header.count + data.count) <= maxUncompressedEntryBytes else {
            throw MeetingBundle.BundleError.unreadableArchive("archive exceeds 4 GiB ZIP32 limit")
        }
        try writer.write(contentsOf: header)
        try writer.write(contentsOf: data)
        offset += UInt64(header.count + data.count)
        return CentralDirectoryRecord(
            name: name, crc32: crc, size: size, localHeaderOffset: localOffset)
    }

    private static func writeStreamedFileEntry(
        name: String,
        sourceURL: URL,
        expectedSize: UInt64,
        to writer: FileHandle,
        offset: inout UInt64
    ) throws -> CentralDirectoryRecord {
        guard offset <= maxUncompressedEntryBytes else {
            throw MeetingBundle.BundleError.unreadableArchive("archive exceeds 4 GiB ZIP32 limit")
        }
        let localOffset = UInt32(offset)
        let placeholderHeader = makeLocalHeader(name: name, crc32: 0, size: 0)
        try writer.write(contentsOf: placeholderHeader)

        let reader = try FileHandle(forReadingFrom: sourceURL)
        defer { try? reader.close() }
        var crc: UInt32 = 0xFFFF_FFFF
        var bytesWritten: UInt64 = 0
        while true {
            let chunkCount = try autoreleasepool { () -> Int in
                guard let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty else {
                    return 0
                }
                crc = CRC32.update(crc, with: chunk)
                try writer.write(contentsOf: chunk)
                return chunk.count
            }
            if chunkCount == 0 { break }
            bytesWritten += UInt64(chunkCount)
            guard bytesWritten <= maxUncompressedEntryBytes,
                  UInt64(localOffset) + UInt64(placeholderHeader.count) + bytesWritten
                    <= maxUncompressedEntryBytes
            else {
                throw MeetingBundle.BundleError.unreadableArchive("audio entry grew past 4 GiB limit")
            }
        }
        guard bytesWritten == expectedSize else {
            throw MeetingBundle.BundleError.unreadableArchive("audio entry changed size during export")
        }
        let finalCRC = crc ^ 0xFFFF_FFFF
        let finalSize = UInt32(bytesWritten)
        let finalHeader = makeLocalHeader(name: name, crc32: finalCRC, size: finalSize)
        try writer.seek(toOffset: UInt64(localOffset))
        try writer.write(contentsOf: finalHeader)
        let nextOffset = UInt64(localOffset) + UInt64(finalHeader.count) + bytesWritten
        try writer.seek(toOffset: nextOffset)
        offset = nextOffset
        return CentralDirectoryRecord(
            name: name, crc32: finalCRC, size: finalSize, localHeaderOffset: localOffset)
    }

    private static func writeCentralDirectory(
        records: [CentralDirectoryRecord],
        offset: UInt64,
        to writer: FileHandle
    ) throws {
        var centralData = Data()
        for record in records {
            let nameData = Data(record.name.utf8)
            appendUInt32LE(&centralData, centralHeaderSignature)
            appendUInt16LE(&centralData, 20)
            appendUInt16LE(&centralData, 20)
            appendUInt16LE(&centralData, 0x0800) // UTF-8 filename flag
            appendUInt16LE(&centralData, 0) // store
            appendUInt16LE(&centralData, 0)
            appendUInt16LE(&centralData, firstDOSDate)
            appendUInt32LE(&centralData, record.crc32)
            appendUInt32LE(&centralData, record.size)
            appendUInt32LE(&centralData, record.size)
            appendUInt16LE(&centralData, UInt16(nameData.count))
            appendUInt16LE(&centralData, 0)
            appendUInt16LE(&centralData, 0)
            appendUInt16LE(&centralData, 0)
            appendUInt16LE(&centralData, 0)
            appendUInt32LE(&centralData, 0)
            appendUInt32LE(&centralData, record.localHeaderOffset)
            centralData.append(nameData)
        }
        try writer.write(contentsOf: centralData)

        var eocd = Data()
        appendUInt32LE(&eocd, endOfCentralDirectorySignature)
        appendUInt16LE(&eocd, 0)
        appendUInt16LE(&eocd, 0)
        appendUInt16LE(&eocd, UInt16(records.count))
        appendUInt16LE(&eocd, UInt16(records.count))
        appendUInt32LE(&eocd, UInt32(centralData.count))
        appendUInt32LE(&eocd, UInt32(offset))
        appendUInt16LE(&eocd, 0)
        try writer.write(contentsOf: eocd)
    }

    private static func makeLocalHeader(name: String, crc32: UInt32, size: UInt32) -> Data {
        let nameData = Data(name.utf8)
        var header = Data()
        appendUInt32LE(&header, localHeaderSignature)
        appendUInt16LE(&header, 20)
        appendUInt16LE(&header, 0x0800)
        appendUInt16LE(&header, 0)
        appendUInt16LE(&header, 0)
        appendUInt16LE(&header, firstDOSDate)
        appendUInt32LE(&header, crc32)
        appendUInt32LE(&header, size)
        appendUInt32LE(&header, size)
        appendUInt16LE(&header, UInt16(nameData.count))
        appendUInt16LE(&header, 0)
        header.append(nameData)
        return header
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func readUInt16LE(_ data: Data, at index: Int) -> UInt16 {
        UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at index: Int) -> UInt32 {
        UInt32(data[index])
            | (UInt32(data[index + 1]) << 8)
            | (UInt32(data[index + 2]) << 16)
            | (UInt32(data[index + 3]) << 24)
    }
}

private enum CRC32 {
    static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) != 0 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }

    static func compute(_ data: Data) -> UInt32 {
        update(0xFFFF_FFFF, with: data) ^ 0xFFFF_FFFF
    }

    static func update(_ crc: UInt32, with data: Data) -> UInt32 {
        var current = crc
        for byte in data {
            let idx = Int((current ^ UInt32(byte)) & 0xFF)
            current = table[idx] ^ (current >> 8)
        }
        return current
    }
}
