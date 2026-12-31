import ApplicationKit
import Foundation
import PortavozCore
import XCTest

final class PublishMeetingContentUseCaseTests: XCTestCase {
    func testPrepareDocumentPreservesReleasedFilenameAndExactBytes() async throws {
        let fixture = PublishingFixture(title: "Weekly Sync / Q3")
        let useCase = PrepareMeetingDocument(
            library: fixture.library,
            documents: MeetingDocumentsFake())

        let markdown = try await useCase.execute(.init(
            meetingID: fixture.meetingID,
            format: .markdown))
        let pdf = try await useCase.execute(.init(
            meetingID: fixture.meetingID,
            format: .pdf))
        let srt = try await useCase.execute(.init(
            meetingID: fixture.meetingID,
            format: .srt))
        let vtt = try await useCase.execute(.init(
            meetingID: fixture.meetingID,
            format: .vtt))

        XCTAssertEqual(markdown.filename, "Weekly Sync / Q3.md")
        XCTAssertEqual(markdown.meetingTitle, "Weekly Sync / Q3")
        XCTAssertEqual(markdown.data, Data("# Weekly Sync".utf8))
        XCTAssertEqual(pdf.filename, "Weekly Sync / Q3.pdf")
        XCTAssertEqual(pdf.meetingTitle, "Weekly Sync / Q3")
        XCTAssertEqual(pdf.data, Data([1, 2, 3]))
        XCTAssertEqual(srt.filename, "Weekly Sync / Q3.srt")
        XCTAssertEqual(srt.meetingTitle, "Weekly Sync / Q3")
        XCTAssertEqual(srt.data, Data("1\nfixture".utf8))
        XCTAssertEqual(vtt.filename, "Weekly Sync / Q3.vtt")
        XCTAssertEqual(vtt.meetingTitle, "Weekly Sync / Q3")
        XCTAssertEqual(vtt.data, Data("WEBVTT\n\nfixture".utf8))
    }

    func testATranslatedExportSwapsOnlyTranslatedRowsAndNamesItsLanguage() async throws {
        let meeting = Meeting(title: "Weekly", startedAt: Date(timeIntervalSince1970: 1_000))
        let spanish = TranscriptSegment(
            meetingID: meeting.id, channel: .system, text: "Hola a todos", language: "es",
            startTime: 0, endTime: 2, isFinal: true)
        let english = TranscriptSegment(
            meetingID: meeting.id, channel: .system, text: "Already English", language: "en",
            startTime: 3, endTime: 4, isFinal: true)
        let translation = TranscriptTranslation(
            meetingID: meeting.id, targetLanguage: "en", sourceTranscriptRevision: meeting.transcriptRevision,
            sourceCorrectionRevision: .accepted, lines: [spanish.id: "Hello everyone"], createdAt: Date())
        let detail = MeetingLibraryDetail(
            meeting: meeting, speakers: [], segments: [spanish, english], summary: nil, summaryVersion: nil,
            translations: [translation])
        let documents = MeetingDocumentsFake()
        let useCase = PrepareMeetingDocument(
            library: QueryMeetingLibrary(reader: PublishingReaderFake(detail: detail)), documents: documents)

        let translated = try await useCase.execute(.init(
            meetingID: meeting.id, format: .markdown, options: MeetingDocumentOptions(translationLanguage: "en")))
        let original = try await useCase.execute(.init(meetingID: meeting.id, format: .markdown))

        XCTAssertEqual(translated.filename, "Weekly (en).md")
        XCTAssertEqual(original.filename, "Weekly.md")
        let contents = await documents.contents
        XCTAssertEqual(contents.first?.segments.map(\.text), ["Hello everyone", "Already English"])
        XCTAssertEqual(contents.first?.segments.map(\.language), ["en", "en"])
        XCTAssertEqual(contents.first?.translationLanguage, "en")
        XCTAssertEqual(contents.last?.segments.map(\.text), ["Hola a todos", "Already English"])
        XCTAssertNil(contents.last?.translationLanguage)
    }

