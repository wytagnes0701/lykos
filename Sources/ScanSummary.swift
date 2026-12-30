import Foundation

// A previous measurement is display-only. Only a live scan may populate the review.
struct ScanSummary: Codable {
  enum Kind: String, Codable {
    case clean = "Clean"
    case ai = "AI"
    var key: String { "previousScan." + rawValue }
  }
  let kind: Kind
  let date: Date
  let bytes: Int64
  // Only fixed source categories are persisted, never filenames or chat identifiers.
  enum AISources: String, Codable {
    case codex, installers, both, noneFound
    init(_ rows: [Item]) {
      var codex = false
      var installers = false
      for row in rows where AIReviewGroup.classify(row).primary {
        if row.group == "Codex Runtime Install" { installers = true } else { codex = true }
      }
      self = codex ? (installers ? .both : .codex) : (installers ? .installers : .noneFound)
    }
    var label: String {
      let names: String
      switch self {
      case .noneFound: return "Review AI data before cleaning ·"
      case .both: names = "Codex and Codex Runtime Install"
      case .codex: names = "Codex"
      case .installers: names = "Codex Runtime Install"
      }
      return "Data from " + names + ", reviewed before cleaning ·"
    }
  }
  let aiSources: AISources?

  init(_ kind: Kind, rows: [Item], date: Date = Date()) {
    self.kind = kind
    self.date = date
    aiSources = kind == .ai ? AISources(rows) : nil
    bytes = rows.filter {
      kind == .ai ? AIReviewGroup.classify($0).primary : $0.includedInCleanTotal
    }.reduce(0) { $0 + (kind == .clean ? $1.cleanInventoryBytes : $1.bytes) }
  }

  func save(to defaults: UserDefaults) {
    guard !DryRun.active else { return }
    defaults.set(try? JSONEncoder().encode(self), forKey: kind.key)
  }

  static func read(_ kind: Kind, from defaults: UserDefaults, now: Date = Date()) -> Self? {
    guard let data = defaults.data(forKey: kind.key), data.count < 512,
      let summary = try? JSONDecoder().decode(Self.self, from: data),
      summary.kind == kind, summary.bytes >= 0,
      (0...604800).contains(now.timeIntervalSince(summary.date))
    else { return nil }
    return summary
  }
}

struct ReviewState {
  var measurements = Set<String>()
  var shownSections = Set<String>()
  var sections = Set<String>()
  var ages = [AIReviewGroup: Int]()
  var groups: Set<AIReviewGroup> = [.caches]
  mutating func applyAge(_ days: Int, to group: AIReviewGroup, rows: [Item], selection: inout Set<String>) {
    guard group.personal else { return }
    let listed = group.listed(rows, age: days)
    selection.subtract(Set(rows.map(\.id)).subtracting(listed.map(\.id)))
    ages[group] = group.ages.contains(days) ? days : nil
    if listed.isEmpty { groups.remove(group) } else { groups.insert(group) }
  }
  var runtimeOpen = false
  var extra = false
}
