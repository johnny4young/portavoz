import Foundation

/// One readable transcript line: an accepted segment, or the row a correction
/// made of one or more of them. `sourceSegmentIDs` keeps the accepted evidence.
public struct TranscriptRow: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let sourceSegmentIDs: [UUID]
    public let speakerID: SpeakerID?
    public let channel: AudioChannel
    public let text: String
    public let language: String?
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let confidence: Double?
    public let isFinal: Bool

    public init(
        id: UUID,
        sourceSegmentIDs: [UUID],
        speakerID: SpeakerID?,
        channel: AudioChannel,
        text: String,
        language: String?,
        startTime: TimeInterval,
        endTime: TimeInterval,
        confidence: Double?,
        isFinal: Bool
    ) {
        self.id = id
        self.sourceSegmentIDs = sourceSegmentIDs
        self.speakerID = speakerID
        self.channel = channel
        self.text = text
        self.language = language
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
        self.isFinal = isFinal
    }

    public init(segment: TranscriptSegment) {
        self.init(
            id: segment.id,
            sourceSegmentIDs: [segment.id],
            speakerID: segment.speakerID,
            channel: segment.channel,
            text: segment.text,
            language: segment.language,
            startTime: segment.startTime,
            endTime: segment.endTime,
            confidence: segment.confidence,
            isFinal: segment.isFinal)
    }

    /// Reading order: start, then end, then identity.
    public static func precedes(_ lhs: TranscriptRow, _ rhs: TranscriptRow) -> Bool {
        if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
        if lhs.endTime != rhs.endTime { return lhs.endTime < rhs.endTime }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

public enum ComposeTranscriptError: Error, Equatable, LocalizedError, Sendable {
    case invalidBaseRevision(Int)
    case unspecifiedBaseMaterial
    case invalidBaseSegments
    case duplicateCorrectionID(UUID)
    case invalidCreatedAt(UUID)
    case invalidEventMetadata(UUID)
    case wrongMeeting(UUID)
    case staleCorrection(UUID, expected: Int, actual: Int)
    case invalidTargets(UUID)
    case missingTarget(UUID, UUID)
    case invalidSupersession(UUID)
    case branchedSupersession(UUID)
    case supersessionTargetMismatch(UUID)
    case overlappingTarget(UUID, UUID, UUID)
    case invalidReplacement(UUID)
    case invalidSplit(UUID)
    case invalidMerge(UUID)
    case restoreWithoutSupersession(UUID)
    case duplicateComposedRowID(UUID)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseRevision:
            "The accepted transcript revision is invalid."
        case .unspecifiedBaseMaterial:
            "Correction composition requires an explicit raw or refined base."
        case .invalidBaseSegments:
            "The accepted transcript contains invalid or ambiguous segments."
        case .duplicateCorrectionID:
            "Two transcript corrections use the same identity."
        case .invalidCreatedAt:
            "A transcript correction has an invalid creation time."
        case .invalidEventMetadata:
            "A transcript correction has invalid portable metadata."
        case .wrongMeeting:
            "A transcript correction belongs to another meeting."
        case .staleCorrection:
            "A transcript correction does not match the accepted revision."
        case .invalidTargets:
            "A transcript correction has invalid, empty, or repeated targets."
        case .missingTarget:
            "A transcript correction targets a segment that is not accepted."
        case .invalidSupersession:
            "A transcript correction has an invalid supersession link."
        case .branchedSupersession:
            "More than one transcript correction supersedes the same event."
        case .supersessionTargetMismatch:
            "A superseding correction must target the same accepted segments."
        case .overlappingTarget:
            "Two active transcript corrections target the same segment."
        case .invalidReplacement:
            "Replacement transcript text must contain spoken content."
        case .invalidSplit:
            "A split correction must contain ordered, valid parts."
        case .invalidMerge:
            "A merge correction requires adjacent compatible segments."
        case .restoreWithoutSupersession:
            "A restore correction must supersede an earlier correction."
        case .duplicateComposedRowID:
            "A correction would create an ambiguous transcript row identity."
        }
    }
}

/// The readable rows one composition pass produced.
public struct ComposedTranscriptRows: Sendable {
    /// Readable accepted segments in reading order, before corrections.
    public let accepted: [TranscriptSegment]
    /// Rows after the effective corrections, in reading order.
    public let rows: [TranscriptRow]
    /// Terminal corrections, restores included, that name this reading.
    public let activeCorrectionIDs: [UUID]
}

