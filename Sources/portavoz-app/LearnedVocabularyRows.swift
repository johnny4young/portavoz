import PortavozCore
import SwiftUI

/// Displays user-confirmed `wrong → right` vocabulary corrections inside Settings › Vocabulary.
struct LearnedVocabularyRows: View {
    @AppStorage(LearnedVocabularyStore.defaultsKey) private var rawCorrections = ""

    private var corrections: [VocabularyCorrection] {
        VocabularyCorrectionEngine.decode(rawCorrections)
    }

    var body: some View {
        if !corrections.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Learned from corrections")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.ink3)
                ForEach(corrections) { correction in
                    HStack {
                        Text("\(correction.wrong) → \(correction.right)")
                            .font(.callout)
                        Spacer()
                        Button {
                            LearnedVocabularyStore.remove(id: correction.id)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.ink3)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.format("Remove learned correction \"%@\"", correction.wrong))
                        .accessibilityLabel(
                            L10n.format("Remove learned correction \"%@\"", correction.wrong))
                        .accessibilityIdentifier("settings-learned-correction-remove-\(correction.id)")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("settings-learned-correction-\(correction.id)")
                }
            }
            .padding(.top, 4)
        }
    }
}
