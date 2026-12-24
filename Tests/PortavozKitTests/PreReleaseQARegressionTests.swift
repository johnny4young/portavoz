import ApplicationKit
import AudioPlaybackKit
import Foundation
import IntegrationsKit
import IntelligenceKit
import PDFKit
import PortavozCore
import StorageKit
import XCTest

@testable import IntegrationsKit
@testable import IntelligenceKit

final class PreReleaseQARegressionTests: XCTestCase {
    // MARK: - A1: MLXSummaryRuntime.release() without prior load

    func testMLXSummaryRuntimeReleaseWithoutLoadDoesNotCrash() async {
        #if EmbeddedMLX
        let runtime = MLXSummaryRuntime()
        await runtime.release()
        await runtime.release()
        #endif
    }

    // MARK: - M4: RecordingsLocation.migrateRoot with unavailable custom root

    func testMigrateRootRefusesEveryDestinationWhileCustomRootIsUnavailable() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qa-recordings-m4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let defaultRoot = root.appendingPathComponent("Default", isDirectory: true)
        let missingCustom = root.appendingPathComponent("UnpluggedDrive", isDirectory: true)
        let otherTarget = root.appendingPathComponent("NewDrive", isDirectory: true)
        try FileManager.default.createDirectory(at: defaultRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherTarget, withIntermediateDirectories: true)

        let markerURL = defaultRoot.appendingPathComponent("recordings-root.txt")
        let location = RecordingsLocation(defaultRoot: defaultRoot, markerURL: markerURL)
        try missingCustom.path.write(to: markerURL, atomically: true, encoding: .utf8)

        XCTAssertEqual(location.unavailableConfiguredRoot()?.path, missingCustom.path)

        for destination in [otherTarget, nil] {
            XCTAssertThrowsError(try location.migrateRoot(to: destination)) { error in
                guard case RecordingsMigrationError.customRootUnavailable(let unavailable) = error else {
                    return XCTFail("Expected customRootUnavailable, got \(error)")
                }
                XCTAssertEqual(unavailable.path, missingCustom.path)
            }
        }
        // Marker must stay untouched after refusal.
        let preserved = try String(contentsOf: markerURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(preserved, missingCustom.path)

        // A reachable folder is never forgotten; a missing one is, for dead-drive recovery.
        try FileManager.default.createDirectory(at: missingCustom, withIntermediateDirectories: true)
        XCTAssertFalse(try location.forgetUnavailableRoot())
        XCTAssertEqual(location.currentRoot().path, missingCustom.path)
        try FileManager.default.removeItem(at: missingCustom)
        XCTAssertTrue(try location.forgetUnavailableRoot())
        XCTAssertNil(location.unavailableConfiguredRoot())
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
    }

    // MARK: - M5 & B7: Non-blocking lock skip & didMutateStorage

