import Cocoa
import SQLite3

// Applied only to the dedicated AI review. Inventory totals include locked rows.
struct AIRetention {
  let days: Int
  let locked: Bool
  static func minimum(_ item: Item) -> Int? {
    switch item.group {
    case "Codex Runtime Install": return 14
    case "Codex Old Version", CleanRules.codexTemp: return 30
    case AIScan.archived: return 90
    case AIScan.worktree: return 90
    case "AI caches":
      let path = item.id.lowercased()
      if path.contains("/.codex/tmp") || path.contains("huggingface") || path.contains("ollama") { return nil }
      if path.contains("/.cache/claude") || path.contains("/claude/") || path.contains("/com.anthropic.") { return 30 }
      if path.contains("/cursor/") || path.contains("/com.todesktop.230313mzl4w4u92") { return 21 }
      if path.contains("/codex/") || path.contains("/.codex/") || path.contains("/.cache/codex")
        || path.contains("/com.openai.") { return 14 }
      return nil
    default: return nil
    }
  }
  // A file's age alone never proves a conversation has ended. Require explicit
  // archive and pin state and a known last-activity time. Unsupported schemas,
  // missing records and unreadable databases yield no removable conversations.
  static func inactive(_ root: URL, now: Date = Date()) -> Set<String> {
    let dbFile = root.appendingPathComponent(".codex/state_5.sqlite")
    let states: [String: Bool] = AIScan.metadata(dbFile) { db in
      var stmt: OpaquePointer?
      defer { sqlite3_finalize(stmt) }
      let sql = "SELECT id, archived, pinned, updated_at FROM main.threads"
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
      var result = [String: Bool]()
      while !Task.isCancelled {
        switch sqlite3_step(stmt) {
        case SQLITE_DONE: return result
        case SQLITE_ROW:
          guard let text = sqlite3_column_text(stmt, 0) else { continue }
          let id = String(cString: text).lowercased()
          guard UUID(uuidString: id) != nil, sqlite3_column_bytes(stmt, 0) == 36 else { continue }
          let updated = sqlite3_column_int64(stmt, 3)
          result[id] = result[id] == nil && (1...3).allSatisfy { sqlite3_column_type(stmt, Int32($0)) == SQLITE_INTEGER }
            && sqlite3_column_int(stmt, 1) == 1 && sqlite3_column_int(stmt, 2) == 0
            && updated > 0 && Double(updated) < now.timeIntervalSince1970 - 90 * 86400
        default: return [:]
        }
      }
      return [:]
    }
    return Set(states.compactMap { $0.value ? $0.key : nil })
  }

  static func assess(_ row: Item, inactive: Set<String>, now: Date = Date()) -> Self {
    guard let days = minimum(row) else { return Self(days: 0, locked: true) }
    let cutoff = AIScan.Cutoff(days: days, now: now)
    var locked = row.partial || !cutoff.includes(row.stamp) || !CleanRules.canonical(row.url)
    if row.group == AIScan.archived {
      locked = locked || !inactive.contains(AIScan.threadID(row))
    } else if row.group != AIScan.worktree {
      locked = locked || !safeTree(row.url, cutoff: cutoff)
    }
    return Self(days: days, locked: locked)
  }

  // Directory timestamps miss edits to existing children. Check every child
  // without following links, crossing volumes, or reading conversation bodies.
  static func safeTree(_ url: URL, cutoff: AIScan.Cutoff) -> Bool {
    guard let top = Stamp(url), top.directory else { return false }
    var stack = [url]
    while let path = stack.popLast() {
      var s = stat()
      guard !Task.isCancelled, lstat(path.path, &s) == 0, s.st_dev == top.device,
        s.st_uid == getuid(), s.st_flags & UInt32(SF_DATALESS) == 0,
        cutoff.includes(seconds: s.st_mtimespec.tv_sec, nanos: s.st_mtimespec.tv_nsec)
      else { return false }
      let name = path.lastPathComponent.lowercased()
      if ["sessions", "conversations", "chats", "models", "agent-transcripts", "indexeddb",
          "local storage", "session storage", "leveldb", "lock", "singletonlock"].contains(name)
        || ["jsonl", "sqlite", "sqlite3", "db", "lock", "gguf", "safetensors"].contains(path.pathExtension.lowercased())
        || name.hasSuffix(".jsonl.zst") || name.hasSuffix("-wal") || name.hasSuffix("-shm") { return false }
      if s.st_mode & S_IFMT == S_IFDIR {
        guard let kids = try? fm.contentsOfDirectory(at: path, includingPropertiesForKeys: nil) else { return false }
        stack += kids
      } else if s.st_mode & S_IFMT != S_IFREG || s.st_nlink != 1 { return false }
    }
    return Stamp(url) == top
  }
  static func validate(_ row: Item, root: URL = home) throws {
    guard let policy = row.aiRetention else { return }
    let failure = CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
      localized("Active or unverified data is protected.")])
    guard !policy.locked, row.matchesScan, !Exclusions.covers(row.id),
      !row.held(by: Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }))
    else { throw failure }
    if row.group == AIScan.archived {
      // A newly created live copy supersedes even an old archived transcript.
      let id = AIScan.threadID(row)
      let inventory = AIScan.candidates(root, inventory: true)
      guard inventory.contains(where: { $0.0.path == row.id }),
        !inventory.contains(where: {
          $0.1 == AIScan.codex && $0.0.lastPathComponent.lowercased().contains(id)
        }), !assess(row, inactive: inactive(root)).locked else { throw failure }
    } else {
      guard !assess(row, inactive: []).locked, row.group == AIScan.worktree || CleanRules.idle(row.url)
      else { throw failure }
    }
  }
}
