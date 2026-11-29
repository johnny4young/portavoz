import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Exact normalized-alias candidates. A nonempty result requires an
    /// explicit user choice; this method never links or merges anything.
    public func people(matchingAlias alias: String) async throws -> [Person] {
        try await people(matchingAliases: [alias])[alias] ?? []
    }

    /// `people(matchingAlias:)` for several names in one read, keyed by each
    /// name as given. A name without candidates is absent.
    public func people(matchingAliases aliases: [String]) async throws -> [String: [Person]] {
        var names: [String: [String]] = [:]
        for alias in aliases {
            guard let normalized = PersonAliasNormalizer.normalize(alias),
                  names[normalized]?.contains(alias) != true
            else { continue }
            names[normalized, default: []].append(alias)
        }
        guard !names.isEmpty else { return [:] }
        let keys = Array(names.keys)
        let matches = try await database.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT personAlias.normalizedAlias, person.*
                    FROM person
                    JOIN personAlias ON personAlias.personID = person.id
                    WHERE person.deletedAt IS NULL
                      AND personAlias.deletedAt IS NULL
                      AND personAlias.normalizedAlias IN (\(databaseQuestionMarks(count: keys.count)))
                    ORDER BY person.preferredName COLLATE NOCASE,
                             person.createdAt,
                             person.id
                    """,
                arguments: StatementArguments(keys))
                .map { (alias: $0["normalizedAlias"] as String, person: try PersonRecord(row: $0).person) }
        }
        var result: [String: [Person]] = [:]
        for match in matches {
            for alias in names[match.alias] ?? [] {
                result[alias, default: []].append(match.person)
            }
        }
        return result
    }

    /// Creates one distinct person and links one live, non-user speaker in a
    /// single transaction. Duplicate aliases across people are deliberate.
    public func createPersonAndLink(
        speakerID: SpeakerID,
        preferredName: String,
        source: PersonAliasSource
    ) async throws -> ConfirmedPersonLink {
        guard let name = PersonAliasNormalizer.displayName(preferredName),
              let normalizedAlias = PersonAliasNormalizer.normalize(name)
        else { throw StorageError.invalidPersonLink("name must not be empty") }

        return try await database.write { db in
            var speaker = try Self.linkableSpeaker(speakerID, in: db)
            guard speaker.personID == nil else {
                throw StorageError.invalidPersonLink("speaker is already linked")
            }
            let now = Date()
            let person = Person(preferredName: name)
            try PersonRecord(person, createdAt: now, updatedAt: now).insert(db)
            try Self.upsertAlias(
                personID: person.id,
                normalizedAlias: normalizedAlias,
                source: source,
                at: now,
                in: db)
            speaker.personID = person.id.rawValue.uuidString
            speaker.displayName = person.preferredName
            speaker.updatedAt = now
            try speaker.update(db)
            return ConfirmedPersonLink(person: person, speaker: try speaker.speaker)
        }
    }

    /// Links one observed speaker to a user-selected existing person and
    /// records the observed alias. No alias lookup result can call this on its
    /// own; the application presents the confirmation boundary first.
    public func linkSpeaker(
        _ speakerID: SpeakerID,
        to personID: PersonID,
        observedAlias: String,
        source: PersonAliasSource
    ) async throws -> ConfirmedPersonLink {
        guard let normalizedAlias = PersonAliasNormalizer.normalize(observedAlias) else {
            throw StorageError.invalidPersonLink("name must not be empty")
        }
        return try await database.write { db in
            var speaker = try Self.linkableSpeaker(speakerID, in: db)
            guard speaker.personID == nil
                    || speaker.personID == personID.rawValue.uuidString
            else { throw StorageError.invalidPersonLink("speaker is already linked") }
            guard let personRecord = try PersonRecord
                .filter(Column("id") == personID.rawValue.uuidString)
                .filter(Column("deletedAt") == nil)
                .fetchOne(db)
            else { throw StorageError.invalidPersonLink("person is unavailable") }
            let person = try personRecord.person
            let now = Date()
            try Self.upsertAlias(
                personID: personID,
                normalizedAlias: normalizedAlias,
                source: source,
                at: now,
                in: db)
            speaker.personID = personID.rawValue.uuidString
            speaker.displayName = person.preferredName
            speaker.updatedAt = now
            try speaker.update(db)
            return ConfirmedPersonLink(person: person, speaker: try speaker.speaker)
        }
    }
}

private extension MeetingStore {
    static func linkableSpeaker(
        _ id: SpeakerID,
        in db: Database
    ) throws -> SpeakerRecord {
        guard let speaker = try SpeakerRecord.fetchOne(
            db,
            sql: """
                SELECT speaker.*
                FROM speaker
                JOIN meeting ON meeting.id = speaker.meetingID
                WHERE speaker.id = ?
                  AND speaker.deletedAt IS NULL
                  AND meeting.deletedAt IS NULL
                """,
            arguments: [id.rawValue.uuidString])
        else { throw StorageError.invalidPersonLink("speaker is unavailable") }
        guard !speaker.isMe else {
            throw StorageError.invalidPersonLink("the user's structural speaker cannot be linked")
        }
        return speaker
    }

    static func upsertAlias(
        personID: PersonID,
        normalizedAlias: String,
        source: PersonAliasSource,
        at timestamp: Date,
        in db: Database
    ) throws {
        let personKey = personID.rawValue.uuidString
        if var existing = try PersonAliasRecord
            .filter(Column("personID") == personKey)
            .filter(Column("normalizedAlias") == normalizedAlias)
            .fetchOne(db) {
            existing.source = source.rawValue
            existing.confidence = 1
            existing.updatedAt = timestamp
            existing.deletedAt = nil
            try existing.update(db)
            return
        }
        let alias = PersonAlias(
            personID: personID,
            normalizedAlias: normalizedAlias,
            source: source,
            confidence: 1)
        try PersonAliasRecord(alias, createdAt: timestamp, updatedAt: timestamp).insert(db)
    }
}

extension MeetingStore {
    /// Preferred names by person ID; removed people only when asked for.
    static func personNames(
        _ ids: Set<String>, includingRemoved: Bool, in database: Database
    ) throws -> [PersonID: String] {
        guard !ids.isEmpty else { return [:] }
        var request = PersonRecord.filter(ids.contains(Column("id")))
        if !includingRemoved { request = request.filter(Column("deletedAt") == nil) }
        return try Dictionary(uniqueKeysWithValues: request.fetchAll(database).map {
            let person = try $0.person
            return (person.id, person.preferredName)
        })
    }
}
