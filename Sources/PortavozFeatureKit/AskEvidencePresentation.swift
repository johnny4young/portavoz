import ApplicationKit
import Foundation
import PortavozCore

/// What the "Who said it" page draws for one answer, independent of SwiftUI.
public enum AskEvidencePresentation {
    public enum Speaker: Equatable {
        /// The evidence read has not landed yet.
        case pending
        case unknown
        case voice(name: String, tint: VoiceCast.Tint)
    }

    public struct Row: Identifiable, Equatable {
        public let number: Int
        public let citation: AskCitation
        public let speaker: Speaker
        public let title: String
        public let startedAt: Date?
        public let time: String
        public let strip: VoiceStripColumns?
        /// Where the moment sits on `strip`, from 0 to 1.
        public let position: Double?

        public var id: Int { number }

        /// "Sprint Demo · today", worked out when drawn rather than stored; a page
        /// left open past midnight keeps the old day word until it next redraws.
        public func meeting(now: Date = Date(), calendar: Calendar = .current) -> String {
            guard let startedAt else { return title }
            return "\(title) · \(AskEvidencePresentation.day(startedAt, now: now, calendar: calendar))"
        }
    }

    /// One row per citation in marker order; voices, days and strips join once the evidence lands.
    public static func rows(citations: [AskCitation], evidence: AskEvidence?) -> [Row] {
        let cast = evidence.map { TodayPageCast(meetings: $0.strips.map { ($0.meetingID, $0.source) }) }
        return citations.enumerated().map { index, citation in
            let loaded = evidence?.rows.first { $0.number == index + 1 && $0.citation == citation }
            return Row(
                number: index + 1,
                citation: citation,
                speaker: speaker(of: loaded, in: citation.meetingID, cast: cast, loaded: evidence != nil),
                title: MeetingRowTitle.display(citation.meetingTitle),
                startedAt: loaded?.meetingStartedAt,
                time: AskMarkdown.clock(citation.timestamp),
                strip: cast?.strip(for: citation.meetingID),
                position: loaded?.position)
        }
    }

    private static func speaker(
        of row: AskEvidence.Row?, in meeting: MeetingID, cast: TodayPageCast?, loaded: Bool
    ) -> Speaker {
        guard loaded else { return .pending }
        guard let voice = row?.voice else { return .unknown }
        let isMe = voice.identity == .me
        return .voice(
            name: VoiceName.of(isMe: isMe, name: voice.name, label: voice.label),
            tint: cast?.tint(for: voice.speakerID, isMe: isMe, in: meeting) ?? .grey)
    }

    /// "today", "yesterday", else "Wed 9 Sep" in the app's language.
    public static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return L10n.text("today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return L10n.text("yesterday")
        }
        return date.formatted(Meeting.dayStyle)
    }

    /// "Portavoz · from 3 voices in 2 meetings", or only the meetings before voices are known.
    public static func generatedFrom(voices: Int, meetings: Int) -> String {
        let meetingCount = meetings == 1 ? L10n.text("1 meeting") : L10n.format("%d meetings", meetings)
        guard voices > 0 else { return L10n.format("Portavoz · from %@", meetingCount) }
        let voiceCount = voices == 1 ? L10n.text("1 voice") : L10n.format("%d voices", voices)
        return L10n.format("Portavoz · from %@ in %@", voiceCount, meetingCount)
    }

    public static func openCommitments(_ count: Int) -> String {
        count == 1 ? L10n.text("1 open commitment") : L10n.format("%d open commitments", count)
    }

    public static func moments(_ count: Int) -> String {
        count == 1 ? L10n.text("1 moment") : L10n.format("%d moments", count)
    }

    /// "1.8 s" in the app's language.
    public static func answerTime(_ duration: Duration) -> String {
        duration.formatted(.units(
            allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1))
            .locale(AppLanguage.current.locale))
    }

    /// The answer with who said each cited line, for the pasteboard.
    public static func markdown(question: String, answer: String, rows: [Row]) -> String {
        AskMarkdown.format(
            question: question, answer: answer,
            sources: rows.map { row in
                if case .voice(let name, _) = row.speaker { return (row.citation, name) }
                return (row.citation, nil)
            })
    }
}
