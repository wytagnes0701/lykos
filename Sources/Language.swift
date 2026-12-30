import Foundation

enum Language {
  static let choices = [
    ("system", "Follow system"), ("en", "English"), ("zh-Hans", "中文"), ("zh-Hant", "繁體中文"),
    ("ja", "日本語"), ("ko", "한국어"), ("fr", "Français"), ("de", "Deutsch"), ("it", "Italiano"),
    ("es", "Español"), ("pt-BR", "Português"), ("nl", "Nederlands"),
  ]
  static func resolve(_ choice: String?, preferred: [String] = Locale.preferredLanguages) -> String
  {
    let supported = choices.dropFirst().map { $0.0 }
    if let choice, supported.contains(choice) { return choice }
    return Bundle.preferredLocalizations(from: supported, forPreferences: preferred).first ?? "en"
  }
  static let current = resolve(UserDefaults.standard.string(forKey: "burrowLanguage"))
  static let locale = Locale(identifier: current)
  static let catalog: Bundle? = Bundle.main.url(forResource: current, withExtension: "lproj")
    .flatMap(Bundle.init(url:))
}
func localized(_ key: String, _ value: String? = nil) -> String {
  let translation = Language.catalog?.localizedString(forKey: key, value: key, table: nil) ?? key
  if let value { return translation.replacingOccurrences(of: "{value}", with: value) }
  return translation
}
