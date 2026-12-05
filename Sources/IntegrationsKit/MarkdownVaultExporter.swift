import Darwin
import Foundation
import PortavozCore
import StorageKit

public struct MarkdownVaultExportResult: Equatable, Sendable {
    public let fileURL: URL
    public let created: Bool
    public let wroteChanges: Bool

    public init(fileURL: URL, created: Bool, wroteChanges: Bool = true) {
        self.fileURL = fileURL
        self.created = created
        self.wroteChanges = wroteChanges
    }
}

public struct MarkdownVaultTranscriptLine: Equatable, Sendable {
    public let startTime: TimeInterval
    public let speaker: String
    public let text: String

    public init(startTime: TimeInterval, speaker: String, text: String) {
        self.startTime = startTime
        self.speaker = speaker
        self.text = text
    }
}

public enum MarkdownVaultExportError: Error, Equatable, Sendable {
    case invalidVaultDirectory
    case symlinkNotAllowed
    case unreadableExistingFile
    case ambiguousMarkers
    case meetingNotFound
    case writeFailed
}

/// Atomic, non-destructive Markdown vault exporter for Obsidian / Logseq folders.
/// Portavoz owns only the block between `managedStartMarker` and `managedEndMarker`
/// (plus matching Portavoz YAML frontmatter); user notes outside those markers
/// are preserved verbatim and unreadable existing files are never overwritten.
public enum MarkdownVaultExporter {
    public static let managedStartMarker = "<!-- portavoz:start -->"
    public static let managedEndMarker = "<!-- portavoz:end -->"
    private static let markerPrefix = "<!-- portavoz:"
    private static let neutralizedMarkerPrefix = "<!-- portavoz\u{200B}:"

    public static func fileName(for meeting: Meeting) -> String {
        let day = makeLocalDayFormatter().string(from: meeting.startedAt)
        let slug = slugify(meeting.title)
        let shortID = shortIdentifier(for: meeting.id)
        return "\(day)-\(slug)-\(shortID).md"
    }

    public static func shortIdentifier(for id: MeetingID) -> String {
        String(id.rawValue.uuidString.lowercased().prefix(8))
    }

    public static func renderFrontmatter(
        meeting: Meeting,
        speakers: [Speaker],
        summary: SummaryDraft?
    ) -> String {
        let isoDate = makeISO8601Formatter().string(from: meeting.startedAt)
        let durationMinutes: Int = {
            guard let endedAt = meeting.endedAt else { return 0 }
            return max(0, Int((endedAt.timeIntervalSince(meeting.startedAt) / 60).rounded()))
        }()
        let speakerNames = speakers
            .map { $0.displayName ?? $0.label }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var lines = [
            "---",
            "id: \(yamlString(meeting.id.rawValue.uuidString.lowercased()))",
            "title: \(yamlString(meeting.title))",
            "date: \(isoDate)",
            "duration_minutes: \(durationMinutes)"
        ]
        if let language = summary?.language ?? meeting.language {
            lines.append("language: \(yamlString(language))")
        }
        if let recipeID = summary?.recipeID {
            lines.append("template: \(yamlString(recipeID))")
        }
        if !speakerNames.isEmpty {
            lines.append("speakers:")
            for name in speakerNames {
                lines.append("  - \(yamlString(name))")
            }
        }
        lines.append("tags:")
        lines.append("  - portavoz")
        lines.append("  - meeting")
        lines.append("---")
        return lines.joined(separator: "\n")
    }

