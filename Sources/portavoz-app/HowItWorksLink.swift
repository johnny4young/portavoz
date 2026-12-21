import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// The one place a long explanation lives in Settings: a caption stays one
/// line, and the paragraph opens on demand instead of taking pane height.
struct HowItWorksLink: View {
    let text: String
    let identifier: String

    @State private var showsExplanation = false

    var body: some View {
        Button {
            showsExplanation.toggle()
        } label: {
            Label("How it works", systemImage: "info.circle")
                .font(.caption.weight(.medium))
                .foregroundStyle(PVDesign.accent)
                .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 4, style: .continuous))
        .accessibilityHint(L10n.text("Shows an explanation"))
        .accessibilityIdentifier(identifier)
        .popover(isPresented: $showsExplanation, arrowEdge: .bottom) {
            Text(text)
                .font(.callout)
                .foregroundStyle(PVDesign.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 320, alignment: .leading)
                .padding(16)
                .presentationBackground(PVDesign.paper)
                .accessibilityIdentifier("\(identifier)-popover")
                .pvPopoverSurface()
        }
    }
}
