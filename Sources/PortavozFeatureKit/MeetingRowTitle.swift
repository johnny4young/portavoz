import PortavozCore

/// Library rows show the meeting's name, not the file-style date prefix the
/// title template can put in front of it; the row's own second line carries
/// the date.
public enum MeetingRowTitle {
    public static func display(_ title: String) -> String {
        TitleTemplate.withoutDatePrefix(title)
    }

    /// The meeting page also drops the default template's time: its kicker
    /// shows it, while rows need it to tell same-day meetings apart.
    public static func page(_ title: String) -> String {
        TitleTemplate.withoutDateTimePrefix(title)
    }
}
