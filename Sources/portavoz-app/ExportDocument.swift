import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Dynamic exported types retain the exact filename extension while still
    /// advertising that subtitle payloads are UTF-8 text.
    static let portavozSRT = UTType(
        filenameExtension: "srt",
        conformingTo: .plainText) ?? .plainText
    static let portavozVTT = UTType(
        filenameExtension: "vtt",
        conformingTo: .plainText) ?? .plainText
}

/// A private temporary export, deleted when nothing holds it anymore: saving,
/// cancelling and leaving the meeting all end there.
final class StagedExportFile: Sendable {
    static let filenamePrefix = "portavoz-export-"
    let url: URL

    init(url: URL) { self.url = url }

    deinit { try? FileManager.default.removeItem(at: url) }
}

/// Write-only wrapper so `fileExporter` can save either in-memory bytes or a
/// staged file on disk without loading large archives into memory.
struct ExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [
        .plainText, .pdf, .meetingBundle, .portavozSRT, .portavozVTT
    ]
    private let data: Data
    private let stagedFile: StagedExportFile?

    init(data: Data) {
        self.data = data
        stagedFile = nil
    }

    init(stagedFile: StagedExportFile) {
        data = Data()
        self.stagedFile = stagedFile
    }

    init(configuration: ReadConfiguration) throws {
        self.init(data: configuration.file.regularFileContents ?? Data())
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try fileWrapper()
    }

    func fileWrapper() throws -> FileWrapper {
        // Mapped bytes outlive the staged file and, unlike `FileWrapper(url:)`,
        // leave its owner-only mode behind.
        FileWrapper(regularFileWithContents: try stagedFile.map {
            try Data(contentsOf: $0.url, options: .alwaysMapped)
        } ?? data)
    }
}
