import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Collects every relative audio directory referenced anywhere in SQLite:
    /// live meetings, trashed meetings (`deletedAt != nil`), durable import
    /// inputs (`copyDirectory` and `copiedAudioDirectory`), and audio asset
    /// rows. Used as the single authority for orphan-directory auditing.
    public func referencedAudioDirectories() async throws -> Set<String> {
        try await database.read { db in
            var referenced: Set<String> = []

            let meetingDirectories = try String.fetchAll(
                db,
                sql: "SELECT audioDirectory FROM meeting WHERE audioDirectory IS NOT NULL")
            for dir in meetingDirectories where !dir.isEmpty {
                referenced.insert(dir)
            }

            let importRows = try AudioImportInputRecord.fetchAll(db)
            for row in importRows {
                if let request = try? row.decoded() {
                    referenced.insert(request.copyDirectory)
                    if let copied = request.copiedAudioDirectory, !copied.isEmpty {
                        referenced.insert(copied)
                    }
                } else if !row.meetingID.isEmpty {
                    // A corrupt import row must fail safe: protect the meeting's Audio folder.
                    referenced.insert("Audio/\(row.meetingID)")
                }
            }

            let assetPaths = try String.fetchAll(
                db,
                sql: "SELECT relativePath FROM audioAsset WHERE relativePath IS NOT NULL")
            for relativePath in assetPaths where !relativePath.isEmpty {
                if let parent = Self.parentAudioDirectory(ofAssetPath: relativePath) {
                    referenced.insert(parent)
                }
            }

            return referenced
        }
    }

    /// Extracts every top-level folder name `<seg>` referenced under `Audio/<seg>`
    /// (including nested paths such as `Audio/<meeting>/Imports/<copy>`).
    /// Under a referenced top-level folder nothing is classified as an orphan.
    public static func referencedTopLevelAudioDirectoryNames(
        from referencedDirectories: Set<String>
    ) -> Set<String> {
        var names: Set<String> = []
        for path in referencedDirectories {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count >= 2, parts[0] == "Audio" else { continue }
            let topLevel = String(parts[1])
            guard !topLevel.isEmpty, topLevel != ".", topLevel != ".." else { continue }
            names.insert(topLevel)
        }
        return names
    }

    private static func parentAudioDirectory(ofAssetPath relativePath: String) -> String? {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0] == "Audio" else { return nil }
        return parts.dropLast().joined(separator: "/")
    }
}
