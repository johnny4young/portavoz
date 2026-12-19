import Foundation

public enum L10n {
    public static func text(
        _ key: String,
        table: String = "Localizable",
        language: AppLanguage = .current,
        bundle rootBundle: Bundle = .main
    ) -> String {
        if let identifier = language.localeIdentifier {
            if #available(macOS 15.4, iOS 18.4, *) {
                return rootBundle.localizedString(
                    forKey: key,
                    value: key,
                    table: table,
                    localizations: [Locale.Language(identifier: identifier)])
            }
            return localizedBundle(for: identifier, in: rootBundle)
                .localizedString(forKey: key, value: key, table: table)
        }
        return rootBundle.localizedString(forKey: key, value: key, table: table)
    }

    public static func format(
        _ key: String,
        table: String = "Localizable",
        language: AppLanguage = .current,
        bundle rootBundle: Bundle = .main,
        _ arguments: CVarArg...
    ) -> String {
        let format = text(key, table: table, language: language, bundle: rootBundle)
        return String(format: format, locale: language.locale, arguments: arguments)
    }

    private static func localizedBundle(for identifier: String, in rootBundle: Bundle) -> Bundle {
        guard let path = rootBundle.path(forResource: identifier, ofType: "lproj"),
              let bundle = Bundle(path: path)
        else {
            return rootBundle
        }
        return bundle
    }
}
