import Foundation

extension Item {
  // Only positively identified, replaceable cache paths qualify. A Clean
  // selection can also contain personal files that must stay recoverable.
  func disposableCache(root: URL = home) -> Bool {
    guard !partial, !app, !managedExternally, !Exclusions.covers(id),
      CleanRules.canonical(url)
    else { return false }
    let cache = root.appendingPathComponent("Library/Caches").path + "/"
    switch group {
    case "Application caches", "Browser cache", CleanRules.update, CleanRules.slack,
      CleanRules.brew:
      return id.hasPrefix(cache) && id != cache
    case CleanRules.oldLog:
      return id.hasPrefix(root.appendingPathComponent("Library/Logs").path + "/")
        && !stamp.directory
    case "AI caches":
      return id.hasPrefix(root.appendingPathComponent("Library/Application Support").path + "/")
        && [
          "cache", "code cache", "gpucache", "dawncache", "shadercache", "gpupersistentcache",
          "graphitedawncache", "dawnwebgpucache",
        ].contains(name.lowercased())
    case "Developer caches":
      return id.hasPrefix(cache + "JetBrains/") && ["index", "caches"].contains(name)
    default: return false
    }
  }
  func eraseCache(root: URL = home) throws {
    try DryRun.requireLive()
    guard disposableCache(root: root), CleanRules.idle(url) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    try validateMove()
    guard !Exclusions.covers(id), CleanRules.canonical(url), Stamp(url) == stamp else {
      throw CocoaError(.fileWriteUnknown)
    }
    try fm.removeItem(at: url)
  }
}

enum CacheRemoval {
  static func permanentIDs(_ rows: [Item], enabled: Bool) -> Set<String> {
    guard enabled else { return [] }
    return Set(rows.filter { $0.disposableCache() }.map(\.id))
  }
  static func title(_ rows: [Item], enabled: Bool) -> String {
    let bytes = cleanSize(rows.reduce(0) { $0 + $1.bytes })
    if rows.contains(where: { $0.systemCleanup || $0.group == CleanRules.runtime }) {
      return localized("Review cleanup of {value}", bytes)
    }
    let count = permanentIDs(rows, enabled: enabled).count
    if count == 0 { return localized("Move {value} to Trash", bytes) }
    if count == rows.count { return localized("Permanently delete {value}", bytes) }
    return localized("Review cleanup of {value}", bytes)
  }
}
