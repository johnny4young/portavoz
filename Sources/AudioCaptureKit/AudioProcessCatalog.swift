#if os(macOS)
import CoreAudio
import Foundation

/// A Core Audio process currently streaming input and/or output audio.
public struct ActiveAudioProcess: Equatable, Sendable {
    public let pid: pid_t
    public let bundleID: String
    public let isRunningInput: Bool
    public let isRunningOutput: Bool

    public init(pid: pid_t, bundleID: String, isRunningInput: Bool, isRunningOutput: Bool) {
        self.pid = pid
        self.bundleID = bundleID
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
    }
}

/// Finds the processes that are actually streaming audio right now.
///
/// This matters for the per-process system tap: a Chromium browser (Chrome,
/// Brave, Edge, Arc) renders audio in a separate HELPER process, not the
/// app-level process `NSWorkspace` reports — so tapping the app PID captures
/// nothing. Core Audio's process-object list exposes the real audio
/// producers, helpers included, without reading any samples or prompting TCC.
public enum AudioProcessCatalog {
    /// Active Core Audio processes matching `allowedBundleIDs` (including
    /// dot-delimited helper processes), excluding `excludedPID` (Portavoz).
    /// Empty on any Core Audio error.
    public static func activeAudioProcesses(
        excluding excludedPID: pid_t,
        matchingBundleIDs allowedBundleIDs: Set<String>
    ) -> [ActiveAudioProcess] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0
        else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr
        else { return [] }

        return objects.compactMap { object -> ActiveAudioProcess? in
            let runningInput = isRunningProperty(object, selector: kAudioProcessPropertyIsRunningInput)
            let runningOutput = isRunningProperty(object, selector: kAudioProcessPropertyIsRunningOutput)
            guard runningInput || runningOutput else { return nil }
            guard let candidateBundleID = processBundleID(object),
                bundleID(candidateBundleID, belongsToAnyOf: allowedBundleIDs)
            else { return nil }
            let pid = processPID(object)
            guard pid > 0, pid != excludedPID else { return nil }
            return ActiveAudioProcess(
                pid: pid,
                bundleID: candidateBundleID,
                isRunningInput: runningInput,
                isRunningOutput: runningOutput)
        }
    }

    /// PIDs currently producing output audio whose bundle ID belongs to one
    /// of the explicitly allowed apps, excluding `excludedPID` (Portavoz).
    /// Helper processes are included by bundle-ID prefix (for example,
    /// `com.brave.Browser.helper` belongs to `com.brave.Browser`). This keeps
    /// a per-meeting-app tap from silently widening into music/notifications
    /// from unrelated apps. Empty on any Core Audio error.
    public static func outputProducingPIDs(
        excluding excludedPID: pid_t,
        matchingBundleIDs allowedBundleIDs: Set<String>
    ) -> [pid_t] {
        activeAudioProcesses(excluding: excludedPID, matchingBundleIDs: allowedBundleIDs)
            .filter(\.isRunningOutput)
            .map(\.pid)
    }

    /// Resolves `candidate` to its matching parent bundle ID in `allowed`.
    /// Accepts an exact match, a dot-delimited child (`.helper`), or a
    /// delimited `-helper` / `_helper` suffix — never a lookalike prefix
    /// (`com.example.MeetingEvil` or `com.example.Meeting-helperspy`).
    public static func canonicalBundleID(
        for candidate: String,
        in allowed: Set<String>
    ) -> String? {
        let value = candidate.lowercased()
        return allowed.first { bundleID in
            let root = bundleID.lowercased()
            if value == root || value.hasPrefix(root + ".") {
                return true
            }
            return hasHelperSuffix(value, root: root)
        }
    }

    /// Pure matcher kept internal for deterministic tests.
    static func bundleID(_ candidate: String, belongsToAnyOf allowed: Set<String>) -> Bool {
        canonicalBundleID(for: candidate, in: allowed) != nil
    }

    private static func hasHelperSuffix(_ value: String, root: String) -> Bool {
        for separator in ["-helper", "_helper"] {
            let prefix = root + separator
            guard value.hasPrefix(prefix) else { continue }
            if value.count == prefix.count { return true }
            let next = value[value.index(value.startIndex, offsetBy: prefix.count)]
            if next == "." || next == "-" || next == "_" {
                return true
            }
        }
        return false
    }

    private static func isRunningProperty(
        _ object: AudioObjectID,
        selector: AudioObjectPropertySelector
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &running) == noErr
        else { return false }
        return running != 0
    }

    private static func processPID(_ object: AudioObjectID) -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &pid) == noErr
        else { return -1 }
        return pid
    }

    private static func processBundleID(_ object: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }
}
#endif
