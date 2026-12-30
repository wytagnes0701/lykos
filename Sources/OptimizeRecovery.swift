import SwiftUI
import SQLite3

struct OptimizeRecovery {
  let root: URL
  var folder: URL { root.appendingPathComponent("Library/Application Support/local.burrow.Cleaner.Next/Recovery") }
  var permissions: URL { folder.appendingPathComponent("home.json") }
  var database: URL { root.appendingPathComponent("Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2") }
  var archive: URL { folder.appendingPathComponent("history.sqlite") }
  var checkpoint: URL { folder.appendingPathComponent("quicklook.pending") }
  enum Action: String, CaseIterable, Identifiable {
    case repair = "Repair home folder access"
    case undo = "Restore previous permissions"
    case history = "Archive quarantine history older than 90 days"
    case restore = "Restore quarantine history"
    case script = "Refresh Quick Look and thumbnails"
    var id: String { rawValue }
  }
  func prepare() throws {
    try DryRun.requireLive()
    try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var s = stat()
    guard Catalog.directory(folder), lstat(folder.path, &s) == 0, s.st_uid == getuid(),
      s.st_mode & 0o077 == 0 else { throw CocoaError(.fileWriteNoPermission) }
  }
  struct Access: Codable {
    let inode: UInt64, device: Int32, mode: mode_t
  }
  func access(restore: Bool, verify: (Int32) -> Bool = { _ in true }) throws {
    try DryRun.requireLive()
    guard Catalog.directory(root) else { throw CocoaError(.fileWriteNoPermission) }
    let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { close(fd) }
    var s = stat()
    guard fstat(fd, &s) == 0, s.st_uid == getuid(), s.st_mode & 0o7000 == 0 else {
      throw CocoaError(.fileWriteNoPermission)
    }
    try prepare()
    let before = s.st_mode & 0o777
    let target: mode_t
    if restore {
      let saved = try JSONDecoder().decode(Access.self, from: Data(contentsOf: permissions))
      guard saved.inode == s.st_ino, saved.device == s.st_dev, saved.mode <= 0o777,
        before == saved.mode || before == (saved.mode | 0o700) else { throw CocoaError(.fileWriteUnknown) }
      target = saved.mode
    } else {
      target = before | 0o700
      if before == target {
        guard Job.checkPermissions(root).0 else { throw CocoaError(.fileWriteNoPermission) }
        return
      }
      let saved = Access(inode: s.st_ino, device: s.st_dev, mode: before)
      try JSONEncoder().encode(saved).write(to: permissions, options: .withoutOverwriting)
    }
    guard fchmod(fd, target) == 0, fstat(fd, &s) == 0, s.st_mode & 0o777 == target,
      verify(fd), restore || Job.checkPermissions(root).0 else {
      if fchmod(fd, before) == 0 && !restore { try? fm.removeItem(at: permissions) }
      throw CocoaError(.fileWriteNoPermission)
    }
    if restore { try fm.removeItem(at: permissions) }
  }

