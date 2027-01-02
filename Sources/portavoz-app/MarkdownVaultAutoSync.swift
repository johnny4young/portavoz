import ApplicationKit
import Foundation
import IntegrationsKit
import Observation
import PortavozCore
import StorageKit

/// Opt-in background Markdown vault sync for Obsidian / Logseq folders.
/// Disabled by default and inert under `-use-temp-store` unless configured
/// explicitly inside a test harness.
@MainActor
@Observable
final class MarkdownVaultAutoSyncModel {
    private static let enabledKey = "portavoz.markdownVaultAutoSyncEnabled"
    private static let folderPathKey = "portavoz.markdownVaultAutoSyncFolder"

    private let store: MeetingStore
    private let defaults: UserDefaults
    private let allowsAutomaticHostWrites: Bool
    private let onPassStarted: (@MainActor () async -> Void)?

    /// Vault sync is Pro: turning it on and each day it runs spend the day's taste slot.
    @ObservationIgnored weak var proAccess: (any ProAccessGate)?

    var isEnabled: Bool {
        didSet {
            if isEnabled, !oldValue, let proAccess {
                guard proAccess.checkAccess(to: .developerIntegrations, meetingID: nil) else {
                    isEnabled = false
                    return
                }
                proAccess.settleEarlyUserGrantEnd(for: .vaultSync)
            }
            guard allowsAutomaticHostWrites else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
        }
    }

    private(set) var folderPath: String? {
        didSet {
            guard allowsAutomaticHostWrites else { return }
            if let folderPath, !folderPath.isEmpty {
                defaults.set(folderPath, forKey: Self.folderPathKey)
            } else {
                defaults.removeObject(forKey: Self.folderPathKey)
            }
        }
    }

    private(set) var isSyncing = false
    private(set) var lastSyncedCount = 0
    private(set) var lastFailedCount = 0
    private(set) var lastError: String?
    private var pendingResync = false
    private var pendingResyncLimit: Int?

    init(
        store: MeetingStore,
        defaults: UserDefaults = .standard,
        usesTemporaryStore: Bool = false,
        onPassStarted: (@MainActor () async -> Void)? = nil
    ) {
        self.store = store
        self.defaults = defaults
        self.allowsAutomaticHostWrites = !usesTemporaryStore
        self.onPassStarted = onPassStarted
        if usesTemporaryStore {
            self.isEnabled = false
            self.folderPath = nil
        } else {
            self.isEnabled = defaults.bool(forKey: Self.enabledKey)
            self.folderPath = defaults.string(forKey: Self.folderPathKey)
        }
    }

    var folderURL: URL? {
        guard let folderPath, !folderPath.isEmpty else { return nil }
        return URL(fileURLWithPath: folderPath, isDirectory: true)
    }

    var folderDisplayName: String? {
        folderURL?.lastPathComponent
    }

    func chooseFolder(_ url: URL) {
        folderPath = url.path
        lastError = nil
    }

    /// Turns sync off when the plan no longer covers it, including sync left on before Pro existed.
    func enforcePro() {
        if !mayStayOn() { isEnabled = false }
    }

    /// A background check never spends taste; it only turns sync off (D708, D712).
    private func mayStayOn() -> Bool {
        guard let proAccess else { return true }
        if proAccess.earlyUserGrantEndIsPending(for: .vaultSync) {
            // The switch is local, so the caller turning it off cannot fail.
            proAccess.settleEarlyUserGrantEnd(for: .vaultSync)
            return false
        }
        return !isEnabled || proAccess.allowsFeatureLeftOn(.developerIntegrations)
    }

    func clearFolder() {
        isEnabled = false
        folderPath = nil
        lastSyncedCount = 0
        lastFailedCount = 0
        lastError = nil
    }

    /// Runs after post-capture processing finishes. Never throws or blocks capture.
    func syncRecentCompletedMeetings(limit: Int = 5) async {
        guard allowsAutomaticHostWrites, isEnabled, let folderURL else { return }
        guard mayStayOn() else {
            isEnabled = false
            return
        }
        await syncMeetings(folderURL: folderURL, limit: limit)
    }

    /// Explicit user-triggered sync from Settings.
    func syncNow() async {
        guard let folderURL,
              proAccess?.checkAccess(to: .developerIntegrations, meetingID: nil) ?? true else { return }
        if !allowsAutomaticHostWrites,
           ProcessInfo.processInfo.environment["PORTAVOZ_UI_TEST_VAULT_FOLDER"] == nil {
            return
        }
        await syncMeetings(folderURL: folderURL, limit: nil)
    }

