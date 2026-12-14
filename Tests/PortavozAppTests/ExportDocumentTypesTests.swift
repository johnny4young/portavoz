import UniformTypeIdentifiers
import XCTest

@testable import portavoz_app

final class ExportDocumentTypesTests: XCTestCase {
    func testSubtitleContentTypesPreserveExtensionsAndTextConformance() {
        XCTAssertEqual(UTType.portavozSRT.preferredFilenameExtension, "srt")
        XCTAssertEqual(UTType.portavozVTT.preferredFilenameExtension, "vtt")
        XCTAssertTrue(UTType.portavozSRT.conforms(to: .plainText))
        XCTAssertTrue(UTType.portavozVTT.conforms(to: .plainText))
        XCTAssertTrue(ExportDocument.readableContentTypes.contains(.portavozSRT))
        XCTAssertTrue(ExportDocument.readableContentTypes.contains(.portavozVTT))
    }

    func testStagedExportSurvivesUntilSavedThenLeavesNothingBehind() throws {
        let directory = try makeDirectory()
        let staged = directory.appendingPathComponent("staged.portavoz")
        let payload = Data("archive".utf8)
        XCTAssertTrue(FileManager.default.createFile(
            atPath: staged.path, contents: payload, attributes: [.posixPermissions: 0o600]))

        var document: ExportDocument? = ExportDocument(
            stagedFile: StagedExportFile(url: staged))
        let wrapper = try XCTUnwrap(document).fileWrapper()
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path))

        document = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))

        let saved = directory.appendingPathComponent("saved.portavoz")
        try wrapper.write(to: saved, options: .atomic, originalContentsURL: nil)
        XCTAssertEqual(try Data(contentsOf: saved), payload)
        let reference = directory.appendingPathComponent("reference")
        try payload.write(to: reference)
        XCTAssertEqual(try mode(of: saved), try mode(of: reference))
    }

    func testLaunchRemovesOnlyOldMeetingCopies() async throws {
        let directory = try makeDirectory()
        let names = ["portavoz-export-a.portavoz", "portavoz-import-stage-b", "unrelated"]
        for name in names {
            try Data().write(to: directory.appendingPathComponent(name))
        }

        await AppServices.removeAbandonedBundleStages(in: directory)
        XCTAssertEqual(try contents(of: directory), names.sorted())

        await AppServices.removeAbandonedBundleStages(
            in: directory, olderThan: Date().addingTimeInterval(60))
        XCTAssertEqual(try contents(of: directory), ["unrelated"])
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-document-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func contents(of directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private func mode(of url: URL) throws -> NSNumber? {
        try FileManager.default.attributesOfItem(
            atPath: url.path)[.posixPermissions] as? NSNumber
    }
}