    func testAMissingOrOutOfDateTranslationIsNeverExported() async throws {
        let meeting = Meeting(title: "Weekly", startedAt: Date(timeIntervalSince1970: 1_000))
        let segment = TranscriptSegment(
            meetingID: meeting.id, channel: .system, text: "Hola a todos", language: "es",
            startTime: 0, endTime: 2, isFinal: true)
        let olderReading = TranscriptTranslation(
            meetingID: meeting.id, targetLanguage: "en", sourceTranscriptRevision: meeting.transcriptRevision + 1,
            sourceCorrectionRevision: .accepted, lines: [segment.id: "Hello everyone"], createdAt: Date())
        let detail = MeetingLibraryDetail(
            meeting: meeting, speakers: [], segments: [segment], summary: nil, summaryVersion: nil,
            translations: [olderReading])
        let documents = MeetingDocumentsFake()
        let useCase = PrepareMeetingDocument(
            library: QueryMeetingLibrary(reader: PublishingReaderFake(detail: detail)), documents: documents)
        for language in ["en", "es"] {
            do {
                _ = try await useCase.execute(.init(
                    meetingID: meeting.id, format: .srt,
                    options: MeetingDocumentOptions(translationLanguage: language)))
                XCTFail("\(language) has no current translation")
            } catch ExportMeetingDocumentError.translationUnavailable {}
        }
        let rendered = await documents.contents
        XCTAssertTrue(rendered.isEmpty, "Nothing is rendered from a translation of another reading")
    }

    func testDocumentFormatsOwnTheirAcceptedFileExtensions() {
        XCTAssertEqual(MeetingDocumentFormat(fileExtension: "md"), .markdown)
        XCTAssertEqual(MeetingDocumentFormat(fileExtension: "MARKDOWN"), .markdown)
        XCTAssertEqual(MeetingDocumentFormat(fileExtension: "PDF"), .pdf)
        XCTAssertEqual(MeetingDocumentFormat(fileExtension: "srt"), .srt)
        XCTAssertEqual(MeetingDocumentFormat(fileExtension: "VTT"), .vtt)
        XCTAssertNil(MeetingDocumentFormat(fileExtension: "txt"))
        XCTAssertEqual(MeetingDocumentFormat.markdown.filenameExtension, "md")
        XCTAssertEqual(MeetingDocumentFormat.srt.subtitleFormat, .srt)
        XCTAssertNil(MeetingDocumentFormat.pdf.subtitleFormat)
    }

