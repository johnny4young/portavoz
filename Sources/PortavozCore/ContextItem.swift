import Foundation

/// Anything the user drops into a meeting while it happens — a link, a
/// typed note, a pasted stack trace, a handwritten note (iPad). Items are
/// timestamped so they interleave with the transcript and enrich the
/// summary: notes carry intent, the transcript carries facts.
public struct ContextItem: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case note
        case link
        case codeSnippet
        case file
        /// A pre-meeting objective. Persisted on acceptance with its
        /// live check-off state folded into `content`, so the D28 notes
        /// block carries what was covered and what remained open.
        case objective
    }

    /// Structured prefixes stamped by 1-click live note markers and prioritized
    /// when notes overflow summary prompt budgets.
    public enum NoteMarker: String, CaseIterable, Identifiable, Sendable {
        case decision
        case action
        case question

        public var id: String { rawValue }

        public var prefix: String {
            switch self {
            case .decision: "[Decision]"
            case .action: "[Action]"
            case .question: "[Question]"
            }
        }

        public static func matches(_ content: String) -> Bool {
            allCases.contains { content.hasPrefix($0.prefix) }
        }

        /// Parses a canonical marker prefix (`[Decision]`, `[Action]`, `[Question]`)
        /// followed by optional body text, returning `nil` for unmarked notes.
        public static func parse(_ content: String) -> (marker: NoteMarker, body: String)? {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            for marker in allCases {
                if trimmed == marker.prefix {
                    return (marker, "")
                }
                if trimmed.hasPrefix(marker.prefix) {
                    let remainder = trimmed.dropFirst(marker.prefix.count)
                    if let first = remainder.first, first.isWhitespace || first.isNewline {
                        let body = String(remainder).trimmingCharacters(in: .whitespacesAndNewlines)
                        return (marker, body)
                    }
                }
            }
            return nil
        }
    }

    public let id: UUID
    public let meetingID: MeetingID
    public let kind: Kind
    public let content: String
    /// Seconds since the meeting started, aligning the item with the transcript.
    public let timestamp: TimeInterval

    public init(id: UUID = UUID(), meetingID: MeetingID, kind: Kind, content: String, timestamp: TimeInterval) {
        self.id = id
        self.meetingID = meetingID
        self.kind = kind
        self.content = content
        self.timestamp = timestamp
    }
}