/// Pure correction composer over immutable accepted transcript segments: the
/// one reading the transcript, search, voice strip, brief and cast share.
public enum TranscriptRowComposition {
    public static func compose(
        baseTranscriptRevision: Int,
        segments: [TranscriptSegment],
        corrections: [TranscriptCorrectionEvent]
    ) throws -> ComposedTranscriptRows {
        guard baseTranscriptRevision >= 0 else {
            throw ComposeTranscriptError.invalidBaseRevision(baseTranscriptRevision)
        }
        let targetedIDs = Set(corrections.flatMap(\.targetSegmentIDs))
        let orderedSegments = try validateAndOrder(
            TranscriptContentPolicy.readableSegments(segments, keeping: targetedIDs))
        guard !corrections.isEmpty else {
            return ComposedTranscriptRows(
                accepted: orderedSegments,
                rows: orderedSegments.map(TranscriptRow.init(segment:)),
                activeCorrectionIDs: [])
        }
        let correctionState = try validatedCorrectionState(
            corrections,
            baseTranscriptRevision: baseTranscriptRevision,
            segments: orderedSegments)
        let rows = try composeRows(
            segments: orderedSegments,
            corrections: correctionState.readingCorrections,
            history: corrections)
        return ComposedTranscriptRows(
            accepted: orderedSegments,
            rows: rows.sorted(by: TranscriptRow.precedes),
            activeCorrectionIDs: correctionState.lineageCorrectionIDs)
    }

    /// One meeting's readable rows from its whole stored history, as Meeting
    /// Detail reads them: accepted rows when the current corrections do not
    /// compose. An invalid history fails, as every correction-aware projection does.
    public static func readableRows(
        history: [TranscriptCorrectionEvent],
        meetingID: MeetingID,
        baseTranscriptRevision: Int,
        segments: [TranscriptSegment]
    ) throws -> [TranscriptRow] {
        try TranscriptCorrectionPolicy.validateHistory(history, meetingID: meetingID)
        let current = history.filter { $0.baseTranscriptRevision == baseTranscriptRevision }
        return (try? compose(
            baseTranscriptRevision: baseTranscriptRevision, segments: segments, corrections: current
        ).rows) ?? acceptedRows(segments, corrections: current)
    }

    /// The readable accepted segments as rows, in reading order.
    public static func acceptedRows(
        _ segments: [TranscriptSegment],
        corrections: [TranscriptCorrectionEvent]
    ) -> [TranscriptRow] {
        TranscriptContentPolicy.readableSegments(
            segments, keeping: Set(corrections.flatMap(\.targetSegmentIDs))
        ).map(TranscriptRow.init(segment:)).sorted(by: TranscriptRow.precedes)
    }
}

private extension TranscriptRowComposition {
    static func validateAndOrder(
        _ segments: [TranscriptSegment]
    ) throws -> [TranscriptSegment] {
        let meetings = Set(segments.map(\.meetingID))
        let identifiers = Set(segments.map(\.id))
        guard meetings.count <= 1,
              identifiers.count == segments.count,
              segments.allSatisfy({ segment in
                  segment.startTime.isFinite
                      && segment.endTime.isFinite
                      && segment.startTime >= 0
                      && segment.endTime >= segment.startTime
                      && segment.isFinal
                      && (segment.confidence.map {
                          $0.isFinite && (0 ... 1).contains($0)
                      } ?? true)
              })
        else { throw ComposeTranscriptError.invalidBaseSegments }
        return segments.sorted(by: segmentPrecedes)
    }

    struct ValidatedCorrectionState {
        let readingCorrections: [TranscriptCorrectionEvent]
        let lineageCorrectionIDs: [UUID]
    }

