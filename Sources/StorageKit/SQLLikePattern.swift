/// LIKE patterns whose `%`, `_` and `\` match literally. Every pattern built
/// here must be paired with `ESCAPE '\'` in the SQL.
enum SQLLikePattern {
    static func escaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    static func contains(_ value: String) -> String {
        "%\(escaped(value))%"
    }

    static func prefix(_ value: String) -> String {
        "\(escaped(value))%"
    }
}
