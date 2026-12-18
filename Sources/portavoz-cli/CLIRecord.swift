import AudioCaptureKit
import Foundation
import PortavozCore
import TranscriptionKit

/// `portavoz-cli record [--seconds N] [--mic <name-or-uid>] [--pid <pid> ...]
///                      [--system] [--out <dir>] [--transcribe] [--language es]
///                      [--models-dir <dir>] [--aec] [--no-aec]`
///
/// With `--transcribe`, every captured channel gets its own live Parakeet
/// job fed from the recording pipeline; segments print as they stream.
enum RecordCommand {
    static func warnIfSystemChannelSilent(peak: Float?) {
        guard peak == 0 else { return }
        CLIDiagnostics.write(
            """
              ⚠️ system channel recorded PURE SILENCE.
              macOS taps yield silence when the app lacks the system-audio permission.
              Fix: System Settings → Privacy & Security → Screen & System Audio Recording
              → enable your terminal app (Terminal/iTerm), then fully quit and reopen it.
            """)
    }

    // CLI de desarrollo: el parser de flags es un switch inherentemente largo.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func run(_ arguments: [String]) async -> Int32 {
        var seconds = 8
        var pids: [pid_t] = []
        var captureSystem = false
        var outputPath = FileManager.default.currentDirectoryPath
        var micIdentifier: String?
        var transcribe = false
        var language: String?
        var modelsDir: String?
        var voiceProcessing = false

        do {
            var index = 0
            while index < arguments.count {
                switch arguments[index] {
                case "--seconds":
                    seconds = try CLIOptionValue.integer(
                        arguments,
                        index: &index,
                        option: "--seconds",
                        range: CLIOptionBounds.durationSeconds)
                case "--mic":
                    micIdentifier = try CLIOptionValue.string(
                        arguments, index: &index, option: "--mic")
                case "--pid":
                    let pid = try CLIOptionValue.integer(
                        arguments,
                        index: &index,
                        option: "--pid",
                        range: CLIOptionBounds.processID)
                    pids.append(pid_t(pid))
                case "--system":
                    captureSystem = true
                case "--out":
                    outputPath = try CLIOptionValue.string(
                        arguments, index: &index, option: "--out")
                case "--transcribe":
                    transcribe = true
                case "--language":
                    language = try CLIOptionValue.string(
                        arguments, index: &index, option: "--language")
                case "--models-dir":
                    modelsDir = try CLIOptionValue.string(
                        arguments, index: &index, option: "--models-dir")
                case "--aec":
                    voiceProcessing = true
                case "--no-aec":
                    // Backward-compatible spelling from the former AEC-by-default
                    // CLI. Raw, call-safe capture is now already the default.
                    voiceProcessing = false
                default:
                    return CLIDiagnostics.usage("Unknown option: \(arguments[index])")
                }
                index += 1
            }
        } catch {
            return CLIDiagnostics.usage("error: \(error.localizedDescription)")
        }

        var sources: [any AudioCaptureSource] = [
            MicrophoneSource(deviceIdentifier: micIdentifier, voiceProcessing: voiceProcessing)
        ]
        #if os(macOS)
        if !pids.isEmpty {
            sources.append(ProcessTapSource(processIDs: pids))
        } else if captureSystem {
            sources.append(ProcessTapSource())
        }
        #endif

        // Live transcription plumbing: one AsyncStream + engine job per
        // captured channel, fed from the recording chunk tap.
        var engine: ParakeetEngine?
        if transcribe {
            do {
                let store = CLISupport.modelStore(fromModelsDir: modelsDir)
                engine = try await CLISupport.loadEngine(store: store)
            } catch {
                return CLIDiagnostics.failure("error loading transcription model: \(error.localizedDescription)")
            }
        }

        var feeds: [AudioChannel: AsyncStream<AudioChunk>.Continuation] = [:]
        var liveJobs: [Task<Int, Never>] = []
        if let engine {
            let meetingID = MeetingID()
            for source in sources {
                let channel = source.channel
                let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
                feeds[channel] = continuation
                let hints = TranscriptionHints(language: language, meetingID: meetingID)
                let segments = engine.transcribe(stream, hints: hints)
                liveJobs.append(Task {
                    var count = 0
                    do {
                        for try await segment in segments {
                            count += 1
                            let mark = segment.isFinal ? "✓" : "…"
                            let start = CLISupport.timestamp(segment.startTime)
                            print("  [\(channel.rawValue) \(start)] \(mark) \(segment.text)")
                        }
                    } catch is CancellationError {
                        // Explicit command cancellation is normal teardown.
                    } catch {
                        CLIDiagnostics.write(
                            "  ⚠️ live transcription (\(channel.rawValue)) failed: \(error)")
                    }
                    return count
                })
            }
        }
        let channelFeeds = feeds

        let outputDirectory = URL(fileURLWithPath: outputPath)
        let session = RecordingSession(outputDirectory: outputDirectory)

        do {
            try await session.start(sources: sources) { chunk in
                channelFeeds[chunk.channel]?.yield(chunk)
            }
            let channels = sources.map { $0.channel.rawValue }.joined(separator: " + ")
            let suffix = transcribe ? " (live transcript below)" : ""
            print("Recording \(channels) for \(seconds)s → \(outputDirectory.path)\(suffix)")
            try await Task.sleep(for: .seconds(Double(seconds)))
            let summary = await session.stop()

            let totalSegments = await finishLiveJobs(
                channelFeeds,
                jobs: liveJobs,
                cancel: false)

            for channel in AudioChannel.allCases {
                guard let url = summary.files[channel] else { continue }
                let written = summary.secondsWritten[channel] ?? 0
                let peak = summary.peaks[channel] ?? 0
                print(String(
                    format: "  %@: %@ (%.2fs, peak %.1f%%)",
                    channel.rawValue, url.lastPathComponent, written, peak * 100
                ))
            }
            if let drift = summary.driftSeconds {
                print(String(format: "  drift: %.0f ms", drift * 1000))
            }
            if transcribe {
                print("  live segments: \(totalSegments)")
            }
            for (channel, message) in summary.errors {
                CLIDiagnostics.write("  ⚠️ \(channel.rawValue) failed: \(message)")
            }
            if summary.files.isEmpty {
                return CLIDiagnostics.failure(
                    "  no audio captured — check microphone/audio permissions for your terminal")
            }
            warnIfSystemChannelSilent(peak: summary.peaks[.system])
            return CLIExitStatus.success
        } catch {
            _ = await session.stop()
            _ = await finishLiveJobs(
                channelFeeds,
                jobs: liveJobs,
                cancel: true)
            return CLIDiagnostics.failure("error: \(error)")
        }
    }

    private static func finishLiveJobs(
        _ feeds: [AudioChannel: AsyncStream<AudioChunk>.Continuation],
        jobs: [Task<Int, Never>],
        cancel: Bool
    ) async -> Int {
        for continuation in feeds.values { continuation.finish() }
        if cancel {
            for job in jobs { job.cancel() }
        }
        var totalSegments = 0
        for job in jobs { totalSegments += await job.value }
        return totalSegments
    }
}
