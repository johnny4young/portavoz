import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Every relative audio directory SQLite still references: live and trashed
    /// meetings, import inputs, merge recovery holds, and audio assets. Import
    /// copies always live under `Audio/<meetingID>`, so the row protects it
    /// without decoding. An expired hold still counts: maintenance reclaims it.
    public func referencedAudioDirectories() async throws -> Set<String> {
        try await database.read { db in
            var referenced = Set(try String.fetchAll(
                db,
                sql: """
                    SELECT audioDirectory FROM meeting WHERE audioDirectory IS NOT NULL
                    UNION SELECT 'Audio/' || meetingID FROM audioImportInput
                    UNION SELECT relativeDirectory FROM audioDirectoryHold
                    """))
            let assetPaths = try String.fetchAll(db, sql: "SELECT relativePath FROM audioAsset")
            referenced.formUnion(assetPaths.compactMap(Self.parentAudioDirectory(ofAssetPath:)))
            return referenced
        }
    }

    /// Owner IDs of every referenced `Audio/<uuid>/...` path. Nothing under a
    /// referenced top-level folder is an orphan, including nested import copies.
    static func referencedAudioFolderIDs(from referencedDirectories: Set<String>) -> Set<UUID> {
        Set(referencedDirectories.compactMap { path in
            let parts = path.split(separator: "/")
            guard parts.count >= 2, parts[0] == "Audio" else { return nil }
            return UUID(uuidString: String(parts[1]))
        })
    }

    private static func parentAudioDirectory(ofAssetPath relativePath: String) -> String? {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0] == "Audio" else { return nil }
        return parts.dropLast().joined(separator: "/")
    }
}
