import Foundation
import PortavozCore
import StorageKit

public enum ExportMeetingBundleError: Error, Equatable, LocalizedError, Sendable {
    case meetingNotFound(MeetingID)
    case duplicateAudioChannel(AudioChannel)

    public var errorDescription: String? {
        switch self {
        case .meetingNotFound(let id):
            "No live meeting is available to export: \(id.rawValue.uuidString)."
        case .duplicateAudioChannel(let channel):
            "The meeting export contains more than one \(channel.rawValue) audio file."
        }
    }
}

/// One read-consistent aggregate, independent of any external file format.
public struct ExportMeetingBundleContent: Sendable {
    public let meeting: Meeting
    public let speakers: [Speaker]
    public let segments: [TranscriptSegment]
    public let summary: SummaryDraft?
    public let contextItems: [ContextItem]
    public let companionCards: [CompanionCard]

    public init(
        meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        summary: SummaryDraft?,
        contextItems: [ContextItem],
        companionCards: [CompanionCard]
    ) {
        self.meeting = meeting
        self.speakers = speakers
        self.segments = segments
        self.summary = summary
        self.contextItems = contextItems
        self.companionCards = companionCards
    }
}

/// Streaming-ready audio file reference on disk, paired with any channels
/// whose file existed on disk but could not be opened/read.
public struct ExportMeetingBundleFileAttachment: Equatable, Sendable {
    public let channel: AudioChannel
    public let fileExtension: String
    public let sourceURL: URL

    public init?(
        channel: AudioChannel,
        fileExtension: String,
        sourceURL: URL
    ) {
        guard channel == .system || channel == .microphone else { return nil }
        let normalizedExtension = fileExtension.lowercased()
        guard MeetingAudioLayout.channelExtensions.contains(normalizedExtension) else {
            return nil
        }
        self.channel = channel
        self.fileExtension = normalizedExtension
        self.sourceURL = sourceURL
    }
}

/// Distinguishes missing channels from channels that exist on disk but could
/// not be read, so export can warn instead of silently omitting them.
public struct ExportMeetingBundleAudioScan: Equatable, Sendable {
    public let readableFiles: [ExportMeetingBundleFileAttachment]
    public let unreadableChannels: [AudioChannel]

    public init(
        readableFiles: [ExportMeetingBundleFileAttachment] = [],
        unreadableChannels: [AudioChannel] = []
    ) {
        self.readableFiles = readableFiles
        self.unreadableChannels = unreadableChannels
    }
}

/// Outcome of streaming a `.portavoz` archive to disk.
public struct ExportMeetingBundleArchiveOutcome: Equatable, Sendable {
    public let fileURL: URL
    public let skippedUnreadableChannels: [AudioChannel]
    /// Audio was requested and the meeting has a recording, but no channel
    /// file was found: a disconnected drive or a removed folder.
    public let audioMissing: Bool

    public var omittedAudio: Bool { audioMissing || !skippedUnreadableChannels.isEmpty }

    public init(
        fileURL: URL,
        skippedUnreadableChannels: [AudioChannel] = [],
        audioMissing: Bool = false
    ) {
        self.fileURL = fileURL
        self.skippedUnreadableChannels = skippedUnreadableChannels
        self.audioMissing = audioMissing
    }
}

/// Canonical audio bytes admitted to the export document boundary.
public struct ExportMeetingBundleAttachment: Equatable, Sendable {
    public let channel: AudioChannel
    public let fileExtension: String
    public let data: Data

    public init?(
        channel: AudioChannel,
        fileExtension: String,
        data: Data
    ) {
        guard channel == .system || channel == .microphone else { return nil }
        let normalizedExtension = fileExtension.lowercased()
        guard MeetingAudioLayout.channelExtensions.contains(normalizedExtension) else {
            return nil
        }
        self.channel = channel
        self.fileExtension = normalizedExtension
        self.data = data
    }
}

