import Foundation

// Directory totals are previews only. A descendant may change without changing
// the directory stamp. Neither removal nor the growth baseline can use a preview.
struct DiskIndex: Codable {
  static let key = "analyzeDirectoryIndex.v1"
  struct Entry: Codable {
    let device: Int32
    let inode: UInt64
    let seconds, nanos: Int
    let bytes: Int64
    let date: Date
    let limited: Bool

    init(_ stamp: Stamp, bytes: Int64, limited: Bool, date: Date = Date()) {
      device = stamp.device
      inode = stamp.inode
      seconds = stamp.seconds
      nanos = stamp.nanos
      self.bytes = bytes
      self.date = date
      self.limited = limited
    }
    func valid(at now: Date) -> Bool {
      bytes > 0 && bytes < (1 << 50) && (0..<86400).contains(now.timeIntervalSince(date))
    }
  }

  var entries = [String: Entry]()
  static func load(_ defaults: UserDefaults) -> Self {
    guard let data = defaults.data(forKey: key), data.count < 1_000_000,
          let index = try? PropertyListDecoder().decode(Self.self, from: data),
          index.entries.count <= 1024 else { return Self() }
    return index
  }
  func preview(_ url: URL, limited: Bool, now: Date = Date()) -> Item? {
    guard let e = entries[DiskBaseline.key(url.path)], e.limited == limited, e.valid(at: now),
      let stamp = Stamp(url), stamp.directory, e.device == stamp.device, e.inode == stamp.inode,
      e.seconds == stamp.seconds, e.nanos == stamp.nanos,
      let item = Item(url, "Disk", reportedBytes: e.bytes, incomplete: true), item.stamp == stamp
    else { return nil }
    return item
  }
  static func commit(_ fresh: Self, targets: [URL], defaults: UserDefaults) {
    var merged = load(defaults).entries
    // A completed large scan must also evict superseded previews. Iterating
    // the target list bounds extra storage to the existing 1,024 entries.
    for url in targets {
      if merged.isEmpty { break }
      merged.removeValue(forKey: DiskBaseline.key(url.path))
    }
    merged.merge(fresh.entries) { _, new in new }
    let now = Date()
    let ordered = merged.filter { $0.value.valid(at: now) }.sorted { $0.value.date > $1.value.date }
    let result = Self(entries: Dictionary(uniqueKeysWithValues: ordered.prefix(1024).map { ($0.key,$0.value) }))
    if let data = try? PropertyListEncoder().encode(result) { defaults.set(data, forKey: key) }
  }
}

// One instance per synchronous directory walk. No mutable state crosses workers.
final class DiskPass {
  let url: URL
  let budget: UInt64
  let limited: Bool
  var expired: Int32 = 0
  var index = DiskIndex()
  init(_ url: URL, budget: UInt64, limited: Bool) {
    self.url = url
    self.budget = budget
    self.limited = limited
  }
  func child(_ name: String, inode: UInt64, bytes: Int64) {
    guard index.entries.count < 256, bytes > 0 else { return }
    let path = url.appendingPathComponent(name, isDirectory: true)
    guard let stamp = Stamp(path), stamp.directory, stamp.inode == inode else { return }
    index.entries[DiskBaseline.key(path.path)] = DiskIndex.Entry(stamp, bytes: bytes, limited: limited)
  }
}