    func testBatchAndMaintenanceSkipFolderLockedByRefineAndCountZeroByteCompression() async throws {
        let lock = MeetingAudioDirectoryLock()
        let leases = MeetingAudioPlaybackLeaseRegistry()
        let mutex = RecordingStorageOperationMutex()
        let dirA = "Audio/meeting-a"
        let dirB = "Audio/meeting-b"
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("qa-m5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: tempRoot.appendingPathComponent(dirA, isDirectory: true),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: tempRoot.appendingPathComponent(dirB, isDirectory: true),
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let wavA = tempRoot.appendingPathComponent("\(dirA)/microphone.wav")
        let wavB = tempRoot.appendingPathComponent("\(dirB)/microphone.wav")
        try Data(repeating: 0x1, count: 64).write(to: wavA)
        try Data(repeating: 0x2, count: 64).write(to: wavB)

        let resolver = StubChannelResolver(root: tempRoot)
        let zeroSavingsCompressor = ZeroSavingsStubCompressor()
        let admission = AlwaysAllowBatchAdmission()

        let batch = CompressMeetingLibraryBatch(
            candidates: StubCandidates(directories: [dirA, dirB]),
            scanner: StubFootprintScanner(directories: [dirA, dirB]),
            resolver: resolver,
            compressor: zeroSavingsCompressor,
            compressionAdmission: admission,
            assetStore: nil,
            directoryLock: lock,
            playbackLeases: leases,
            storageMutex: mutex)

        // Hold dirA's folder lock to simulate an in-flight Refine.
        let result = try await lock.withLock(dirA) {
            try await batch.execute(CompressMeetingLibraryBatchRequest(directories: [dirA, dirB]))
        }
        // dirA skipped immediately without blocking; dirB compressed even with 0 bytes freed (B7).
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.compressedCount, 1)
        XCTAssertEqual(result.bytesFreed, 0)
        XCTAssertEqual(result.failedCount, 0)

        // Maintenance sweep also skips dirA without waiting behind Refine.
        let maintenance = RunAudioStorageMaintenance(
            candidates: StubCandidates(directories: [dirA, dirB]),
            scanner: StubFootprintScanner(directories: [dirA, dirB]),
            retentionStore: StubRetentionStore(),
            retentionFiles: StubRetentionFiles(),
            resolver: resolver,
            compressor: zeroSavingsCompressor,
            compressionAdmission: admission,
            assetStore: nil,
            directoryLock: lock,
            playbackLeases: leases,
            storageMutex: mutex)
        let sweep = try await lock.withLock(dirA) {
            try await maintenance.execute(RunAudioStorageMaintenanceRequest(
                autoCompression: .after7Days,
                retention: .keep,
                now: Date(timeIntervalSince1970: 2_000_000_000)))
        }
        XCTAssertEqual(sweep.skippedCount, 1)
        XCTAssertEqual(sweep.compressedCount, 1)
        XCTAssertTrue(sweep.didMutateStorage)
    }

    func testCompressionResultDistinguishesReconciliationSavingsAndNoOp() async throws {
        let resultNoOp = MeetingAudioCompressionResult(bytesFreed: 0)
        XCTAssertFalse(resultNoOp.didMutateStorage)

        let resultReconcile = MeetingAudioCompressionResult(bytesFreed: 1_024)
        XCTAssertTrue(resultReconcile.didMutateStorage)

        let resultZeroSavings = MeetingAudioCompressionResult(bytesFreed: 0, didMutateStorage: true)
        XCTAssertTrue(resultZeroSavings.didMutateStorage)
    }

    // MARK: - M10 & M11: PDF GFM table widths and oversized row pagination

    func testPDFTableColumnWidthsFitPrintableWidthAndKeepEqualColumnsSymmetric() {
        let headers = (1...10).map { "C\($0)" }
        let narrow = Array(repeating: "ok", count: 8)
        let wide = String(repeating: "long-value ", count: 40)
        let table = MarkdownTable(
            headers: headers,
            alignments: Array(repeating: .left, count: 10),
            rows: [narrow + [wide, wide]])

        let totalWidth: CGFloat = 504
        let widths = MeetingExporter.pdfTableColumnWidths(for: table, totalWidth: totalWidth)
        XCTAssertEqual(widths.count, 10)
        XCTAssertLessThanOrEqual(widths.reduce(0, +), totalWidth + 0.01)
        XCTAssertEqual(widths[8], widths[9], accuracy: 0.01)
    }

    func testPDFTableWithOversizedFirstRowNeverLeavesOrphanHeaderAtTopOrMidPage() throws {
        let hugeCell = (1...180).map { "Sentence \($0) with enough words to wrap across lines." }
            .joined(separator: " ")
        let topMarkdown = """
        | Item | Details |
        | --- | --- |
        | Alpha | \(hugeCell) |
        """
        let topPDF = try XCTUnwrap(PDFDocument(data: try MeetingExporter.pdf(fromMarkdown: topMarkdown)))
        let firstPageText = topPDF.page(at: 0)?.string ?? ""
        XCTAssertTrue(firstPageText.contains("Item"))
        XCTAssertTrue(
            firstPageText.contains("Alpha") || firstPageText.contains("Sentence 1"),
            "First page must not contain an orphaned table header without body content")

        // Mid-page table whose first row exceeds the remaining height on page 1.
        let intro = (1...10).map { "Intro paragraph \($0) adding vertical height before the table." }
            .joined(separator: "\n\n")
        let midMarkdown = """
        \(intro)

        | Key | Notes |
        | --- | --- |
        | RowOne | \(hugeCell) |
        """
        let midPDF = try XCTUnwrap(PDFDocument(data: try MeetingExporter.pdf(fromMarkdown: midMarkdown)))
        for pageIndex in 0..<midPDF.pageCount {
            let text = midPDF.page(at: pageIndex)?.string ?? ""
            if text.contains("Key") && text.contains("Notes") {
                XCTAssertTrue(
                    text.contains("RowOne") || text.contains("Sentence"),
                    "Page \(pageIndex) must not leave an orphaned header without row content")
            }
        }
    }