/// Format-neutral document assembled by the application workflow. The
/// private app adapter is the only layer that converts this to MeetingBundle.
public struct ExportMeetingBundleDocument: Sendable {
    public let meeting: Meeting
    public let speakers: [Speaker]
    public let segments: [TranscriptSegment]
    public let summary: SummaryDraft?
    public let contextItems: [ContextItem]
    public let companionCards: [CompanionCard]
    public let attachments: [ExportMeetingBundleAttachment]

    public init(
        content: ExportMeetingBundleContent,
        attachments: [ExportMeetingBundleAttachment]
    ) throws {
        var channels = Set<AudioChannel>()
        for attachment in attachments where !channels.insert(attachment.channel).inserted {
            throw ExportMeetingBundleError.duplicateAudioChannel(attachment.channel)
        }
        self.meeting = content.meeting
        self.speakers = content.speakers
        self.segments = content.segments
        self.summary = content.summary
        self.contextItems = content.contextItems
        self.companionCards = content.companionCards
        self.attachments = attachments
    }
}

/// Atomic read-side projection of one live meeting.
public protocol ExportMeetingBundleStore: Sendable {
    func meetingBundleExportContent(
        for meetingID: MeetingID
    ) async throws -> ExportMeetingBundleContent?
}

extension MeetingStore: ExportMeetingBundleStore {
    public func meetingBundleExportContent(
        for meetingID: MeetingID
    ) async throws -> ExportMeetingBundleContent? {
        guard let snapshot = try await meetingExportSnapshot(meetingID) else { return nil }
        return ExportMeetingBundleContent(
            meeting: snapshot.meeting,
            speakers: snapshot.speakers,
            segments: snapshot.segments,
            summary: snapshot.summary,
            contextItems: snapshot.contextItems,
            companionCards: snapshot.companionCards)
    }
}

/// Best-effort canonical channel reader. Missing channels are omitted;
/// unreadable channels are surfaced explicitly through `scanBundleAudio`.
public protocol ExportMeetingBundleFiles: Sendable {
    func readBundleAudio(
        from relativeDirectory: String
    ) async -> [ExportMeetingBundleAttachment]

    func scanBundleAudio(
        from relativeDirectory: String
    ) async -> ExportMeetingBundleAudioScan
}

public extension ExportMeetingBundleFiles {
    func scanBundleAudio(
        from relativeDirectory: String
    ) async -> ExportMeetingBundleAudioScan {
        ExportMeetingBundleAudioScan()
    }
}

/// External-format encoder. IntegrationsKit remains behind its app adapter.
public protocol ExportMeetingBundleDocuments: Sendable {
    func encodeMeetingBundle(
        _ document: ExportMeetingBundleDocument
    ) async throws -> Data

    func writeMeetingBundleArchive(
        content: ExportMeetingBundleContent,
        audioFiles: [ExportMeetingBundleFileAttachment],
        to destinationURL: URL
    ) async throws
}

public extension ExportMeetingBundleDocuments {
    func writeMeetingBundleArchive(
        content: ExportMeetingBundleContent,
        audioFiles: [ExportMeetingBundleFileAttachment],
        to destinationURL: URL
    ) async throws {
        _ = (content, audioFiles, destinationURL)
    }
}

public struct ExportMeetingBundleRequest: Sendable {
    public let meetingID: MeetingID
    public let includeAudio: Bool

    public init(meetingID: MeetingID, includeAudio: Bool) {
        self.meetingID = meetingID
        self.includeAudio = includeAudio
    }
}

/// Builds one `.portavoz` payload without exposing its format or meeting-size
/// file work to SwiftUI.
public struct ExportMeetingBundle: ApplicationUseCase {
    private let store: any ExportMeetingBundleStore
    private let files: any ExportMeetingBundleFiles
    private let documents: any ExportMeetingBundleDocuments
    private let playbackLeases: MeetingAudioPlaybackLeaseRegistry?

    /// `playbackLeases` is held across the audio read so retention cannot
    /// delete the channels mid-export; audio being removed exports as missing.
    public init(
        store: any ExportMeetingBundleStore,
        files: any ExportMeetingBundleFiles,
        documents: any ExportMeetingBundleDocuments,
        playbackLeases: MeetingAudioPlaybackLeaseRegistry? = nil
    ) {
        self.store = store
        self.files = files
        self.documents = documents
        self.playbackLeases = playbackLeases
    }