    private func syncMeetings(folderURL: URL, limit: Int?) async {
        if isSyncing {
            // `nil` means a caller asked for the whole library; the first
            // queued request sets the limit and later ones widen it.
            if pendingResync {
                pendingResyncLimit = pendingResyncLimit.flatMap { pending in
                    limit.map { max(pending, $0) }
                }
            } else {
                pendingResyncLimit = limit
            }
            pendingResync = true
            return
        }
        isSyncing = true
        defer { isSyncing = false }

        var nextLimit = limit
        while true {
            pendingResync = false
            pendingResyncLimit = nil
            await onPassStarted?()
            await runSingleSyncPass(folderURL: folderURL, limit: nextLimit)
            // The queued request decides: an automatic one needs auto-sync still on.
            guard pendingResync, let currentFolder = self.folderURL, isEnabled || pendingResyncLimit == nil else {
                break
            }
            if currentFolder != folderURL { break }
            nextLimit = pendingResyncLimit
        }
    }

    private func runSingleSyncPass(folderURL: URL, limit: Int?) async {
        lastError = nil
        let store = self.store
        do {
            let meetings = try await Task.detached(priority: .utility) {
                try await store.meetings()
            }.value
            let ready = meetings.filter { $0.lifecycleState == .ready }
            let targetMeetings = limit.map { Array(ready.prefix($0)) } ?? ready

            var synced = 0
            var failed = 0
            var folderInvalid = false
            for meeting in targetMeetings {
                do {
                    _ = try await Task.detached(priority: .utility) {
                        try await Self.exportCorrectedMeeting(meeting.id, store: store, to: folderURL)
                    }.value
                    synced += 1
                } catch MarkdownVaultExportError.invalidVaultDirectory,
                        MarkdownVaultExportError.symlinkNotAllowed {
                    folderInvalid = true
                    break
                } catch {
                    failed += 1
                }
            }
            lastSyncedCount = synced
            lastFailedCount = failed
            if folderInvalid {
                lastError = L10n.text("Couldn’t use that folder. Choose another folder and try again.")
            } else if failed > 0, synced == 0 {
                lastError = L10n.text("Couldn’t sync to the Markdown folder.")
            }
        } catch {
            lastSyncedCount = 0
            lastFailedCount = 0
            lastError = L10n.text("Couldn’t read the library. Your meetings were not changed.")
        }
    }

    /// Exports the corrected transcript reading (omitting hidden lines and
    /// preserving text/speaker edits) and only includes a non-stale summary.
    nonisolated static func exportCorrectedMeeting(
        _ id: MeetingID,
        store: MeetingStore,
        to folderURL: URL
    ) async throws -> MarkdownVaultExportResult {
        let library = QueryMeetingLibrary.local(store: store)
        guard let detail = try await library.detail(id) else {
            throw MarkdownVaultExportError.meetingNotFound
        }
        let baseMaterial: MeetingTranscriptBaseMaterial = detail.isRefinedTranscript ? .refined : .raw
        let corrections = detail.corrections.filter {
            $0.baseTranscriptRevision == detail.meeting.transcriptRevision
        }
        let composed = try ComposeTranscript().execute(
            baseTranscriptRevision: detail.meeting.transcriptRevision,
            baseMaterial: baseMaterial,
            segments: detail.segments,
            corrections: corrections).composed
        let speakersByID = detail.speakers.reduce(into: [SpeakerID: Speaker]()) { acc, speaker in
            if acc[speaker.id] == nil { acc[speaker.id] = speaker }
        }
        let lines = composed.rows.map { row in
            let speakerName = row.speakerID.flatMap { speakersByID[$0] }
                .map { $0.displayName ?? $0.label }
                ?? row.channel.rawValue
            return MarkdownVaultTranscriptLine(
                startTime: row.startTime,
                speaker: speakerName,
                text: row.text)
        }
        let summaryToExport: SummaryDraft? =
            detail.summaryCorrectionSource.matches(detail.correctionRevision)
                ? detail.summary
                : nil
        return try MarkdownVaultExporter.export(
            meeting: detail.meeting,
            speakers: detail.speakers,
            transcriptLines: lines,
            summary: summaryToExport,
            storedSummaryLanguage: detail.summary?.language,
            to: folderURL)
    }
}
