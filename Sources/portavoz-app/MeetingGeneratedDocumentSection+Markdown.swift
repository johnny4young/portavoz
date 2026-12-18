import Foundation
import PortavozCore
import SwiftUI

enum MeetingGeneratedEvidenceItem {
    case bullet(index: Int, line: String)
    case block(MarkdownBlock)

    static func items(
        body: String,
        bulletLines: [String]
    ) -> [MeetingGeneratedEvidenceItem] {
        let blocks = MarkdownDocument.parse(body).blocks
        var result: [MeetingGeneratedEvidenceItem] = []
        var bulletOrdinal = 0
        for block in blocks {
            switch block {
            case .bullet, .checkbox, .coauthorBullet:
                if bulletOrdinal < bulletLines.count {
                    result.append(.bullet(index: bulletOrdinal, line: bulletLines[bulletOrdinal]))
                    bulletOrdinal += 1
                } else {
                    result.append(.block(block))
                }
            default:
                result.append(.block(block))
            }
        }
        guard bulletOrdinal == bulletLines.count else {
            let fallbackBullets = bulletLines.enumerated().map {
                MeetingGeneratedEvidenceItem.bullet(index: $0.offset, line: $0.element)
            }
            let tables = blocks.compactMap { block -> MeetingGeneratedEvidenceItem? in
                if case .table = block { return .block(block) }
                return nil
            }
            return fallbackBullets + tables
        }
        return result
    }

    static func decisionEvidence(
        in draft: SummaryDraft,
        sectionOrdinal: Int
    ) -> [Int: SummaryDecisionEvidence] {
        Dictionary(
            draft.decisionEvidence
                .filter { $0.sectionOrdinal == sectionOrdinal }
                .map { ($0.bulletOrdinal, $0) },
            uniquingKeysWith: { first, _ in first })
    }

    static func sectionEvidence(
        in draft: SummaryDraft,
        sectionOrdinal: Int
    ) -> [Int: SummarySectionEvidence] {
        Dictionary(
            draft.sectionEvidence
                .filter { $0.sectionOrdinal == sectionOrdinal }
                .map { ($0.bulletOrdinal, $0) },
            uniquingKeysWith: { first, _ in first })
    }
}

struct MeetingGeneratedEvidenceBody<BulletRow: View>: View {
    let bodyText: String
    let bulletLines: [String]
    @ViewBuilder let bulletRow: (Int, String) -> BulletRow

    var body: some View {
        let items = MeetingGeneratedEvidenceItem.items(
            body: bodyText,
            bulletLines: bulletLines)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                switch item {
                case .bullet(let index, let bullet):
                    bulletRow(index, bullet)
                case .block(let block):
                    MarkdownText(document: MarkdownDocument(blocks: [block]))
                }
            }
        }
    }
}