    private func withAudioLease<T: Sendable>(
        _ relativeDirectory: String,
        _ body: (_ audioAvailable: Bool) async throws -> T
    ) async throws -> T {
        guard let playbackLeases else { return try await body(true) }
        guard let token = playbackLeases.acquire(relativeAudioDirectory: relativeDirectory) else {
            return try await body(false)
        }
        defer { playbackLeases.release(token) }
        return try await body(true)
    }

    public func execute(_ request: ExportMeetingBundleRequest) async throws -> Data {
        guard var content = try await store.meetingBundleExportContent(
            for: request.meetingID)
        else {
            throw ExportMeetingBundleError.meetingNotFound(request.meetingID)
        }

        let relativeDirectory = content.meeting.audioDirectory
        var sharedMeeting = content.meeting
        sharedMeeting.audioDirectory = nil
        content = ExportMeetingBundleContent(
            meeting: sharedMeeting,
            speakers: content.speakers,
            segments: content.segments,
            summary: content.summary,
            contextItems: content.contextItems,
            companionCards: content.companionCards)

        let encode = { (attachments: [ExportMeetingBundleAttachment]) in
            try await documents.encodeMeetingBundle(
                try ExportMeetingBundleDocument(content: content, attachments: attachments))
        }
        guard request.includeAudio, let relativeDirectory else { return try await encode([]) }
        return try await withAudioLease(relativeDirectory) { audioAvailable in
            try await encode(audioAvailable ? await files.readBundleAudio(from: relativeDirectory) : [])
        }
    }

    /// Streams one `.portavoz` v2 archive directly to `destinationURL` without
    /// loading audio channels into memory, and reports any channels that
    /// existed on disk but could not be read.
    public func exportArchive(
        _ request: ExportMeetingBundleRequest,
        to destinationURL: URL
    ) async throws -> ExportMeetingBundleArchiveOutcome {
        guard var content = try await store.meetingBundleExportContent(
            for: request.meetingID)
        else {
            throw ExportMeetingBundleError.meetingNotFound(request.meetingID)
        }

        let relativeDirectory = content.meeting.audioDirectory
        var sharedMeeting = content.meeting
        sharedMeeting.audioDirectory = nil
        content = ExportMeetingBundleContent(
            meeting: sharedMeeting,
            speakers: content.speakers,
            segments: content.segments,
            summary: content.summary,
            contextItems: content.contextItems,
            companionCards: content.companionCards)

        // The archive streams channel files, so the lease spans the write too.
        let scan: ExportMeetingBundleAudioScan
        if request.includeAudio, let relativeDirectory {
            scan = try await withAudioLease(relativeDirectory) { audioAvailable in
                let scan = audioAvailable
                    ? await files.scanBundleAudio(from: relativeDirectory)
                    : ExportMeetingBundleAudioScan()
                try await writeArchive(content: content, scan: scan, to: destinationURL)
                return scan
            }
        } else {
            scan = ExportMeetingBundleAudioScan()
            try await writeArchive(content: content, scan: scan, to: destinationURL)
        }
        return ExportMeetingBundleArchiveOutcome(
            fileURL: destinationURL,
            skippedUnreadableChannels: scan.unreadableChannels,
            audioMissing: request.includeAudio && relativeDirectory != nil
                && scan.readableFiles.isEmpty && scan.unreadableChannels.isEmpty)
    }

    private func writeArchive(
        content: ExportMeetingBundleContent,
        scan: ExportMeetingBundleAudioScan,
        to destinationURL: URL
    ) async throws {
        var channels = Set<AudioChannel>()
        for attachment in scan.readableFiles where !channels.insert(attachment.channel).inserted {
            throw ExportMeetingBundleError.duplicateAudioChannel(attachment.channel)
        }
        try await documents.writeMeetingBundleArchive(
            content: content,
            audioFiles: scan.readableFiles,
            to: destinationURL)
    }
}