    public static func renderManagedBlock(
        meeting: Meeting,
        speakers: [Speaker],
        transcriptLines: [MarkdownVaultTranscriptLine],
        summary: SummaryDraft?
    ) -> String {
        let speakerLookup = Dictionary(
            speakers.map { ($0.id, $0.displayName ?? $0.label) },
            uniquingKeysWith: { first, _ in first })
        var blocks: [String] = [
            managedStartMarker,
            "# \(neutralizeMarkers(meeting.title))"
        ]
        if let summary {
            let summaryBody = summary.actionItems.isEmpty
                ? summary.markdown
                : MeetingExporter.removingActionItemsBlock(from: summary.markdown)
            let trimmedMarkdown = neutralizeMarkers(
                summaryBody.trimmingCharacters(in: .whitespacesAndNewlines))
            if !trimmedMarkdown.isEmpty {
                blocks.append(trimmedMarkdown)
            }
            if !summary.actionItems.isEmpty {
                var itemLines = ["## \(SummaryActionItemsHeading.text(for: summary.language))"]
                for item in summary.actionItems {
                    let check = item.isDone ? "x" : " "
                    let owner = item.ownerSpeakerID.flatMap { speakerLookup[$0] } ?? item.ownerHint
                    var suffix = ""
                    if let owner, !owner.isEmpty {
                        suffix += " — *\(neutralizeMarkers(owner))*"
                    }
                    if let deadline = item.deadlineText, !deadline.isEmpty {
                        // Spanish notes match MeetingExporter's label-free deadline.
                        let label = SummaryActionItemsHeading.text(for: summary.language)
                            == SummaryActionItemsHeading.spanish ? "" : "due: "
                        suffix += " (\(label)\(neutralizeMarkers(deadline)))"
                    }
                    itemLines.append("- [\(check)] \(neutralizeMarkers(item.text))\(suffix)")
                }
                blocks.append(itemLines.joined(separator: "\n"))
            }
        }
        if !transcriptLines.isEmpty {
            var renderedTranscript = ["## Transcript"]
            for line in transcriptLines
            where !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let safeSpeaker = neutralizeMarkers(line.speaker)
                let safeText = neutralizeMarkers(line.text)
                renderedTranscript.append("- **[\(clock(line.startTime))] \(safeSpeaker):** \(safeText)")
            }
            if renderedTranscript.count > 1 {
                blocks.append(renderedTranscript.joined(separator: "\n"))
            }
        }
        blocks.append(managedEndMarker)
        return blocks.joined(separator: "\n\n")
    }

    /// Merges a rendered managed block into an existing file without touching
    /// user notes outside standalone `<!-- portavoz:start -->` … `<!-- portavoz:end -->`
    /// lines. Refreshes matching Portavoz YAML frontmatter when present and
    /// refuses to guess when duplicate markers exist.
    public static func merge(
        existing: String?,
        frontmatter: String,
        managedBlock: String,
        meetingID: MeetingID? = nil
    ) throws -> String {
        guard let existing else {
            return "\(frontmatter)\n\n\(managedBlock)\n"
        }
        let normalized = existing.replacingOccurrences(of: "\r\n", with: "\n")
        let result = try mergeNormalized(
            normalized,
            frontmatter: frontmatter,
            managedBlock: managedBlock,
            meetingID: meetingID)
        // Keep a CRLF note CRLF: the user's bytes stay intact and an unchanged
        // meeting compares equal, so sync does not rewrite the file every pass.
        let crlfCount = existing.components(separatedBy: "\r\n").count - 1
        let lfCount = normalized.components(separatedBy: "\n").count - 1
        guard crlfCount * 2 > lfCount else { return result }
        return result.replacingOccurrences(of: "\n", with: "\r\n")
    }

    private static func mergeNormalized(
        _ normalized: String,
        frontmatter: String,
        managedBlock: String,
        meetingID: MeetingID?
    ) throws -> String {
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        let startIndices = lines.indices.filter {
            lines[$0].trimmingCharacters(in: .whitespaces) == managedStartMarker
        }
        let endIndices = lines.indices.filter {
            lines[$0].trimmingCharacters(in: .whitespaces) == managedEndMarker
        }

        if startIndices.count > 1 || endIndices.count > 1 {
            throw MarkdownVaultExportError.ambiguousMarkers
        }
        if startIndices.count == 1, endIndices.count == 1 {
            let startIdx = startIndices[0]
            let endIdx = endIndices[0]
            guard startIdx < endIdx else {
                throw MarkdownVaultExportError.ambiguousMarkers
            }
            let rawPrefix = lines[..<startIdx].joined(separator: "\n")
            let refreshedPrefix = refreshMatchingFrontmatter(
                in: rawPrefix,
                newFrontmatter: frontmatter,
                meetingID: meetingID)
            let suffixLines = lines[(endIdx + 1)...]
            let suffix = suffixLines.isEmpty ? "" : "\n" + suffixLines.joined(separator: "\n")
            if refreshedPrefix.isEmpty {
                return "\(managedBlock)\(suffix)"
            }
            return "\(refreshedPrefix)\n\(managedBlock)\(suffix)"
        }
        if !startIndices.isEmpty || !endIndices.isEmpty {
            throw MarkdownVaultExportError.ambiguousMarkers
        }
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "\(frontmatter)\n\n\(managedBlock)\n"
        }
        return "\(trimmed)\n\n\(managedBlock)\n"
    }

    public static func export(
        meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        summary: SummaryDraft?,
        to vaultDirectory: URL
    ) throws -> MarkdownVaultExportResult {
        let speakerLookup = Dictionary(
            speakers.map { ($0.id, $0.displayName ?? $0.label) },
            uniquingKeysWith: { first, _ in first })
        let transcriptLines = segments.map { segment in
            MarkdownVaultTranscriptLine(
                startTime: segment.startTime,
                speaker: segment.speakerID.flatMap { speakerLookup[$0] } ?? segment.channel.rawValue,
                text: segment.text)
        }
        return try export(
            meeting: meeting,
            speakers: speakers,
            transcriptLines: transcriptLines,
            summary: summary,
            to: vaultDirectory)
    }

    public static func export(
        meeting: Meeting,
        speakers: [Speaker],
        transcriptLines: [MarkdownVaultTranscriptLine],
        summary: SummaryDraft?,
        to vaultDirectory: URL
    ) throws -> MarkdownVaultExportResult {
        try validateVaultDirectory(vaultDirectory)
        let canonicalVault = vaultDirectory.resolvingSymlinksInPath().standardizedFileURL
        let destination = try resolveDestinationURL(
            for: meeting,
            in: canonicalVault)
        guard destination.deletingLastPathComponent() == canonicalVault else {
            throw MarkdownVaultExportError.invalidVaultDirectory
        }

        let existingState = try inspectExistingFile(at: destination)
        let existingText: String? = if existingState.exists {
            try readRegularFileNoFollow(at: destination)
        } else {
            nil
        }

        let frontmatter = renderFrontmatter(meeting: meeting, speakers: speakers, summary: summary)
        let managedBlock = renderManagedBlock(
            meeting: meeting,
            speakers: speakers,
            transcriptLines: transcriptLines,
            summary: summary)
        let finalText = try merge(
            existing: existingText,
            frontmatter: frontmatter,
            managedBlock: managedBlock,
            meetingID: meeting.id)

        if let existingText, existingText == finalText {
            return MarkdownVaultExportResult(
                fileURL: destination,
                created: false,
                wroteChanges: false)
        }

        try writeAtomically(
            Data(finalText.utf8),
            to: destination,
            directory: canonicalVault,
            permissions: existingState.permissions ?? 0o600)
        return MarkdownVaultExportResult(
            fileURL: destination,
            created: !existingState.exists,
            wroteChanges: true)
    }

    /// Exports one meeting from `store` using raw segments if no corrected lines
    /// are provided; app-level callers pass composed corrected transcript rows.
    public static func syncMeeting(
        _ id: MeetingID,
        store: MeetingStore,
        to vaultDirectory: URL,
        correctedLines: [MarkdownVaultTranscriptLine]? = nil,
        summaryOverride: SummaryDraft?? = nil
    ) async throws -> MarkdownVaultExportResult {
        guard let detail = try await store.detail(id) else {
            throw MarkdownVaultExportError.meetingNotFound
        }
        let summaryToExport: SummaryDraft?
        if let summaryOverride {
            summaryToExport = summaryOverride
        } else if let info = detail.summaries.first {
            summaryToExport = try await store.summary(
                id,
                recipeID: info.recipeID,
                version: info.version)?.draft
        } else {
            summaryToExport = nil
        }
        if let correctedLines {
            return try export(
                meeting: detail.meeting,
                speakers: detail.speakers,
                transcriptLines: correctedLines,
                summary: summaryToExport,
                to: vaultDirectory)
        }
        return try export(
            meeting: detail.meeting,
            speakers: detail.speakers,
            segments: detail.segments,
            summary: summaryToExport,
            to: vaultDirectory)
    }
}