    static func validatedCorrectionState(
        _ corrections: [TranscriptCorrectionEvent],
        baseTranscriptRevision: Int,
        segments: [TranscriptSegment]
    ) throws -> ValidatedCorrectionState {
        let correctionsByID = try indexCorrections(corrections)
        let sourceIDs = Set(segments.map(\.id))
        let correctionsByIdentity = corrections.sorted {
            $0.id.uuidString < $1.id.uuidString
        }
        try validateCorrectionInputs(
            correctionsByIdentity,
            baseTranscriptRevision: baseTranscriptRevision,
            meetingID: segments.first?.meetingID,
            sourceIDs: sourceIDs)
        let orderedCorrections = corrections.sorted(by: correctionPrecedes)
        let superseded = try supersededCorrectionIDs(
            orderedCorrections,
            correctionsByID: correctionsByID)
        let indexBySourceID = Dictionary(
            uniqueKeysWithValues: segments.enumerated().map { ($0.element.id, $0.offset) })
        let terminal = orderedCorrections
            .filter { !superseded.contains($0.id) && $0.deletedAt == nil }
            .sorted { lhs, rhs in
                let lhsIndex = lhs.targetSegmentIDs.compactMap { indexBySourceID[$0] }.min() ?? 0
                let rhsIndex = rhs.targetSegmentIDs.compactMap { indexBySourceID[$0] }.min() ?? 0
                if lhsIndex != rhsIndex { return lhsIndex < rhsIndex }
                return correctionPrecedes(lhs, rhs)
            }
        let readingCorrections = terminal.filter {
            if case .restore = $0.kind { return false }
            return true
        }
        try validateActiveCorrections(
            readingCorrections,
            history: orderedCorrections,
            segments: segments,
            indexBySourceID: indexBySourceID)
        try validateGeneratedRowIDs(readingCorrections, sourceIDs: sourceIDs)
        return ValidatedCorrectionState(
            readingCorrections: readingCorrections,
            lineageCorrectionIDs: terminal.map(\.id))
    }

    static func indexCorrections(
        _ corrections: [TranscriptCorrectionEvent]
    ) throws -> [UUID: TranscriptCorrectionEvent] {
        let grouped = Dictionary(grouping: corrections, by: \.id)
        let duplicate = grouped
            .filter { $0.value.count > 1 }
            .map(\.key)
            .min { $0.uuidString < $1.uuidString }
        if let duplicate {
            throw ComposeTranscriptError.duplicateCorrectionID(duplicate)
        }
        return grouped.mapValues { $0[0] }
    }

    static func validateCorrectionInputs(
        _ corrections: [TranscriptCorrectionEvent],
        baseTranscriptRevision: Int,
        meetingID: MeetingID?,
        sourceIDs: Set<UUID>
    ) throws {
        for correction in corrections {
            guard correction.createdAt.timeIntervalSinceReferenceDate.isFinite else {
                throw ComposeTranscriptError.invalidCreatedAt(correction.id)
            }
            let deletedAtIsValid = correction.deletedAt.map { deletedAt in
                deletedAt.timeIntervalSinceReferenceDate.isFinite
                    && deletedAt >= correction.createdAt
                    && deletedAt <= correction.updatedAt
            } ?? true
            guard correction.updatedAt.timeIntervalSinceReferenceDate.isFinite,
                  correction.updatedAt >= correction.createdAt,
                  deletedAtIsValid
            else { throw ComposeTranscriptError.invalidEventMetadata(correction.id) }
            if let meetingID, correction.meetingID != meetingID {
                throw ComposeTranscriptError.wrongMeeting(correction.id)
            }
            guard correction.baseTranscriptRevision == baseTranscriptRevision else {
                throw ComposeTranscriptError.staleCorrection(
                    correction.id,
                    expected: baseTranscriptRevision,
                    actual: correction.baseTranscriptRevision)
            }
            let targets = Set(correction.targetSegmentIDs)
            guard !targets.isEmpty, targets.count == correction.targetSegmentIDs.count else {
                throw ComposeTranscriptError.invalidTargets(correction.id)
            }
            if let missing = correction.targetSegmentIDs.first(where: { !sourceIDs.contains($0) }) {
                throw ComposeTranscriptError.missingTarget(correction.id, missing)
            }
            if case .restore = correction.kind,
               correction.supersedesCorrectionID == nil {
                throw ComposeTranscriptError.restoreWithoutSupersession(correction.id)
            }
        }
    }

