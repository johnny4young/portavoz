import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Every relative audio directory SQLite still references: live and trashed
    /// meetings, import inputs, and audio assets. Import copies always live
    /// under `Audio/<meetingID>`, so the row protects it without decoding.
    public func referencedAudioDirectories() async throws -> Set<String> {
        try await database.read { db in
            var referenced = Set(try String.fetchAll(
                db,
                sql: """
                    SELECT audioDirectory FROM meeting WHERE audioDirectory IS NOT NULL
                    UNION SELECT 'Audio/' || meetingID FROM audioImportInput
                    """))
            let assetPaths = try String.fetchAll(db, sql: "SELECT relativePath FROM audioAsset")
            referenced.formUnion(assetPaths.compactMap(Self.parentAudioDirectory(ofAssetPath:)))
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