private extension MarkdownVaultExporter {
    static func validateVaultDirectory(_ vaultDirectory: URL) throws {
        var info = stat()
        guard lstat(vaultDirectory.path, &info) == 0 else {
            throw MarkdownVaultExportError.invalidVaultDirectory
        }
        let fileType = info.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw MarkdownVaultExportError.symlinkNotAllowed
        }
        guard fileType == S_IFDIR else {
            throw MarkdownVaultExportError.invalidVaultDirectory
        }
    }

    private static func resolveDestinationURL(
        for meeting: Meeting,
        in canonicalVault: URL
    ) throws -> URL {
        let suffix = "-\(shortIdentifier(for: meeting.id)).md"
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: canonicalVault,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            let matching = entries
                .filter { $0.lastPathComponent.hasSuffix(suffix) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            if let existing = matching.first {
                return canonicalVault
                    .appendingPathComponent(existing.lastPathComponent, isDirectory: false)
                    .standardizedFileURL
            }
        }
        return canonicalVault
            .appendingPathComponent(fileName(for: meeting), isDirectory: false)
            .standardizedFileURL
    }

    private static func inspectExistingFile(
        at destination: URL
    ) throws -> (exists: Bool, permissions: mode_t?) {
        var info = stat()
        if lstat(destination.path, &info) != 0 {
            if errno == ENOENT {
                return (false, nil)
            }
            throw MarkdownVaultExportError.unreadableExistingFile
        }
        let fileType = info.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw MarkdownVaultExportError.symlinkNotAllowed
        }
        guard fileType == S_IFREG else {
            throw MarkdownVaultExportError.symlinkNotAllowed
        }
        return (true, info.st_mode & 0o777)
    }

    private static func readRegularFileNoFollow(at url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ELOOP { throw MarkdownVaultExportError.symlinkNotAllowed }
            throw MarkdownVaultExportError.unreadableExistingFile
        }
        defer { close(fd) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw MarkdownVaultExportError.unreadableExistingFile
            }
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw MarkdownVaultExportError.unreadableExistingFile
        }
        return text
    }

    private static func writeAtomically(
        _ data: Data,
        to destination: URL,
        directory: URL,
        permissions: mode_t
    ) throws {
        let tempURL = directory.appendingPathComponent(
            ".portavoz-tmp-\(UUID().uuidString).md",
            isDirectory: false)
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, permissions)
        guard fd >= 0 else { throw MarkdownVaultExportError.writeFailed }
        var closed = false
        defer {
            if !closed { close(fd) }
        }
        do {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var written = 0
                while written < rawBuffer.count {
                    let result = write(fd, base.advanced(by: written), rawBuffer.count - written)
                    if result > 0 {
                        written += result
                    } else if result < 0, errno == EINTR {
                        continue
                    } else {
                        throw MarkdownVaultExportError.writeFailed
                    }
                }
            }
            _ = fchmod(fd, permissions)
            close(fd)
            closed = true
            guard rename(tempURL.path, destination.path) == 0 else {
                try? FileManager.default.removeItem(at: tempURL)
                throw MarkdownVaultExportError.writeFailed
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw MarkdownVaultExportError.writeFailed
        }
    }

    private static func refreshMatchingFrontmatter(
        in prefix: String,
        newFrontmatter: String,
        meetingID: MeetingID?
    ) -> String {
        guard prefix.hasPrefix("---\n"),
              let closing = prefix.range(
                of: "\n---",
                range: prefix.index(prefix.startIndex, offsetBy: 4)..<prefix.endIndex)
        else {
            return prefix
        }
        let frontmatterBlock = String(prefix[..<closing.upperBound])
        if let meetingID {
            let expectedID = "id: \"\(meetingID.rawValue.uuidString.lowercased())\""
            guard frontmatterBlock.contains(expectedID) else { return prefix }
        }
        let remainder = prefix[closing.upperBound...]
        return "\(newFrontmatter)\(remainder)"
    }

    private static func neutralizeMarkers(_ text: String) -> String {
        text.replacingOccurrences(of: markerPrefix, with: neutralizedMarkerPrefix)
    }

    private static func slugify(_ title: String) -> String {
        let folded = title
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        var result = ""
        var lastWasDash = false
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash, !result.isEmpty {
                result.append("-")
                lastWasDash = true
            }
            if result.count >= 48 { break }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "meeting" : trimmed
    }

    private static func yamlString(_ raw: String) -> String {
        let safe = neutralizeMarkers(raw)
        var escaped = ""
        escaped.reserveCapacity(safe.count + 8)
        for scalar in safe.unicodeScalars {
            switch scalar.value {
            case 0x5C: escaped += "\\\\"
            case 0x22: escaped += "\\\""
            case 0x0A: escaped += "\\n"
            case 0x0D: escaped += "\\r"
            case 0x09: escaped += "\\t"
            case 0x00...0x1F, 0x7F...0x9F, 0x2028, 0x2029:
                escaped += String(format: "\\u%04X", scalar.value)
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        return "\"\(escaped)\""
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }

    private static func makeLocalDayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private static func makeISO8601Formatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }
}
