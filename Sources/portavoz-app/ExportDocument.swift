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

/// Write-only wrapper so `fileExporter` can save either in-memory bytes or a
/// staged file on disk without loading large archives into memory.
struct ExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [
        .plainText, .pdf, .meetingBundle, .portavozSRT, .portavozVTT
    ]
    let data: Data?
    let fileURL: URL?

    init(data: Data) {
        self.data = data
        self.fileURL = nil
    }

    init(fileURL: URL) {
        self.data = nil
        self.fileURL = fileURL
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        fileURL = nil
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        if let fileURL {
            return try FileWrapper(url: fileURL, options: [])
        }
        return FileWrapper(regularFileWithContents: data ?? Data())
    }
}