    static func supersededCorrectionIDs(
        _ corrections: [TranscriptCorrectionEvent],
        correctionsByID: [UUID: TranscriptCorrectionEvent]
    ) throws -> Set<UUID> {
        var successorByPredecessor: [UUID: UUID] = [:]
        var superseded = Set<UUID>()
        for correction in corrections {
            guard let predecessorID = correction.supersedesCorrectionID else { continue }
            guard let predecessor = correctionsByID[predecessorID],
                  predecessor.id != correction.id,
                  correctionPrecedes(predecessor, correction)
            else { throw ComposeTranscriptError.invalidSupersession(correction.id) }
            if successorByPredecessor.updateValue(
                correction.id,
                forKey: predecessorID) != nil {
                throw ComposeTranscriptError.branchedSupersession(predecessorID)
            }
            guard predecessor.targetSegmentIDs == correction.targetSegmentIDs else {
                throw ComposeTranscriptError.supersessionTargetMismatch(correction.id)
            }
            superseded.insert(predecessorID)
        }
        return superseded
    }

    static func validateActiveCorrections(
        _ active: [TranscriptCorrectionEvent],
        history: [TranscriptCorrectionEvent],
        segments: [TranscriptSegment],
        indexBySourceID: [UUID: Int]
    ) throws {
        var ownersByTarget: [UUID: [TranscriptCorrectionDomain: UUID]] = [:]
        let domains = TranscriptCorrectionDomainIndex(history: history)
        for correction in active {
            let domain: TranscriptCorrectionDomain
            do {
                domain = try domains.domain(of: correction)
            } catch {
                throw ComposeTranscriptError.invalidSupersession(correction.id)
            }
            for target in correction.targetSegmentIDs {
                var owners = ownersByTarget[target, default: [:]]
                let existing = domain == .structure
                    ? owners.values.first
                    : owners[domain] ?? owners[.structure]
                if let existing {
                    throw ComposeTranscriptError.overlappingTarget(
                        target,
                        existing,
                        correction.id)
                }
                owners[domain] = correction.id
                ownersByTarget[target] = owners
            }
            try validateKind(
                correction,
                segments: segments,
                indexBySourceID: indexBySourceID)
        }
    }

    static func validateKind(
        _ correction: TranscriptCorrectionEvent,
        segments: [TranscriptSegment],
        indexBySourceID: [UUID: Int]
    ) throws {
        let orderedTargets = correction.targetSegmentIDs.compactMap { indexBySourceID[$0] }
        let sortedTargets = orderedTargets.sorted()
        switch correction.kind {
        case .replaceText(let text, _):
            guard orderedTargets.count == 1,
                  TranscriptContentPolicy.hasLexicalContent(text)
            else {
                throw ComposeTranscriptError.invalidReplacement(correction.id)
            }
        case .changeSpeaker:
            guard orderedTargets.count == 1 else {
                throw ComposeTranscriptError.invalidTargets(correction.id)
            }
        case .split(let parts):
            guard orderedTargets.count == 1,
                  let source = orderedTargets.first.map({ segments[$0] }),
                  splitIsValid(parts, inside: source)
            else { throw ComposeTranscriptError.invalidSplit(correction.id) }
        case .merge(let replacementText, _):
            let targetSegments = sortedTargets.map { segments[$0] }
            guard orderedTargets.count >= 2,
                  orderedTargets == sortedTargets,
                  sortedTargets == Array(
                      sortedTargets[0]...sortedTargets[sortedTargets.count - 1]),
                  mergeTargetsAreCompatible(targetSegments),
                  replacementText.map(TranscriptContentPolicy.hasLexicalContent) ?? true
            else { throw ComposeTranscriptError.invalidMerge(correction.id) }
        case .suppress:
            guard orderedTargets.count == 1 else {
                throw ComposeTranscriptError.invalidTargets(correction.id)
            }
        case .restore:
            break
        }
    }

    static func validateGeneratedRowIDs(
        _ corrections: [TranscriptCorrectionEvent],
        sourceIDs: Set<UUID>
    ) throws {
        let generatedIDs = corrections.flatMap { correction -> [UUID] in
            switch correction.kind {
            case .replaceText, .changeSpeaker, .merge:
                [correction.id]
            case .split(let parts):
                parts.map(\.id)
            case .suppress, .restore:
                []
            }
        }
        let grouped = Dictionary(grouping: generatedIDs, by: { $0 })
        let duplicate = grouped
            .filter { $0.value.count > 1 }
            .map(\.key)
            .min { $0.uuidString < $1.uuidString }
        if let duplicate {
            throw ComposeTranscriptError.duplicateComposedRowID(duplicate)
        }
        if let collision = generatedIDs.first(where: sourceIDs.contains) {
            throw ComposeTranscriptError.duplicateComposedRowID(collision)
        }
    }

