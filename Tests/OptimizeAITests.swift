#if TESTING
import Foundation
import SQLite3

enum OptimizeAITests {
  static func run() throws {
    let root = try SessionTests.makeExactPathRoot()
    defer { try? fm.removeItem(at: root) }
    let manager = OptimizeRecovery(root: root)
    try manager.prepare()
    let now = Date()
    func directory(_ path: String) throws -> URL {
      let url = root.appendingPathComponent(path)
      try fm.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }
    func sqlite(_ file: URL, _ sql: String) throws -> Int {
      precondition(file.path.hasPrefix(root.path + "/"))
      var db: OpaquePointer?
      defer { sqlite3_close(db) }
      guard sqlite3_open(file.path, &db) == SQLITE_OK,
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
      return Int(sqlite3_changes(db))
    }
    func mode() -> mode_t {
      var s = stat()
      precondition(lstat(root.path, &s) == 0)
      return s.st_mode & 0o777
    }
    precondition(chmod(root.path, 0o550) == 0)
    precondition((try? manager.access(restore: false, verify: { _ in false })) == nil && mode() == 0o550)
    try manager.access(restore: false)
    precondition(mode() == 0o750)
    try manager.access(restore: true)
    precondition(mode() == 0o550)
    precondition(chmod(root.path, 0o700) == 0)
    let link = root.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: link, withDestinationURL: root)
    precondition((try? OptimizeRecovery(root: link).access(restore: false)) == nil)
    let db = manager.database
    _ = try directory("Library/Preferences")
    let seconds = Int(now.timeIntervalSinceReferenceDate)
    _ = try sqlite(db, """
      CREATE TABLE LSQuarantineEvent(LSQuarantineEventIdentifier TEXT PRIMARY KEY, LSQuarantineTimeStamp REAL, name TEXT);
      INSERT INTO LSQuarantineEvent VALUES ('old',1,'original'), ('new',\(seconds),'new'),
        ('boundary',\(seconds-90*86400),'boundary');
      """)
    func contains(_ value: String) throws -> Bool {
      try sqlite(db, "UPDATE LSQuarantineEvent SET name=name WHERE name='\(value)'") == 1
    }
    do {
      _ = try manager.history(restore: false, now: now) { throw CancellationError() }
      preconditionFailure("Transaction committed after cancellation")
    } catch is CancellationError {}
    let preserved = try contains("original")
    precondition(preserved)
    _ = try manager.history(restore: true)
    let archived = try manager.history(restore: false, now: now)
    let old = try contains("original"), fresh = try contains("new"), boundary = try contains("boundary")
    precondition(archived == 1 && !old && fresh && boundary)
    _ = try sqlite(db, "INSERT INTO LSQuarantineEvent VALUES ('old',1,'replacement')")
    precondition((try? manager.history(restore: true)) == nil && fm.fileExists(atPath: manager.archive.path))
    _ = try sqlite(db, "DELETE FROM LSQuarantineEvent WHERE name='replacement'")
    let restored = try manager.history(restore: true)
    let intact = try contains("original")
    precondition(restored == 1 && intact)
    var calls = [String]()
    do {
      try manager.scripts { command in
        calls.append(command)
        if calls.count == 2 { throw CancellationError() }
      }
      preconditionFailure("Failed command ignored")
    } catch is CancellationError {}
    try OptimizeRecovery(root: root).scripts { calls.append($0) }
    precondition(calls.count == 3 && calls[0] != calls[1] && calls[1] == calls[2])
    precondition(!fm.fileExists(atPath: manager.checkpoint.path))
    print("PASS Optimize mock — mode rollback, symlink, history cutoff, transaction abort, conflict, restore and script retry")

    func age(_ file: URL, _ days: Int) throws {
      try fm.setAttributes([.modificationDate: now.addingTimeInterval(-Double(days)*86400)], ofItemAtPath: file.path)
    }
    func locked(_ url: URL, _ group: String) -> Bool {
      AIRetention.assess(Item(url, group)!, inactive: [], now: now).locked
    }
    for (path, days) in [(".cache/codex",14), (".cache/claude",30), ("Library/Application Support/Cursor/Cache",21)] {
      let cache = try directory(path)
      try age(cache, days-1)
      precondition(locked(cache, "AI caches"))
      try age(cache, days+1)
      precondition(!locked(cache, "AI caches"))
      let child = cache.appendingPathComponent("session.jsonl")
      try Data("fixture".utf8).write(to: child)
      try age(child, 100)
      try age(cache, 100)
      precondition(locked(cache, "AI caches"))
    }
    let runtime = try directory(".cache/codex-runtimes/codex-runtime-install-mock")
    try age(runtime, 15)
    precondition(!locked(runtime, "Codex Runtime Install"))
    let recent = runtime.appendingPathComponent("recent")
    try Data([1]).write(to: recent)
    try age(runtime, 15)
    precondition(locked(runtime, "Codex Runtime Install"))
    let thread = UUID().uuidString.lowercased()
    let file = try directory(".codex/archived_sessions").appendingPathComponent("rollout-2025-01-01T00-00-00-" + thread + ".jsonl")
    try Data([1]).write(to: file)
    try age(file, 120)
    var chat = Item(file, AIScan.archived)!
    let state = root.appendingPathComponent(".codex/state_5.sqlite")
    precondition(AIRetention.inactive(root).isEmpty)
    _ = try sqlite(state, "CREATE TABLE threads(id TEXT, archived INTEGER, updated_at INTEGER); INSERT INTO threads VALUES ('\(thread)',1,1)")
    precondition(AIRetention.inactive(root).isEmpty)
    _ = try sqlite(state, "ALTER TABLE threads ADD COLUMN pinned INTEGER DEFAULT 0")
    let ids = AIRetention.inactive(root)
    precondition(ids == [thread])
    chat.aiRetention = AIRetention.assess(chat, inactive: ids)
    precondition(chat.aiRetention?.locked == false)
    _ = try sqlite(state, "UPDATE threads SET pinned=1")
    precondition(AIRetention.inactive(root).isEmpty && (try? AIRetention.validate(chat, root: root)) == nil)
    _ = try sqlite(state, "UPDATE threads SET pinned=0, updated_at=\(Int(now.timeIntervalSince1970))")
    precondition(AIRetention.inactive(root).isEmpty)
    _ = try sqlite(state, "UPDATE threads SET archived=0, updated_at=1")
    precondition(AIRetention.inactive(root).isEmpty)
    for group in [AIScan.codex, AIScan.claude, AIScan.pi, AIScan.cursor] { precondition(locked(file, group)) }
    print("PASS AI mock — provider ages, nested active files, transcript protection, missing metadata, pin and reactivation")
  }
}
#endif
