import PortavozCore

/// How a voice is named: "You", else its name, else its diarization label.
public enum VoiceName {
    nonisolated public static func of(isMe: Bool, name: String?, label: String) -> String {
        isMe ? L10n.text("You") : name ?? label
    }

    nonisolated public static func of(_ speaker: Speaker) -> String {
        of(isMe: speaker.isMe, name: speaker.displayName, label: speaker.label)
    }

    /// VoiceOver value: whether the name belongs to this meeting or a remembered person.
    public static func linkState(_ speaker: Speaker) -> String {
        speaker.personID == nil
            ? L10n.text("Meeting-only name")
            : L10n.text("Linked to a remembered person")
    }
}
