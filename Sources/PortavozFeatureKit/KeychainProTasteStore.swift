import Foundation
import PortavozCore

/// Device-local Keychain-backed store for distinct meetings that used a Pro
/// taste feature on iOS/iPadOS so reinstalling does not reset the allowance (D728).
public final class KeychainProTasteStore: ProTasteStoring, @unchecked Sendable {
    private let secrets: any SecretStoring
    private let lock = NSLock()

    public init(secrets: any SecretStoring) {
        self.secrets = secrets
    }

    public func usedMeetingIDs() -> [MeetingID] {
        lock.withLock {
            loadUnlocked()
        }
    }

    public func recordMeetingID(_ meetingID: MeetingID) {
        lock.withLock {
            var ids = loadUnlocked()
            guard !ids.contains(meetingID) else { return }
            ids.append(meetingID)
            let payload = ids.map(\.rawValue.uuidString).joined(separator: ",")
            try? secrets.set(payload, for: .proTasteMeetings)
        }
    }

    public func clear() {
        lock.withLock {
            try? secrets.delete(.proTasteMeetings)
        }
    }

    private func loadUnlocked() -> [MeetingID] {
        guard let raw = (try? secrets.value(for: .proTasteMeetings)).flatMap({ $0 }), !raw.isEmpty else {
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