    static func composeRows(
        segments: [TranscriptSegment],
        corrections: [TranscriptCorrectionEvent],
        history: [TranscriptCorrectionEvent]
    ) throws -> [TranscriptRow] {
        let segmentByID = Dictionary(uniqueKeysWithValues: segments.map { ($0.id, $0) })
        let indexByID = Dictionary(
            uniqueKeysWithValues: segments.enumerated().map { ($0.element.id, $0.offset) })
        let correctionsByTarget = Dictionary(grouping: corrections.flatMap { correction in
            correction.targetSegmentIDs.map { ($0, correction) }
        }, by: \.0).mapValues { $0.map(\.1).sorted(by: correctionPrecedes) }
        var domainByCorrectionID: [UUID: TranscriptCorrectionDomain] = [:]
        let domains = TranscriptCorrectionDomainIndex(history: history)
        for correction in corrections {
            do {
                domainByCorrectionID[correction.id] = try domains.domain(of: correction)
            } catch {
                throw ComposeTranscriptError.invalidSupersession(correction.id)
            }
        }
        var rows: [TranscriptRow] = []
        var consumed = Set<UUID>()

        for segment in segments where !consumed.contains(segment.id) {
            guard let targetCorrections = correctionsByTarget[segment.id],
                  !targetCorrections.isEmpty
            else {
                rows.append(TranscriptRow(segment: segment))
                continue
            }
            if let structural = targetCorrections.first(where: {
                domainByCorrectionID[$0.id] == .structure
            }) {
                let targetSet = Set(structural.targetSegmentIDs)
                let targetSegments = structural.targetSegmentIDs
                    .sorted { (indexByID[$0] ?? 0) < (indexByID[$1] ?? 0) }
                    .compactMap { segmentByID[$0] }
                consumed.formUnion(targetSet)
                rows.append(contentsOf: correctedRows(
                    for: structural,
                    targetSegments: targetSegments))
            } else {
                rows.append(propertyCorrectedRow(
                    source: segment,
                    corrections: targetCorrections,
                    domainByCorrectionID: domainByCorrectionID))
            }
        }
        return rows
    }

    static func propertyCorrectedRow(
        source: TranscriptSegment,
        corrections: [TranscriptCorrectionEvent],
        domainByCorrectionID: [UUID: TranscriptCorrectionDomain]
    ) -> TranscriptRow {
        var text = source.text
        var language = source.language
        var speakerID = source.speakerID
        var confidence = source.confidence
        var effectiveCorrections: [TranscriptCorrectionEvent] = []

        for correction in corrections {
            switch correction.kind {
            case .replaceText(let replacement, let replacementLanguage):
                text = replacement
                language = replacementLanguage ?? source.language
                confidence = nil
                effectiveCorrections.append(correction)
            case .changeSpeaker(let replacementSpeakerID):
                speakerID = replacementSpeakerID
                effectiveCorrections.append(correction)
            case .restore:
                switch domainByCorrectionID[correction.id] {
                case .text:
                    text = source.text
                    language = source.language
                    confidence = source.confidence
                case .speaker:
                    speakerID = source.speakerID
                case .structure, .none:
                    break
                }
            case .split, .merge, .suppress:
                break
            }
        }

        return row(
            id: effectiveCorrections.last?.id ?? source.id,
            sources: [source],
            text: text,
            speakerID: speakerID,
            language: language,
            confidence: confidence)
    }

    static func correctedRows(
        for correction: TranscriptCorrectionEvent,
        targetSegments: [TranscriptSegment]
    ) -> [TranscriptRow] {
        switch correction.kind {
        case .replaceText(let text, let language):
            return [row(
                id: correction.id,
                sources: targetSegments,
                text: text,
                speakerID: targetSegments[0].speakerID,
                language: language ?? targetSegments[0].language,
                confidence: nil)]
        case .changeSpeaker(let speakerID):
            return [row(
                id: correction.id,
                sources: targetSegments,
                text: targetSegments[0].text,
                speakerID: speakerID,
                language: targetSegments[0].language,
                confidence: targetSegments[0].confidence)]
        case .split(let parts):
            return splitRows(parts, source: targetSegments[0])
        case .merge(let replacementText, let language):
            return [mergedRow(
                correctionID: correction.id,
                targetSegments: targetSegments,
                replacementText: replacementText,
                language: language)]
        case .suppress:
            return []
        case .restore:
            return targetSegments.map(TranscriptRow.init(segment:))
        }
    }