  // Archive history rows only. Never change file quarantine attributes or
  // macOS execution policy. Commit and sync the private copy before deletion.
  func history(restore: Bool, now: Date = Date(), beforeCommit: () throws -> Void = {}) throws -> Int {
    try DryRun.requireLive()
    try prepare()
    let error = CocoaError(.fileWriteUnknown)
    func owned(_ url: URL) -> Bool {
      var s = stat()
      return CleanRules.canonical(url) && lstat(url.path, &s) == 0 && s.st_uid == getuid()
        && s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1
    }
    guard owned(database), !Exclusions.covers(database.path) else { throw error }
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
      let db else { throw error }
    sqlite3_busy_timeout(db, 1200)
    func run(_ sql: String) throws {
      if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK { throw error }
    }
    func count(_ sql: String) throws -> Int {
      var stmt: OpaquePointer?
      defer { sqlite3_finalize(stmt) }
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
        sqlite3_step(stmt) == SQLITE_ROW else { throw error }
      return Int(sqlite3_column_int64(stmt, 0))
    }
    try run("PRAGMA trusted_schema=OFF")
    guard try count("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='LSQuarantineEvent'") == 1,
      try count("SELECT count(*) FROM sqlite_master WHERE type='trigger' AND tbl_name='LSQuarantineEvent'") == 0
    else { throw error }
    let source = "main.LSQuarantineEvent"
    let key = "LSQuarantineEventIdentifier"
    let date = "LSQuarantineTimeStamp"
    let eligible = "typeof(\(date)) IN ('integer','real') AND \(date)>0 AND \(date)<\(Int(now.timeIntervalSinceReferenceDate)-90*86400) AND \(key) IS NOT NULL"
    let n = try count("SELECT count(*) FROM \(source) WHERE \(eligible)")
    if !restore && n == 0 { return 0 }
    let scratch = folder.appendingPathComponent(UUID().uuidString + ".sqlite")
    if restore {
      guard owned(archive) else { throw error }
    } else {
      let fd = open(scratch.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
      guard fd >= 0 else { throw error }
      close(fd)
    }
    defer {
      sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
      if !restore { try? fm.removeItem(at: scratch) }
    }
    func attach(_ url: URL) throws {
      try run("ATTACH DATABASE '" + url.path.replacingOccurrences(of: "'", with: "''") + "' AS saved")
    }
    if !restore {
      try attach(scratch)
      try run("PRAGMA saved.synchronous=FULL")
      try run("CREATE TABLE saved.events AS SELECT * FROM \(source) WHERE \(eligible)")
      guard try count("SELECT count(*) FROM saved.events") > 0 else { return 0 }
      try run("DETACH DATABASE saved")
      guard renamex_np(scratch.path, archive.path, UInt32(RENAME_EXCL)) == 0 else { throw error }
    }
    try attach(archive)
    try run("BEGIN IMMEDIATE")
    let total = try count("SELECT count(*) FROM saved.events")
    guard total > 0, try count("SELECT count(DISTINCT \(key)) FROM saved.events") == total else { throw error }
    if restore {
      guard try count("SELECT count(*) FROM (SELECT * FROM \(source) WHERE \(key) IN (SELECT \(key) FROM saved.events) EXCEPT SELECT * FROM saved.events)") == 0 else { throw error }
      try run("INSERT INTO \(source) SELECT * FROM saved.events EXCEPT SELECT * FROM \(source)")
    }
    guard try count("SELECT count(*) FROM (SELECT * FROM saved.events EXCEPT SELECT * FROM \(source))") == 0
    else { throw error }
    if !restore {
      try run("DELETE FROM \(source) WHERE \(eligible) AND \(key) IN (SELECT \(key) FROM saved.events)")
      guard sqlite3_changes(db) == total else { throw error }
    }
    try beforeCommit()
    try run("COMMIT")
    try run("DETACH DATABASE saved")
    if restore { try fm.removeItem(at: archive) }
    return total
  }

  // Only these fixed, repeatable scripts can be dispatched. A failure leaves
  // the current step pending for explicit retry after restarting Lykos.
  private static func execute(_ script: String) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", script]
    p.environment = ["PATH": "/usr/bin:/bin", "HOME": home.path]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if p.isRunning { p.terminate() } }
    p.waitUntilExit()
    guard p.terminationReason == .exit, p.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
  }
  func scripts(run: (String) throws -> Void = Self.execute) throws {
    try DryRun.requireLive()
    try prepare()
    let steps = ["exec /usr/bin/qlmanage -r", "exec /usr/bin/qlmanage -r cache"]
    var start = 0
    if fm.fileExists(atPath: checkpoint.path) {
      guard let index = Int(try String(contentsOf: checkpoint, encoding: .utf8)), steps.indices.contains(index)
      else { throw CocoaError(.fileReadCorruptFile) }
      start = index
    }
    for i in start..<steps.count {
      try String(i).write(to: checkpoint, atomically: true, encoding: .utf8)
      try run(steps[i])
    }
    try fm.removeItem(at: checkpoint)
  }
  func perform(_ action: Action) throws -> String {
    try DryRun.requireLive()
    switch action {
    case .repair, .undo: try access(restore: action == .undo)
    case .history, .restore:
      return localized("History records processed: {value}", String(try history(restore: action == .restore)))
    case .script: try scripts()
    }
    return localized("Completed")
  }
}

struct OptimizeRecoveryReview: View {
  let manager = OptimizeRecovery(root: home)
  @State private var selection: OptimizeRecovery.Action?
  @State private var busy = false
  @State private var message = ""
  @Environment(\.dismiss) var dismiss
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(localized("Repairs and recovery")).font(.title2.bold())
      Text(localized("Only owner access changes. File quarantine stays enabled.")).fixedSize(horizontal: false, vertical: true)
      ForEach(OptimizeRecovery.Action.allCases) { action in
        Button(DryRun.title(localized(action.rawValue))) { if !DryRun.preview("Optimize", action.rawValue) { selection = action } }
          .disabled((action == .restore && !fm.fileExists(atPath: manager.archive.path))
            || (action == .undo && !fm.fileExists(atPath: manager.permissions.path))
            || (action == .history && fm.fileExists(atPath: manager.archive.path)))
      }
      if fm.fileExists(atPath: manager.checkpoint.path) {
        Text(localized("Run again to resume the interrupted step."))
      }
      Text(message).textSelection(.enabled)
      HStack { if busy { ProgressView().controlSize(.small) }; Spacer()
        Button(localized("Close")) { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }.padding(24).frame(width: 540).disabled(busy).interactiveDismissDisabled(busy)
      .alert(localized("Run selected maintenance?"), isPresented: Binding(
        get: { selection != nil }, set: { if !$0 { selection = nil } }), presenting: selection) { action in
          Button(localized("Cancel"), role: .cancel) {}
          Button(localized("Run selected tasks")) {
            busy = true
            message = ""
            let token = ActiveOperations.begin()
            Task {
              defer { busy = false; ActiveOperations.finish(token) }
              do { message = try await Task.detached { try manager.perform(action) }.value }
              catch { message = localized("Failed") + " · " + error.localizedDescription }
            }
          }
        } message: { action in Text(localized(action.rawValue)) }
  }
}
