import ApplicationKit
import Foundation
import PortavozCore

extension AskModel {
    public enum Surface: Equatable {
        case conversation
        case personCommitments
        case topicDecisions
    }

    public enum PendingPhase: Equatable {
        case findingEvidence
        case refiningEvidence
        case generatingAnswer
    }

    public enum SourceMode: String, CaseIterable, Equatable {
        case library
        case meeting
        case notes
        case web
    }

    public enum SourceCatalogState: Equatable {
        case idle
        case loading
        case loaded
        case failed
    }

    public enum ExchangeSource: Equatable {
        case library
        case meeting(id: MeetingID, title: String)
        case notes
        case web(host: String)
    }

    public struct Exchange: Identifiable, Equatable {
        public let id: UUID
        public let question: String
        public let answer: String
        public let citations: [AskCitation]
        public let noteCitations: [AskNoteCitation]
        public let webCitations: [AskWebCitation]
        public let webSourceFailures: [AskWebSourceFailure]
        public let generationOutcome: AskGenerationOutcome
        public let source: ExchangeSource
        /// "Who said it" rows; nil until they load after the answer, or if the read fails.
        public var evidence: AskEvidence? {
            didSet { rows = AskEvidencePresentation.rows(citations: citations, evidence: evidence) }
        }
        /// What the page draws, built once per change rather than per render.
        public private(set) var rows: [AskEvidencePresentation.Row]
        public let answerDocument: MarkdownDocument
        public let askedAt: Date
        /// From the question to the answer, before evidence rows load.
        public let answeredIn: Duration?
        /// Arrives after the answer; empty when no local model could suggest.
        public var followUps: [String] = []

        public init(
            id: UUID = UUID(),
            question: String,
            answer: String,
            citations: [AskCitation],
            noteCitations: [AskNoteCitation] = [],
            webCitations: [AskWebCitation] = [],
            webSourceFailures: [AskWebSourceFailure] = [],
            generationOutcome: AskGenerationOutcome,
            source: ExchangeSource = .library,
            evidence: AskEvidence? = nil,
            askedAt: Date = Date(),
            answeredIn: Duration? = nil
        ) {
            self.id = id
            self.question = question
            self.answer = answer
            self.citations = citations
            self.noteCitations = noteCitations
            self.webCitations = webCitations
            self.webSourceFailures = webSourceFailures
            self.generationOutcome = generationOutcome
            self.source = source
            self.evidence = evidence
            rows = AskEvidencePresentation.rows(citations: citations, evidence: evidence)
            answerDocument = MarkdownDocument.parse(answer)
            self.askedAt = askedAt
            self.answeredIn = answeredIn
        }

        public var hasCitations: Bool {
            !citations.isEmpty || !noteCitations.isEmpty || !webCitations.isEmpty
        }
    }

    public struct State {
        public var surface = Surface.conversation
        public var draft = ""
        public var exchanges: [Exchange] = []
        public var isAsking = false
        public var pendingQuestion: String?
        public var pendingAskedAt: Date?
        public var pendingCitations: [AskCitation] = []
        public var pendingNoteCitations: [AskNoteCitation] = []
        public var pendingWebCitations: [AskWebCitation] = []
        public var pendingWebSourceFailures: [AskWebSourceFailure] = []
        public var pendingAnswerText: String?
        public var pendingPhase: PendingPhase?
        public var pendingSource: ExchangeSource?
        public var sourceMode = SourceMode.library
        public var sourceMeetings: [AskSourceMeetingOption] = []
        public var selectedSourceMeetingID: MeetingID?
        public var sourceCatalogState = SourceCatalogState.idle
        public var webSourceDraft = ""
        public var webConsentApproved = false
    }
}
