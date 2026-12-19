import Foundation

public enum L10n {
    public static func text(
        _ key: String,
        table: String = "Localizable",
        language: AppLanguage = .current,
        bundle rootBundle: Bundle = .main
    ) -> String {
        localizedBundle(for: language, in: rootBundle)
            .localizedString(forKey: key, value: key, table: table)
    }

    public static func format(
        _ key: String,
        table: String = "Localizable",
        bundle rootBundle: Bundle = .main,
        _ arguments: CVarArg...
    ) -> String {
        let format = text(key, table: table, bundle: rootBundle)
        return String(format: format, locale: AppLanguage.current.locale, arguments: arguments)
    }

    private static func localizedBundle(for language: AppLanguage, in rootBundle: Bundle) -> Bundle {
        guard let identifier = language.localeIdentifier,
              let path = rootBundle.path(forResource: identifier, ofType: "lproj"),
              let bundle = Bundle(path: path)
        else {
            return rootBundle
        }
        return bundle
    }
}
