import PortavozCore
import SwiftUI
import PortavozFeatureKit

/// Displays user-confirmed `wrong → right` vocabulary corrections inside Settings › Vocabulary.
struct LearnedVocabularyRows: View {
    private let library = LearnedVocabularyLibrary.shared

    private var corrections: [VocabularyCorrection] {
        library.corrections
    }

    var body: some View {
        if !corrections.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Learned from corrections")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.ink3)
                ForEach(corrections) { correction in
                    HStack {
                        Text(verbatim: "\(correction.wrong) → \(correction.right)")
                            .font(.callout)
                        Spacer()
                        Button {
                            library.remove(id: correction.id)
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
