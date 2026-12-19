import Foundation
import PortavozCore

/// Device-local Keychain-backed store for distinct meetings that used a Pro
/// taste feature on iOS/iPadOS so reinstalling does not reset the allowance (D728).
/// Caches the last successfully loaded snapshot in memory so repeated reads avoid
/// Keychain IPC and locked-device reads never fail open or wipe stored slots.
public final class KeychainProTasteStore: ProTasteStoring, @unchecked Sendable {
    private let secrets: any SecretStoring
    private let lock = NSLock()
    private var cached: [MeetingID]?

    public init(secrets: any SecretStoring) {
        self.secrets = secrets
    }

    public func usedMeetingIDs() -> [MeetingID] {
        lock.withLock {
            if let cached { return cached }
            guard let loaded = try? loadUnlocked() else { return [] }
            cached = loaded
            return loaded
        }
    }

    public func recordMeetingID(_ meetingID: MeetingID) {
        lock.withLock {
            let current: [MeetingID]
            if let cached {
                current = cached
            } else {
                // Never overwrite Keychain when a read fails (locked device or corrupt data).
                guard let loaded = try? loadUnlocked() else { return }
                cached = loaded
                current = loaded
            }
            guard !current.contains(meetingID) else { return }
            var updated = current
            updated.append(meetingID)
            let payload = updated.map(\.rawValue.uuidString).joined(separator: ",")
            do {
                try secrets.set(payload, for: .proTasteMeetings)
                cached = updated
            } catch {
                // Keep cached unchanged when persistence fails.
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