    // MARK: - M13, B8, B9: Glossary decode order, JSON shape validation & PromptFactory budget

    func testGlossaryDecodePreservesFlatOrderAndDistinctAccentedEntries() {
        let typed = [
            GlossaryEntry(canonical: "Gamma", kind: .product),
            GlossaryEntry(canonical: "Peña", kind: .person)
        ]
        let json = GlossaryStore.encode(typed)
        let decoded = GlossaryStore.decode(entriesJSON: json, fallbackFlat: "Alpha, Beta, Gamma, Pena, Peña")
        XCTAssertEqual(decoded.map(\.canonical), ["Alpha", "Beta", "Gamma", "Pena", "Peña"])
        XCTAssertEqual(decoded[2].kind, .product)
        XCTAssertEqual(decoded[3].kind, .term)
        XCTAssertEqual(decoded[4].kind, .person)
    }

    func testGlossaryIsValidEncodingRejectsMalformedJSONAndAllowsUnknownFutureKinds() {
        XCTAssertFalse(GlossaryStore.isValidEncoding("[123, {\"garbage\": true}]"))
        XCTAssertFalse(GlossaryStore.isValidEncoding("[{\"canonical\": \"\"}]"))
        XCTAssertFalse(GlossaryStore.isValidEncoding("[{\"canonical\": \"Acme\", \"kind\": 42}]"))
        XCTAssertFalse(GlossaryStore.isValidEncoding("[{\"canonical\": \"Acme\", \"aliases\": \"bad\"}]"))

        // Forward compatibility: unknown future `kind` string still passes validation.
        let futureOnly = "[{\"canonical\":\"Portavoz\",\"kind\":\"futureKind\",\"aliases\":[\"Portavox\"]}]"
        XCTAssertTrue(GlossaryStore.isValidEncoding(futureOnly))
    }

    func testPromptFactoryGlossaryPrioritizesTypedEntriesAndKeepsNonHumanRuleWithTerms() {
        // B9 + M13: >40 flat terms ahead of a typed org must not evict the typed org.
        let flat = (1...45).map { "FlatTerm\($0)" }
        let org = GlossaryEntry(canonical: "Cognosos", kind: .organization, roleOrNote: "IoT")
        let directiveWithManyFlat = PromptFactory.languageDirective(
            targetLanguage: "en",
            glossary: flat,
            glossaryEntries: [org])
        XCTAssertTrue(directiveWithManyFlat.contains("Cognosos"))
        XCTAssertTrue(directiveWithManyFlat.contains("Organizations/Products"))
        XCTAssertTrue(directiveWithManyFlat.contains("never assign them as speakers"))

        // Plain terms give way before an alias the user wrote.
        let aliased = PromptFactory.languageDirective(
            targetLanguage: "en",
            glossary: (1...39).map { "PlainTerm\($0)" },
            glossaryEntries: [GlossaryEntry(canonical: "Srikant", kind: .person, aliases: ["Sri"])])
        XCTAssertTrue(aliased.contains("Sri → Srikant"))
        XCTAssertFalse(aliased.contains("PlainTerm39"))

        // 40 long organizations > 600 chars: survives within budget and keeps both
        // the terms list and the Organizations/Products rule in lockstep.
        let orgs = (0..<40).map {
            GlossaryEntry(
                canonical: "OrgName\($0)",
                kind: .organization,
                aliases: ["Alias\($0)"],
                roleOrNote: String(repeating: "x", count: 55))
        }
        let prefix = "Write every part of the output in English, regardless of the language spoken in the meeting. "
        let directive = PromptFactory.languageDirective(
            targetLanguage: "en",
            glossary: [],
            glossaryEntries: orgs)
        XCTAssertLessThanOrEqual(directive.count, prefix.count + 600)
        XCTAssertTrue(directive.contains("Keep these terms exactly as written"))
        XCTAssertTrue(directive.contains("Organizations/Products"))
        XCTAssertTrue(directive.contains("never assign them as speakers"))
    }
}

