import Foundation
import PortavozCore

/// Device-local Keychain-backed store for distinct meetings that used a Pro
/// taste feature on iOS/iPadOS so reinstalling does not reset the allowance (D733).
/// Caches the last successfully loaded snapshot in memory so repeated reads avoid
/// Keychain IPC and locked-device reads fail closed (`.unavailable`) without wiping slots.
public final class KeychainProTasteStore: ProTasteStoring, @unchecked Sendable {
    private let secrets: any SecretStoring
    private let lock = NSLock()
    private var cached: [MeetingID]?

    public init(secrets: any SecretStoring) {
        self.secrets = secrets
    }

    public func readUsedMeetingIDs() -> ProTasteReadResult {
        lock.withLock {
            if let cached { return .loaded(cached) }
            guard let loaded = try? loadUnlocked() else { return .unavailable }
            cached = loaded
            return .loaded(loaded)
        }
    }

    public func usedMeetingIDs() -> [MeetingID] {
        switch readUsedMeetingIDs() {
        case .loaded(let ids): ids
        case .unavailable: []
        }
    }

    @discardableResult
    public func recordMeetingID(_ meetingID: MeetingID) -> Bool {
        lock.withLock {
            let current: [MeetingID]
            if let cached {
                current = cached
            } else {
                // Never overwrite Keychain when a read fails (locked device or corrupt data).
                guard let loaded = try? loadUnlocked() else { return false }
                cached = loaded
                current = loaded
            }
            guard !current.contains(meetingID) else { return true }
            var updated = current
            updated.append(meetingID)
            let payload = updated.map(\.rawValue.uuidString).joined(separator: ",")
            do {
                try secrets.set(payload, for: .proTasteMeetings)
                cached = updated
                return true
            } catch {
                // Keep cached unchanged and report failure so callers fail closed.
                return false
            }
        }
    }

    public func clear() {
        lock.withLock {
            do {
                try secrets.delete(.proTasteMeetings)
                cached = []
            } catch {
                // Keep cached unchanged when deletion fails.
            }
        }
    }

    private func loadUnlocked() throws -> [MeetingID] {
        guard let raw = try secrets.value(for: .proTasteMeetings), !raw.isEmpty else {
            return []
        }
        var deduplicated: [MeetingID] = []
        for entry in raw.split(separator: ",") {
            guard let uuid = UUID(uuidString: String(entry)) else { continue }
            let id = MeetingID(rawValue: uuid)
            if !deduplicated.contains(id) {
                deduplicated.append(id)
            }
        }
        return deduplicated
    }
}
