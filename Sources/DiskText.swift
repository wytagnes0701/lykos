import Foundation

enum DiskText {
  // Keep regional date and number conventions when the app and Mac use the same language.
  static let locale: Locale = {
    let system = Locale.current.language
    let chosen = Language.locale.language
    return system.languageCode == chosen.languageCode && system.script == chosen.script
      ? Locale.current : Language.locale
  }()

  static func count(_ number: Int, smaller: Bool = false) -> String {
    if number == 1 { return localized(smaller ? "1 smaller item" : "1 item") }
    let value = number.formatted(.number.locale(locale))
    return localized(smaller ? "{value} smaller items" : "{value} items", value)
  }

  static func usage(used: Int64, capacity: Int64) -> String {
    let amount = cleanSize(used)
    let limit = cleanSize(capacity)
    // Elide the first unit only when the denominator supplies the same unit.
    let common = [" MB", " GB", " TB"].first { amount.hasSuffix($0) && limit.hasSuffix($0) }
    let prefix = String(amount.dropLast(common?.count ?? 0))
    return localized("Used {value}", prefix + " / " + limit)
  }

  static func amount(_ bytes: Int64, partial: Bool) -> String {
    partial ? localized("About {value}", size(bytes)) : size(bytes)
  }

  static func parentNote(_ parent: Int64?, total: Int64) -> String? {
    guard let parent, parent > total, cleanSize(parent) != cleanSize(total) else { return nil }
    return localized("About {value} in total", cleanSize(parent))
  }

  static func change(_ delta: Int64, since date: Date) -> String {
    let key = delta > 0 ? "Up {value} since {date}" : "Down {value} since {date}"
    let day = date.formatted(.dateTime.day().month().locale(locale))
    return localized(key, size(abs(delta))).replacingOccurrences(of: "{date}", with: day)
  }
}