    static func splitRows(
        _ parts: [TranscriptCorrectionPart],
        source: TranscriptSegment
    ) -> [TranscriptRow] {
        parts.map { part in
            TranscriptRow(
                id: part.id,
                sourceSegmentIDs: [source.id],
                speakerID: part.speakerID,
                channel: source.channel,
                text: part.text,
                language: part.language,
                startTime: part.startTime,
                endTime: part.endTime,
                confidence: nil,
                isFinal: true)
        }
    }

    static func mergedRow(
        correctionID: UUID,
        targetSegments: [TranscriptSegment],
        replacementText: String?,
        language: String?
    ) -> TranscriptRow {
        let reading = mergedReading(targetSegments, replacementText: replacementText, language: language)
        let sourceConfidence = targetSegments.allSatisfy { $0.confidence != nil }
            ? targetSegments.compactMap(\.confidence).min()
            : nil
        return row(
            id: correctionID,
            sources: targetSegments,
            text: reading.text,
            speakerID: targetSegments[0].speakerID,
            language: reading.language,
            confidence: replacementText == nil ? sourceConfidence : nil)
    }

    static func row(
        id: UUID,
        sources: [TranscriptSegment],
        text: String,
        speakerID: SpeakerID?,
        language: String?,
        confidence: Double?
    ) -> TranscriptRow {
        TranscriptRow(
            id: id,
            sourceSegmentIDs: sources.map(\.id),
            speakerID: speakerID,
            channel: sources[0].channel,
            text: text,
            language: language,
            startTime: sources.map(\.startTime).min() ?? 0,
            endTime: sources.map(\.endTime).max() ?? 0,
            confidence: confidence,
            isFinal: true)
    }

    static func segmentPrecedes(_ lhs: TranscriptSegment, _ rhs: TranscriptSegment) -> Bool {
        if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
        if lhs.endTime != rhs.endTime { return lhs.endTime < rhs.endTime }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    static func correctionPrecedes(
        _ lhs: TranscriptCorrectionEvent,
        _ rhs: TranscriptCorrectionEvent
    ) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

/// Split and merge rules the structural search projection shares.
extension TranscriptRowComposition {
    /// Two or more uniquely identified parts that tile the source in order.
    static func splitIsValid(
        _ parts: [TranscriptCorrectionPart],
        inside source: TranscriptSegment
    ) -> Bool {
        guard parts.count >= 2, Set(parts.map(\.id)).count == parts.count else { return false }
        var priorEnd = source.startTime
        for part in parts {
            guard TranscriptContentPolicy.hasLexicalContent(part.text),
                  part.startTime.isFinite,
                  part.endTime.isFinite,
                  part.startTime == priorEnd,
                  part.endTime > part.startTime,
                  part.endTime <= source.endTime
            else { return false }
            priorEnd = part.endTime
        }
        return priorEnd == source.endTime
    }

    /// Ordered targets from one voice on one channel that do not overlap.
    static func mergeTargetsAreCompatible(_ targets: [TranscriptSegment]) -> Bool {
        Set(targets.map(\.speakerID)).count == 1
            && Set(targets.map(\.channel)).count == 1
            && zip(targets, targets.dropFirst()).allSatisfy { $0.endTime <= $1.startTime }
    }

    /// A merged row's text and language: the replacement when given, else the
    /// joined targets and the language they share.
    static func mergedReading(
        _ targets: [TranscriptSegment],
        replacementText: String?,
        language: String?
    ) -> (text: String, language: String?) {
        let candidate = targets[0].language
        let common = targets.allSatisfy { $0.language == candidate } ? candidate : nil
        return (replacementText ?? targets.map(\.text).joined(separator: " "), language ?? common)
    }
}

/// A timed transcript line that may name its speaker: an accepted segment or
/// a readable row.
public protocol AttributedTranscriptLine {
    var speakerID: SpeakerID? { get }
    var text: String { get }
    var startTime: TimeInterval { get }
    var endTime: TimeInterval { get }
}

extension TranscriptSegment: AttributedTranscriptLine {}
extension TranscriptRow: AttributedTranscriptLine {}