// MARK: - Minimal stubs for M5/B7

private struct StubChannelResolver: MeetingAudioChannelResolving {
    let root: URL

    func resolve(relativeAudioDirectory: String) throws -> MeetingAudioChannels {
        let dir = root.appendingPathComponent(relativeAudioDirectory, isDirectory: true)
        return MeetingAudioChannels(
            system: nil,
            microphone: dir.appendingPathComponent("microphone.wav"))
    }

    func resolveDirectory(relativeAudioDirectory: String) throws -> URL? {
        root.appendingPathComponent(relativeAudioDirectory, isDirectory: true)
    }
}

private struct ZeroSavingsStubCompressor: MeetingAudioCompressing {
    func totalBytes(of files: [URL]) -> Int64 { 64 }
    func compress(_ sources: [URL]) async throws -> [URL] { sources }
}

private struct AlwaysAllowBatchAdmission:
    MeetingAudioBatchCompressionChecking,
    MeetingAudioAutoCompressionChecking {
    func canCompressMeetingAudio(relativeAudioDirectory: String) async throws -> Bool { true }
    func canBatchCompressMeetingAudio(relativeAudioDirectory: String) async throws -> Bool { true }
    func canAutoCompressMeetingAudio(
        relativeAudioDirectory: String,
        olderThan cutoff: Date
    ) async throws -> Bool { true }
}

private struct StubCandidates: AudioCompressionCandidateListing {
    let directories: [String]
    func audioCompressionCandidates() async throws -> [AudioCompressionCandidate] {
        directories.map {
            AudioCompressionCandidate(
                meetingID: MeetingID(),
                relativeAudioDirectory: $0,
                startedAt: Date(timeIntervalSince1970: 1_000_000),
                settledAnchorDate: Date(timeIntervalSince1970: 1_000_000),
                channelAssets: [])
        }
    }
}

private struct StubFootprintScanner: RecordingStorageFootprintScanning {
    let directories: [String]
    func unavailableCustomRootPath() async -> String? { nil }
    func scanAudioStorage(candidates: [AudioCompressionCandidate]) async throws -> RecordingStorageRawScan {
        RecordingStorageRawScan(
            totalAudioBytes: 128,
            unavailableCustomRootPath: nil,
            compressibleCandidates: candidates.map {
                ScannedCompressibleCandidate(
                    meetingID: $0.meetingID,
                    relativeAudioDirectory: $0.relativeAudioDirectory,
                    losslessChannels: [
                        ScannedLosslessChannel(
                            channel: .microphone,
                            byteCount: 64,
                            durationSeconds: 1.0,
                            sampleRate: 16_000,
                            channelCount: 1)
                    ])
            })
    }
}

private struct StubRetentionStore: AudioRetentionStore {
    func audioRetentionCandidates(olderThan cutoff: Date) async throws -> [AudioRetentionCandidate] { [] }
    func countAudioRetentionCandidates(olderThan cutoff: Date) async throws -> Int { 0 }
    func canClearExpiredMeetingAudio(
        meetingID: MeetingID,
        relativeAudioDirectory: String,
        olderThan cutoff: Date
    ) async throws -> Bool { false }
    func clearExpiredMeetingAudio(
        meetingID: MeetingID,
        relativeAudioDirectory: String,
        at timestamp: Date
    ) async throws -> Bool { false }
}

private struct StubRetentionFiles: AudioRetentionFiles {
    func unavailableCustomRootPath() async -> String? { nil }
    func removeAudioDirectory(_ relativePath: String) async throws {}
}