    func testPrepareDocumentRejectsMissingMeetingBeforeRendering() async {
        let documents = MeetingDocumentsFake()
        let useCase = PrepareMeetingDocument(
            library: QueryMeetingLibrary(reader: PublishingReaderFake(detail: nil)),
            documents: documents)

        do {
            _ = try await useCase.execute(.init(
                meetingID: MeetingID(),
                format: .markdown))
            XCTFail("expected missing meeting")
        } catch let error as ExportMeetingDocumentError {
            XCTAssertEqual(error, .meetingNotFound)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        let markdownCalls = await documents.markdownCalls
        XCTAssertEqual(markdownCalls, 0)
    }

    func testPrepareSubtitleDoesNotRenderAnUnrelatedMarkdownDocument() async throws {
        let fixture = PublishingFixture()
        let documents = MeetingDocumentsFake()
        let useCase = PrepareMeetingDocument(
            library: fixture.library,
            documents: documents)

        let document = try await useCase.execute(.init(
            meetingID: fixture.meetingID,
            format: .srt))

        XCTAssertEqual(document.filename, "Weekly Sync.srt")
        let markdownCalls = await documents.markdownCalls
        let subtitleFormats = await documents.subtitleFormats
        XCTAssertEqual(markdownCalls, 0)
        XCTAssertEqual(subtitleFormats, [.srt])
    }

    func testExportReturnsMarkdownWithoutTouchingFilesystem() async throws {
        let fixture = PublishingFixture()
        let files = OutputFilesSpy()
        let useCase = ExportMeetingDocument(
            library: fixture.library,
            documents: MeetingDocumentsFake(),
            files: files)

        let result = try await useCase.execute(ExportMeetingDocumentRequest(
            meetingID: fixture.meetingID,
            format: .markdown))

        XCTAssertEqual(result, .markdown("# Weekly Sync"))
        let writes = await files.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testExportWritesRequestedFormatAndRequiresPDFDestination() async throws {
        let fixture = PublishingFixture()
        let files = OutputFilesSpy()
        let useCase = ExportMeetingDocument(
            library: fixture.library,
            documents: MeetingDocumentsFake(),
            files: files)
        let destination = URL(fileURLWithPath: "/tmp/meeting.pdf")

        let result = try await useCase.execute(ExportMeetingDocumentRequest(
            meetingID: fixture.meetingID,
            format: .pdf,
            outputURL: destination))

        XCTAssertEqual(result, .written(path: destination.path, bytes: 3))
        let writes = await files.writes
        XCTAssertEqual(writes.map(\.url), [destination])
        do {
            _ = try await useCase.execute(ExportMeetingDocumentRequest(
                meetingID: fixture.meetingID,
                format: .pdf))
            XCTFail("expected output requirement")
        } catch let error as ExportMeetingDocumentError {
            XCTAssertEqual(error, .outputFileRequired)
        }
    }

    func testSubtitleExportDoesNotRenderAnUnrelatedMarkdownDocument() async throws {
        let fixture = PublishingFixture()
        let documents = MeetingDocumentsFake()
        let files = OutputFilesSpy()
        let useCase = ExportMeetingDocument(
            library: fixture.library,
            documents: documents,
            files: files)
        let destination = URL(fileURLWithPath: "/tmp/meeting.vtt")

        let result = try await useCase.execute(ExportMeetingDocumentRequest(
            meetingID: fixture.meetingID,
            format: .vtt,
            outputURL: destination))

        XCTAssertEqual(
            result,
            .written(path: destination.path, bytes: Data("WEBVTT\n\nfixture".utf8).count))
        let markdownCalls = await documents.markdownCalls
        let subtitleFormats = await documents.subtitleFormats
        XCTAssertEqual(markdownCalls, 0)
        XCTAssertEqual(subtitleFormats, [.vtt])
    }

    func testCorrectedDocumentUsesComposedRowsAndOmitsAStaleSummary() async throws {
        let meeting = correctionMeeting()
        let source = correctionSegment(meeting: meeting, id: correctionID(2))
        let correction = correctionEvent(
            meeting: meeting,
            id: correctionID(10),
            sourceID: source.id,
            kind: .replaceText(text: "Hola, probando.", language: "es"))
        let detail = MeetingLibraryDetail(
            meeting: meeting,
            speakers: [],
            segments: [source],
            corrections: [correction],
            summary: SummaryDraft(
                meetingID: meeting.id,
                recipeID: Recipe.general.id,
                language: "en",
                markdown: "Stale summary",
                actionItems: []),
            summaryVersion: 3)
        let documents = MeetingDocumentsFake()
        let useCase = PrepareMeetingDocument(
            library: QueryMeetingLibrary(reader: PublishingReaderFake(detail: detail)),
            documents: documents)

        _ = try await useCase.execute(.init(
            meetingID: meeting.id,
            format: .markdown,
            options: MeetingDocumentOptions(includeCorrectionProvenance: true)))

        let renderedContents = await documents.contents
        let content = try XCTUnwrap(renderedContents.first)
        XCTAssertEqual(content.segments.map(\.text), ["Hola, probando."])
        XCTAssertEqual(content.segments.map(\.language), ["es"])
        XCTAssertEqual(content.segments.map(\.startTime), [12])
        XCTAssertEqual(content.segments.map(\.endTime), [18])
        XCTAssertNil(content.summary)
        XCTAssertNil(content.summaryVersion)
        let provenance = try XCTUnwrap(content.correctionProvenance)
        let exportedSegment = try XCTUnwrap(content.segments.first)
        XCTAssertEqual(provenance.baseTranscriptRevision, meeting.transcriptRevision)
        XCTAssertEqual(provenance.activeCorrectionIDs, [correction.id])
        XCTAssertEqual(
            provenance.sourceSegmentIDsByExportedSegmentID[exportedSegment.id],
            [source.id])
    }

    func testSplitExportPreservesOriginalTimelineAndMakesProvenanceOptIn() async throws {
        let meeting = correctionMeeting()
        let source = correctionSegment(meeting: meeting, id: correctionID(2))
        let firstPartID = correctionID(11)
        let secondPartID = correctionID(12)
        let split = correctionEvent(
            meeting: meeting,
            id: correctionID(10),
            sourceID: source.id,
            kind: .split([
                TranscriptCorrectionPart(
                    id: firstPartID,
                    text: "Primera parte",
                    speakerID: nil,
                    language: "es",
                    startTime: 12,
                    endTime: 14.5),
                TranscriptCorrectionPart(
                    id: secondPartID,
                    text: "segunda parte",
                    speakerID: nil,
                    language: "es",
                    startTime: 14.5,
                    endTime: 18),
            ]))
        let revision = try TranscriptCorrectionRevision.current(
            meetingID: meeting.id,
            baseTranscriptRevision: meeting.transcriptRevision,
            history: [split])
        let summary = SummaryDraft(
            meetingID: meeting.id,
            recipeID: Recipe.general.id,
            language: "es",
            markdown: "Resumen vigente",
            actionItems: [])
        let detail = MeetingLibraryDetail(
            meeting: meeting,
            speakers: [],
            segments: [source],
            corrections: [split],
            summary: summary,
            summaryVersion: 4,
            summaryCorrectionSource: .revision(revision))
        let documents = MeetingDocumentsFake()
        let useCase = PrepareMeetingDocument(
            library: QueryMeetingLibrary(reader: PublishingReaderFake(detail: detail)),
            documents: documents)

        _ = try await useCase.execute(.init(
            meetingID: meeting.id,
            format: .markdown))
        _ = try await useCase.execute(.init(
            meetingID: meeting.id,
            format: .markdown,
            options: MeetingDocumentOptions(includeCorrectionProvenance: true)))

        let contents = await documents.contents
        XCTAssertEqual(contents.count, 2)
        XCTAssertEqual(contents[0].segments.map(\.id), [firstPartID, secondPartID])
        XCTAssertEqual(contents[0].segments.map(\.startTime), [12, 14.5])
        XCTAssertEqual(contents[0].segments.map(\.endTime), [14.5, 18])
        XCTAssertEqual(contents[0].summary?.meetingID, summary.meetingID)
        XCTAssertEqual(contents[0].summary?.markdown, summary.markdown)
        XCTAssertEqual(contents[0].summaryVersion, 4)
        XCTAssertNil(contents[0].correctionProvenance)
        let provenance = try XCTUnwrap(contents[1].correctionProvenance)
        XCTAssertEqual(provenance.sourceSegmentIDsByExportedSegmentID, [
            firstPartID: [source.id],
            secondPartID: [source.id],
        ])
    }

    func testDocumentProjectionRejectsCorrectionRevisionMismatch() async {
        let meeting = correctionMeeting()
        let source = correctionSegment(meeting: meeting, id: correctionID(2))
        let correction = correctionEvent(
            meeting: meeting,
            id: correctionID(10),
            sourceID: source.id,
            kind: .replaceText(text: "Corrected", language: "en"))
        let detail = MeetingLibraryDetail(
            meeting: meeting,
            speakers: [],
            segments: [source],
            corrections: [correction],
            correctionRevision: .accepted,
            summary: nil,
            summaryVersion: nil)
        let documents = MeetingDocumentsFake()
        let useCase = PrepareMeetingDocument(
            library: QueryMeetingLibrary(reader: PublishingReaderFake(detail: detail)),
            documents: documents)

        do {
            _ = try await useCase.execute(.init(
                meetingID: meeting.id,
                format: .markdown))
            XCTFail("expected fail-closed correction projection")
        } catch let error as ExportMeetingDocumentError {
            XCTAssertEqual(error, .invalidCorrectionSnapshot)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        let renderedContents = await documents.contents
        XCTAssertTrue(renderedContents.isEmpty)
    }

    func testOutputRequirementCopyAppliesToEveryNonStreamingFormat() {
        XCTAssertEqual(
            ExportMeetingDocumentError.outputFileRequired.errorDescription,
            "this export format requires --out <path>")
    }

    func testExplicitPublisherReceivesSluggedCurrentDocument() async throws {
        let fixture = PublishingFixture(title: "Weekly Sync / Q3")
        let publisher = MeetingDocumentPublisherSpy()
        let progress = DocumentPublishingProgressRecorder()
        let useCase = ExportMeetingDocument(
            library: fixture.library,
            documents: MeetingDocumentsFake(),
            publisher: publisher)

        let result = try await useCase.execute(ExportMeetingDocumentRequest(
            meetingID: fixture.meetingID,
            format: .markdown
        ) { event in
            await progress.append(event)
        })

        XCTAssertEqual(result, .published(URL(string: "https://example.test/gist")!))
        let publishedCall = await publisher.call
        let call = try XCTUnwrap(publishedCall)
        XCTAssertEqual(call.meetingID, fixture.meetingID)
        XCTAssertEqual(call.markdown, "# Weekly Sync")
        XCTAssertEqual(call.filename, "weekly-sync-q3.md")
        XCTAssertEqual(call.description, "Weekly Sync / Q3")
        let progressEvents = await progress.events
        XCTAssertEqual(progressEvents, [.publishing])
        let preparationCount = await publisher.preparationCount
        XCTAssertEqual(preparationCount, 1)
    }

    func testExportRejectsMissingMeetingBeforeRendering() async {
        let reader = PublishingReaderFake(detail: nil)
        let documents = MeetingDocumentsFake()
        let useCase = ExportMeetingDocument(
            library: QueryMeetingLibrary(reader: reader),
            documents: documents,
            files: OutputFilesSpy())

        do {
            _ = try await useCase.execute(ExportMeetingDocumentRequest(
                meetingID: MeetingID(),
                format: .markdown))
            XCTFail("expected missing meeting")
        } catch let error as ExportMeetingDocumentError {
            XCTAssertEqual(error, .meetingNotFound)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        let markdownCalls = await documents.markdownCalls
        XCTAssertEqual(markdownCalls, 0)
    }

    func testActionItemPublishingKeepsPendingOrderAndOwnerNames() async throws {
        let fixture = PublishingFixture(includeSummary: true)
        let publisher = ActionItemPublisherSpy()
        let progress = PublishingProgressRecorder()
        let useCase = PublishMeetingActionItems(
            library: fixture.library,
            publisher: publisher)

        let result = try await useCase.execute(PublishMeetingActionItemsRequest(
            meetingID: fixture.meetingID
        ) { event in
            await progress.append(event)
        })

        guard case .published(let published) = result
        else { return XCTFail("expected published actions") }
        XCTAssertEqual(published.map(\.text), ["Ship build", "Write notes"])
        let progressEvents = await progress.events
        XCTAssertEqual(progressEvents, [.publishing(count: 2)])
        let calls = await publisher.calls
        XCTAssertEqual(calls.map(\.ownerName), ["Ana", nil])
        XCTAssertEqual(calls.map(\.meetingTitle), ["Weekly Sync", "Weekly Sync"])
        let preparationCount = await publisher.preparationCount
        XCTAssertEqual(preparationCount, 1)
    }

    func testActionItemPublishingReturnsTypedEmptyAndMissingStates() async throws {
        let noPending = PublishingFixture(includeSummary: true, allDone: true)
        let publisher = ActionItemPublisherSpy()
        let useCase = PublishMeetingActionItems(
            library: noPending.library,
            publisher: publisher)
        let result = try await useCase.execute(.init(meetingID: noPending.meetingID))
        XCTAssertEqual(result, .noPendingItems)
        let publishedCalls = await publisher.calls
        XCTAssertTrue(publishedCalls.isEmpty)
        let noPendingPreparationCount = await publisher.preparationCount
        XCTAssertEqual(noPendingPreparationCount, 0)

        let missing = PublishMeetingActionItems(
            library: QueryMeetingLibrary(reader: PublishingReaderFake(detail: nil)),
            publisher: publisher)
        do {
            _ = try await missing.execute(.init(meetingID: MeetingID()))
            XCTFail("expected missing summary")
        } catch let error as PublishMeetingActionItemsError {
            XCTAssertEqual(error, .meetingOrSummaryNotFound)
        }
        let missingPreparationCount = await publisher.preparationCount
        XCTAssertEqual(missingPreparationCount, 0)
    }

    func testSegmentWordsAreRequestedOnlyForUntranslatedSubtitles() async throws {
        let meeting = correctionMeeting()
        let seg = correctionSegment(meeting: meeting, id: correctionID(3))
        let translation = TranscriptTranslation(
            meetingID: meeting.id,
            targetLanguage: "es",
            sourceTranscriptRevision: meeting.transcriptRevision,
            sourceCorrectionRevision: .accepted,
            lines: [seg.id: "Palabras originales"],
            createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        let detail = MeetingLibraryDetail(
            meeting: meeting,
            speakers: [],
            segments: [seg],
            summary: nil,
            summaryVersion: nil,
            translations: [translation])
        let reader = PublishingReaderFake(detail: detail)
        let library = QueryMeetingLibrary(reader: reader)
        let documents = MeetingDocumentsFake()
        let files = OutputFilesSpy()

        let prepare = PrepareMeetingDocument(library: library, documents: documents)
        _ = try await prepare.execute(.init(meetingID: meeting.id, format: .srt))
        _ = try await prepare.execute(.init(meetingID: meeting.id, format: .vtt))
        _ = try await prepare.execute(.init(meetingID: meeting.id, format: .markdown))
        _ = try await prepare.execute(.init(meetingID: meeting.id, format: .pdf))
        _ = try await prepare.execute(.init(
            meetingID: meeting.id,
            format: .srt,
            options: MeetingDocumentOptions(translationLanguage: "es")))
        let prepareWordCalls = await reader.wordDetailCalls
        XCTAssertEqual(prepareWordCalls, 2)

        let export = ExportMeetingDocument(library: library, documents: documents, files: files)
        let out = URL(fileURLWithPath: "/tmp/out.srt")
        _ = try await export.execute(.init(meetingID: meeting.id, format: .srt, outputURL: out))
        _ = try await export.execute(.init(meetingID: meeting.id, format: .vtt, outputURL: out))
        _ = try await export.execute(.init(meetingID: meeting.id, format: .markdown, outputURL: out))
        _ = try await export.execute(.init(
            meetingID: meeting.id,
            format: .vtt,
            outputURL: out,
            options: MeetingDocumentOptions(translationLanguage: "es")))
        let exportPublisher = ExportMeetingDocument(
            library: library,
            documents: documents,
            publisher: MeetingDocumentPublisherSpy())
        _ = try await exportPublisher.execute(.init(meetingID: meeting.id, format: .srt))
        let totalWordCalls = await reader.wordDetailCalls
        XCTAssertEqual(totalWordCalls, 4)
        let totalPlainCalls = await reader.plainDetailCalls
        XCTAssertEqual(totalPlainCalls, 6)
    }

    func testProjectionPreservesWordTimingsOnlyForUnchangedOrSpeakerOnlyRows() async throws {
        let meeting = correctionMeeting()
        let words = [
            TimedWord(text: "Original", startTime: 12, endTime: 14),
            TimedWord(text: "words", startTime: 14.2, endTime: 18),
        ]
        func makeSeg(_ id: Int, start: TimeInterval = 12, end: TimeInterval = 18, rawText: String? = nil)
            -> TranscriptSegment {
            TranscriptSegment(
                id: correctionID(id),
                meetingID: meeting.id,
                channel: .system,
                text: "Original words",
                rawText: rawText,
                language: "en",
                startTime: start,
                endTime: end,
                confidence: 0.8,
                isFinal: true,
                words: words)
        }
        let unchanged = makeSeg(1)
        let speakerOnly = makeSeg(2)
        let replaced = makeSeg(3)
        let splitSource = makeSeg(4)
        let mergeA = makeSeg(5, start: 20, end: 22)
        let mergeB = makeSeg(6, start: 22, end: 24)
        let rewritten = makeSeg(7, start: 25, end: 29, rawText: "orig words")
        let translatedSeg = makeSeg(8, start: 30, end: 34)
        let newSpeaker = SpeakerID()

        let events = [
            correctionEvent(
                meeting: meeting, id: correctionID(101), sourceID: speakerOnly.id,
                kind: .changeSpeaker(newSpeaker)),
            correctionEvent(
                meeting: meeting, id: correctionID(102), sourceID: replaced.id,
                kind: .replaceText(text: "Changed words", language: "en")),
            correctionEvent(
                meeting: meeting,
                id: correctionID(103),
                sourceID: splitSource.id,
                kind: .split([
                    TranscriptCorrectionPart(
                        id: correctionID(201), text: "Original", speakerID: nil,
                        language: "en", startTime: 12, endTime: 15),
                    TranscriptCorrectionPart(
                        id: correctionID(202), text: "words", speakerID: nil,
                        language: "en", startTime: 15, endTime: 18),
                ])),
            TranscriptCorrectionEvent(
                id: correctionID(104),
                meetingID: meeting.id,
                baseTranscriptRevision: meeting.transcriptRevision,
                targetSegmentIDs: [mergeA.id, mergeB.id],
                kind: .merge(replacementText: nil, language: nil),
                sourceDeviceID: correctionID(999),
                createdAt: Date(timeIntervalSince1970: 1_800_000_010)),
        ]
        let revision = try TranscriptCorrectionRevision.current(
            meetingID: meeting.id,
            baseTranscriptRevision: meeting.transcriptRevision,
            history: events)
        let detail = MeetingLibraryDetail(
            meeting: meeting,
            speakers: [],
            segments: [unchanged, speakerOnly, replaced, splitSource, mergeA, mergeB, rewritten],
            corrections: events,
            correctionRevision: revision,
            summary: nil,
            summaryVersion: nil)
        let documents = MeetingDocumentsFake()
        let prepare = PrepareMeetingDocument(
            library: QueryMeetingLibrary(reader: PublishingReaderFake(detail: detail)),
            documents: documents)
        _ = try await prepare.execute(.init(meetingID: meeting.id, format: .srt))
        let lastContent = await documents.contents.last
        let content = try XCTUnwrap(lastContent)
        let byID = Dictionary(uniqueKeysWithValues: content.segments.map { ($0.id, $0) })
        XCTAssertEqual(byID[unchanged.id]?.words, words)
        XCTAssertEqual(byID[correctionID(101)]?.words, words)
        XCTAssertNotNil(byID[correctionID(102)])
        XCTAssertNil(byID[correctionID(102)]?.words)
        XCTAssertNil(byID[correctionID(201)]?.words)
        XCTAssertNil(byID[correctionID(202)]?.words)
        XCTAssertNil(byID[rewritten.id]?.words)
        let mergedRow = try XCTUnwrap(content.segments.first { $0.text == "Original words Original words" })
        XCTAssertNil(mergedRow.words)

        // Translation drops words on translated rows only.
        let translation = TranscriptTranslation(
            meetingID: meeting.id,
            targetLanguage: "es",
            sourceTranscriptRevision: meeting.transcriptRevision,
            sourceCorrectionRevision: .accepted,
            lines: [translatedSeg.id: "Palabras originales"],
            createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        let translatedDetail = MeetingLibraryDetail(
            meeting: meeting,
            speakers: [],
            segments: [unchanged, translatedSeg],
            summary: nil,
            summaryVersion: nil,
            translations: [translation])
        let translatedDocs = MeetingDocumentsFake()
        let prepareTranslated = PrepareMeetingDocument(
            library: QueryMeetingLibrary(reader: PublishingReaderFake(detail: translatedDetail)),
            documents: translatedDocs)
        _ = try await prepareTranslated.execute(.init(
            meetingID: meeting.id,
            format: .srt,
            options: MeetingDocumentOptions(translationLanguage: "es")))
        let lastTranslatedContent = await translatedDocs.contents.last
        let translatedContent = try XCTUnwrap(lastTranslatedContent)
        let translatedByID = Dictionary(uniqueKeysWithValues: translatedContent.segments.map { ($0.id, $0) })
        XCTAssertEqual(translatedByID[unchanged.id]?.words, words)
        XCTAssertNil(translatedByID[translatedSeg.id]?.words)
    }
}

private func correctionMeeting() -> Meeting {
    Meeting(
        id: MeetingID(rawValue: correctionID(1)),
        title: "Correction export",
        startedAt: Date(timeIntervalSince1970: 1_800_000_000),
        endedAt: Date(timeIntervalSince1970: 1_800_000_030),
        language: "es",
        transcriptRevision: 4)
}

private func correctionSegment(meeting: Meeting, id: UUID) -> TranscriptSegment {
    TranscriptSegment(
        id: id,
        meetingID: meeting.id,
        channel: .system,
        text: "Original words",
        language: "en",
        startTime: 12,
        endTime: 18,
        confidence: 0.8,
        isFinal: true)
}

private func correctionEvent(
    meeting: Meeting,
    id: UUID,
    sourceID: UUID,
    kind: TranscriptCorrectionKind
) -> TranscriptCorrectionEvent {
    TranscriptCorrectionEvent(
        id: id,
        meetingID: meeting.id,
        baseTranscriptRevision: meeting.transcriptRevision,
        targetSegmentIDs: [sourceID],
        kind: kind,
        sourceDeviceID: correctionID(999),
        createdAt: Date(timeIntervalSince1970: 1_800_000_010))
}

private func correctionID(_ value: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", value))!
}

private struct PublishingFixture {
    let meetingID = MeetingID(rawValue: UUID(
        uuidString: "00000000-0000-0000-0000-000000000421")!)
    let library: QueryMeetingLibrary

    init(
        title: String = "Weekly Sync",
        includeSummary: Bool = false,
        allDone: Bool = false
    ) {
        let meeting = Meeting(
            id: meetingID,
            title: title,
            startedAt: Date(timeIntervalSince1970: 10),
            endedAt: Date(timeIntervalSince1970: 20),
            language: "en")
        let speaker = Speaker(
            meetingID: meetingID,
            label: "S1",
            displayName: "Ana")
        let summary = includeSummary ? SummaryDraft(
            meetingID: meetingID,
            recipeID: "general",
            language: "en",
            markdown: "# Weekly Sync",
            actionItems: [
                ActionItem(
                    text: "Ship build",
                    ownerSpeakerID: speaker.id,
                    isDone: allDone),
                ActionItem(text: "Write notes", isDone: allDone),
                ActionItem(text: "Already done", isDone: true),
            ]) : nil
        let detail = MeetingLibraryDetail(
            meeting: meeting,
            speakers: [speaker],
            segments: [],
            summary: summary,
            summaryVersion: summary == nil ? nil : 2)
        library = QueryMeetingLibrary(reader: PublishingReaderFake(detail: detail))
    }
}

private actor PublishingReaderFake: MeetingLibraryQueryReading {
    let detail: MeetingLibraryDetail?
    private(set) var plainDetailCalls = 0
    private(set) var wordDetailCalls = 0
    init(detail: MeetingLibraryDetail?) { self.detail = detail }

    func meetingLibraryMeetings(limit: Int?) -> [Meeting] {
        _ = limit
        return []
    }

    func meetingLibraryDetail(_ id: MeetingID) -> MeetingLibraryDetail? {
        _ = id
        plainDetailCalls += 1
        return detail
    }

    func meetingLibraryDetailWithSegmentWords(_ id: MeetingID) -> MeetingLibraryDetail? {
        _ = id
        wordDetailCalls += 1
        return detail
    }

    func meetingLibrarySearch(_ query: String, limit: Int) -> [LibrarySearchHit] {
        _ = query
        _ = limit
        return []
    }

    func meetingLibraryOpenItems(limit: Int) -> [LibraryOpenItem] {
        _ = limit
        return []
    }
}

private actor MeetingDocumentsFake: MeetingDocumentRendering {
    private(set) var markdownCalls = 0
    private(set) var subtitleFormats: [MeetingSubtitleFormat] = []
    private(set) var contents: [MeetingDocumentContent] = []

    func markdown(from content: MeetingDocumentContent) -> String {
        contents.append(content)
        markdownCalls += 1
        return "# Weekly Sync"
    }

    func pdf(fromMarkdown markdown: String) -> Data {
        _ = markdown
        return Data([1, 2, 3])
    }

    func subtitles(
        from content: MeetingDocumentContent,
        format: MeetingSubtitleFormat
    ) -> String {
        contents.append(content)
        subtitleFormats.append(format)
        return format == .vtt ? "WEBVTT\n\nfixture" : "1\nfixture"
    }
}

private actor OutputFilesSpy: ApplicationOutputFileWriting {
    struct Write: Sendable {
        let data: Data
        let url: URL
    }
    private(set) var writes: [Write] = []

    func write(_ data: Data, to url: URL) {
        writes.append(Write(data: data, url: url))
    }
}

private actor MeetingDocumentPublisherSpy: MeetingDocumentPublishing {
    struct Call: Sendable {
        let meetingID: MeetingID
        let markdown: String
        let filename: String
        let description: String
    }
    private(set) var call: Call?
    private(set) var preparationCount = 0

    func prepare() {
        preparationCount += 1
    }

    func publish(
        meetingID: MeetingID,
        markdown: String,
        filename: String,
        description: String
    ) -> URL {
        call = Call(
            meetingID: meetingID,
            markdown: markdown,
            filename: filename,
            description: description)
        return URL(string: "https://example.test/gist")!
    }
}

private actor ActionItemPublisherSpy: MeetingActionItemPublishing {
    struct Call: Sendable {
        let text: String
        let meetingTitle: String
        let ownerName: String?
    }
    private(set) var calls: [Call] = []
    private(set) var preparationCount = 0

    func prepare() {
        preparationCount += 1
    }

    func publish(
        _ item: ActionItem,
        meetingID: MeetingID,
        meetingTitle: String,
        ownerName: String?
    ) -> URL {
        _ = meetingID
        calls.append(Call(
            text: item.text,
            meetingTitle: meetingTitle,
            ownerName: ownerName))
        return URL(string: "https://example.test/issues/\(calls.count)")!
    }
}

private actor DocumentPublishingProgressRecorder {
    private(set) var events: [ExportMeetingDocumentProgress] = []
    func append(_ event: ExportMeetingDocumentProgress) { events.append(event) }
}

private actor PublishingProgressRecorder {
    private(set) var events: [PublishMeetingActionItemsProgress] = []
    func append(_ event: PublishMeetingActionItemsProgress) { events.append(event) }
}
