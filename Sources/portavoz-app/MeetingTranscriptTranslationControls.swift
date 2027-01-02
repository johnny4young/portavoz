import PortavozCore
import PortavozDesignKit
import SwiftUI

/// Original or translated reading, plus the request, progress and failure of a translation.
struct MeetingTranscriptTranslationControls: View {
    let state: MeetingTranscriptTranslationState
    @Binding var language: String?
    let translate: @MainActor (String) -> Void
    let cancel: @MainActor () -> Void
    let openSettings: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if !state.languages.isEmpty {
                PVSegmentedControl(segments: languageSegments, selection: $language)
                    .fixedSize()
                    .accessibilityLabel(L10n.text("Transcript language"))
                    .accessibilityIdentifier("detail-transcript-language")
            }
            if let language, !state.isCurrent(language) {
                Image(systemName: PVSymbol.warning)
                    .foregroundStyle(PVDesign.caution)
                    .help("The transcript changed after this translation. Translate again to update it.")
                    .accessibilityLabel("Translation out of date")
                    .accessibilityIdentifier("detail-transcript-translation-stale")
            }
            activity
        }
    }

    private var languageSegments: [PVSegment<String?>] {
        [PVSegment(
            value: nil, title: L10n.text("Original"),
            accessibilityIdentifier: "detail-transcript-language-original")]
            + state.languages.map { code in
                PVSegment(
                    value: code, title: Self.name(code),
                    accessibilityIdentifier: "detail-transcript-language-\(code)")
            }
    }

    @ViewBuilder
    private var activity: some View {
        switch state.activity {
        case .translating:
            ProgressView().controlSize(.small)
            Button("Cancel") { cancel() }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("detail-transcript-translation-cancel")
        case .failed(reason: .missingLanguages):
            Button("Download languages") { openSettings() }
                .buttonStyle(.borderless)
                .help("Translation needs Apple's English and Spanish languages on this Mac.")
                .accessibilityIdentifier("detail-transcript-translation-settings")
            menu
        case .failed(reason: .unsupported):
            Label(
                "Translation unsupported for this language pair",
                systemImage: PVSymbol.warning)
                .font(.caption)
                .foregroundStyle(PVDesign.caution)
                .help("Apple Translation does not support translating this meeting's language pair.")
                .accessibilityIdentifier("detail-transcript-translation-unsupported")
            menu
        case .failed(reason: .temporary):
            Image(systemName: PVSymbol.error)
                .foregroundStyle(PVDesign.caution)
                .help("The last translation failed due to a temporary error. Try again.")
                .accessibilityLabel("Translation failed")
                .accessibilityIdentifier("detail-transcript-translation-failure")
            menu
        case .idle:
            menu
        }
    }

    /// Headless transcript translation needs macOS 26; Sequoia keeps live translation only.
    @ViewBuilder
    private var menu: some View {
        if MacOSTahoe.isRunning() {
            translateMenu
        } else {
            translateMenu
                .disabled(true)
                .help("Transcript translation requires macOS Tahoe or later.")
        }
    }

    private var translateMenu: some View {
        Menu {
            ForEach(TranscriptTranslation.languages.sorted(), id: \.self) { code in
                Button(Self.name(code)) { translate(code) }
                    .disabled(code == state.unsupportedTarget)
                    .accessibilityIdentifier("detail-transcript-translate-\(code)")
            }
        } label: {
            Label("Translate", systemImage: PVSymbol.translate)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityIdentifier("detail-transcript-translate")
    }

    static func name(_ code: String) -> String {
        code == "es" ? L10n.text("Spanish") : L10n.text("English")
    }
}
