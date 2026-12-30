import Foundation
import SQLite3

enum AIScan {
  static let codex = "Codex Session"
  static let archived = "Codex Archived Session"
  static let claude = "Claude Session"
  static let cursor = "Cursor Transcript"
  static let pi = "Pi Session"
  static let worktree = "Codex Worktree"
  static let days = 30
  static func manual(_ group: String) -> Bool {
    [codex, archived, claude, cursor, pi, worktree].contains(group)
  }
  static func section(_ group: String) -> String {
    switch group {
    case worktree: "Worktrees"
    case codex, archived, claude, cursor, pi: "Sessions"
    case "Codex Runtime Install": "Runtime installs"
    default: "Caches & old versions"
    }
  }
  private static let uuid =
    #"[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}"#
  private static let rollout =
    #"rollout-[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}-"# + uuid
    + "(?:_" + uuid + ")?" + #"\.jsonl(?:\.zst)?"#
  static func threadID(_ item: Item) -> String {
    guard item.group == codex || item.group == archived, matches(item.name, rollout) else {
      return item.id
    }
    return rolloutID(item.name) ?? item.id
  }
  static func rolloutID(_ name: String) -> String? {
    guard matches(name, rollout), let range = name.range(of: uuid, options: .regularExpression) else { return nil }
    return String(name[range]).lowercased()
  }
  private static func matches(_ name: String, _ pattern: String) -> Bool {
    name.range(of: "\\A" + pattern + "\\z", options: .regularExpression) != nil
  }
  // “Older than” excludes the instant at the boundary. Keep filesystem nanoseconds
  // separate so rounding the modification date never makes a young file eligible.
  struct Cutoff {
    let seconds: Int
    let nanos: Int
    init(days: Int, now: Date = Date()) {
      let instant = now.timeIntervalSince1970
      let whole = floor(instant)
      seconds = Int(whole) - days * 86400
      nanos = Int(((instant - whole) * 1_000_000_000).rounded(.down))
    }
    func includes(_ stamp: Stamp) -> Bool {
      includes(seconds: stamp.seconds, nanos: stamp.nanos)
    }
    func includes(seconds: Int, nanos: Int) -> Bool {
      (seconds, nanos) < (self.seconds, self.nanos)
    }
  }
  private static func stale(_ stamp: Stamp) -> Bool {
    Cutoff(days: days).includes(stamp)
  }
  private static func regular(_ file: URL) -> Bool {
    var info = stat()
    return lstat(file.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
      && info.st_nlink == 1 && info.st_uid == getuid()
      && Catalog.canonical(file.resolvingSymlinksInPath()) == Catalog.canonical(file)
  }
  private static func absent(_ file: URL) -> Bool {
    var info = stat()
    return lstat(file.path, &info) != 0 && errno == ENOENT
  }
  // Inventory only. Never make the shared history database a cleanup candidate.
  struct ChatStorage {
    let thread: String
    let logical: Int64
    let indexed: Int64
  }
  // Nested Cursor transcripts contribute to the preview of their parent chat only.
  private static func cursorAttachments(_ item: Item) -> Int64 {
    let parent = item.url.deletingLastPathComponent()
    let name = parent.lastPathComponent
    guard matches(name, uuid), item.name == name + ".jsonl",
      parent.deletingLastPathComponent().lastPathComponent == "agent-transcripts"
    else { return 0 }
    let folder = parent.appendingPathComponent("subagents")
    guard Catalog.directory(folder), !Exclusions.covers(folder.path) else { return 0 }
    var total: Int64 = 0
    for file in children(folder) {
      if Task.isCancelled { return 0 }
      var info = stat()
      guard matches(file.lastPathComponent, uuid + #"\.jsonl"#), regular(file),
        !Exclusions.covers(file.path), lstat(file.path, &info) == 0,
        info.st_size > 0 && info.st_size <= Int64.max - total
      else { continue }
      total += info.st_size
    }
    return total
  }
  static func chatStorage(_ item: Item, index: [String: Int64]) -> ChatStorage? {
    guard manual(item.group), item.group != worktree else { return nil }
    var info = stat()
    guard lstat(item.id, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_size >= 0, item.stamp == Stamp(item.url)
    else { return nil }
    let id = threadID(item)
    return ChatStorage(
      thread: id, logical: info.st_size,
      indexed: item.group == cursor ? cursorAttachments(item)
        : (item.group == codex || item.group == archived ? index[id] ?? 0 : 0))
  }
  static func metadata<Value>(_ file: URL, read: (OpaquePointer) -> [String: Value])
    -> [String: Value]
  {
    guard regular(file), !Exclusions.covers(file.path), !Task.isCancelled else { return [:] }
    let wal = URL(fileURLWithPath: file.path + "-wal")
    let shm = URL(fileURLWithPath: file.path + "-shm")
    // Immutable reads ignore rollback journals and can expose uncommitted pages.
    let journal = URL(fileURLWithPath: file.path + "-journal")
    guard absent(journal), !Exclusions.covers(wal.path), !Exclusions.covers(shm.path),
      let before = Stamp(file)
    else { return [:] }
    let closed = absent(wal) && absent(shm)
    guard closed || (regular(wal) && regular(shm)) else { return [:] }
    // Avoid creating WAL sidecars when the database is closed.
    let source = closed ? file.absoluteString + "?immutable=1" : file.path
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(source, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
      let db, sqlite3_db_readonly(db, "main") == 1
    else { return [:] }
    sqlite3_progress_handler(db, 10000, { _ in Task.isCancelled ? 1 : 0 }, nil)
    let result = read(db)
    guard absent(journal), before == Stamp(file),
      !closed || (absent(wal) && absent(shm))
    else { return [:] }
    return result
  }
  static func projectSummary(_ root: URL, threads: Set<String>) -> String {
    guard !threads.isEmpty else { return "" }
    let projects: [String: String] = metadata(root.appendingPathComponent(".codex/state_5.sqlite"))
    { db in
      var statement: OpaquePointer?
      defer { sqlite3_finalize(statement) }
      guard
        sqlite3_prepare_v2(db, "SELECT cwd FROM main.threads WHERE id = ?", -1, &statement, nil)
          == SQLITE_OK
      else { return [:] }
      var names = [String: String]()
      for id in threads where UUID(uuidString: id) != nil {
        guard !Task.isCancelled, sqlite3_reset(statement) == SQLITE_OK,
          sqlite3_bind_text(
            statement, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
        else { return [:] }
        switch sqlite3_step(statement) {
        case SQLITE_DONE: continue
        case SQLITE_ROW:
          guard let raw = sqlite3_column_text(statement, 0) else { continue }
          let path = String(cString: raw)
          guard path.hasPrefix("/"), path.utf8.count == sqlite3_column_bytes(statement, 0),
            path.rangeOfCharacter(from: .controlCharacters) == nil
          else { continue }
          let folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
          guard folder.path != "/", folder.path != root.path, folder.path != home.path,
            !Exclusions.covers(folder.path)
          else { continue }
          names[id] = folder.lastPathComponent
        default: return [:]
        }
      }
      return names
    }
    let counts = projects.values.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
    let top = counts.sorted { a, b in a.value == b.value ? a.key < b.key : a.value > b.value }
      .prefix(2)
    guard !top.isEmpty else { return "" }
    let names = top.map { $0.key }
    if Language.current == "en" { return ", mostly from " + names.joined(separator: " and ") }
    return " · " + localized("Main projects: {value}", names.joined(separator: ", "))
  }
  static func historySizes(_ root: URL) -> [String: Int64] {
    metadata(root.appendingPathComponent(".codex/thread_history_1.sqlite")) { db in
      var statement: OpaquePointer?
      defer { sqlite3_finalize(statement) }
      // Realtime history is optional. Only aggregate an actual table in this database.
      var schema: OpaquePointer?
      defer { sqlite3_finalize(schema) }
      let lookup = """
        SELECT 1 FROM main.sqlite_master
        WHERE type = 'table' AND name = 'thread_realtime_items'
        """
      guard sqlite3_prepare_v2(db, lookup, -1, &schema, nil) == SQLITE_OK else { return [:] }
      let byteQuery = "SELECT thread_id, length(CAST(item_json AS BLOB)) AS bytes FROM main."
      var sources = byteQuery + "thread_items"
      switch sqlite3_step(schema) {
      case SQLITE_ROW:
        sources += " UNION ALL " + byteQuery + "thread_realtime_items"
      case SQLITE_DONE: break
      default: return [:]
      }
      // Count bytes in SQLite. No message text leaves the database engine.
      let sql = """
        SELECT thread_id, SUM(bytes) FROM (\(sources)) GROUP BY thread_id
        """
      guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
      var sizes = [String: Int64]()
      while !Task.isCancelled {
        switch sqlite3_step(statement) {
        case SQLITE_DONE: return sizes
        case SQLITE_ROW:
          guard sqlite3_column_bytes(statement, 0) == 36,
            let raw = sqlite3_column_text(statement, 0),
            let thread = UUID(uuidString: String(cString: raw))
          else { continue }
          // SQLite may group case variants separately. Rollouts use one normalized UUID.
          let id = thread.uuidString.lowercased()
          let bytes = sqlite3_column_int64(statement, 1)
          guard bytes <= Int64.max - sizes[id, default: 0] else { return [:] }
          sizes[id, default: 0] += bytes
        default: return [:]
        }
      }
      return [:]
    }
  }
  private static func isSession(_ file: URL, group: String, root: URL, minimumDays: Int = 15)
    -> Bool
  {
    let base = Catalog.canonical(root) + "/"
    let path = Catalog.canonical(file)
    guard path.hasPrefix(base), let stamp = Stamp(file), !stamp.directory,
      Cutoff(days: minimumDays).includes(stamp),
      regular(file)
    else { return false }
    let relative = String(path.dropFirst(base.count))
    switch group {
    case codex: return matches(relative, #"\.codex/sessions/[0-9]{4}/[0-9]{2}/[0-9]{2}/"# + rollout)
    case archived: return matches(relative, #"\.codex/archived_sessions/"# + rollout)
    case cursor:
      let folder = #"\.cursor/projects/[^/.][^/]*/agent-transcripts/"#
      return matches(relative, folder + uuid + #"\.(txt|jsonl)"#)
        || (matches(relative, folder + uuid + "/" + uuid + #"\.jsonl"#)
          && file.deletingPathExtension().lastPathComponent
            == file.deletingLastPathComponent().lastPathComponent)
    case pi:
      return matches(
        relative,
        #"\.pi/agent/sessions/[^/.][^/]*/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9.-]+Z_"# + uuid
          + #"\.jsonl"#)
    case claude:
      return matches(relative, #"\.claude/projects/[^/.][^/]*/"# + uuid + #"\.jsonl"#)
        && absent(file.deletingPathExtension())
    default: return false
    }
  }

  // Traverse only the documented directory shapes. Transcript bodies are never opened.
  static func candidates(_ root: URL, inventory: Bool = false) -> [(URL, String)] {
    var result = [(URL, String)]()
    // Never list a future timestamp or reveal an older copy of the same Codex thread.
    let scanTime = Cutoff(days: 0)
    var protectedThreads = Set<String>()
    func visit(_ directory: URL, levels: ArraySlice<String>, group: String) {
      guard !Task.isCancelled, Catalog.directory(directory) else { return }
      for child in children(directory) {
        if Task.isCancelled { return }
        if let pattern = levels.first {
          if matches(child.lastPathComponent, pattern) {
            visit(child, levels: levels.dropFirst(), group: group)
          }
        } else if group == worktree {
          guard !child.lastPathComponent.hasPrefix("."), Catalog.directory(child),
            let stamp = Stamp(child), stale(stamp), registration(child, root: root) != nil
          else { continue }
          result.append((child, group))
        } else if isSession(child, group: group, root: root, minimumDays: inventory ? 0 : days) {
          result.append((child, group))
        } else if (group == codex || group == archived),
          let stamp = Stamp(child), !scanTime.includes(stamp),
          matches(child.lastPathComponent, rollout),
          let range = child.lastPathComponent.range(of: uuid, options: .regularExpression)
        {
          protectedThreads.insert(String(child.lastPathComponent[range]).lowercased())
        }
      }
    }
    visit(
      root.appendingPathComponent(".codex/sessions"), levels: ["[0-9]{4}", "[0-9]{2}", "[0-9]{2}"],
      group: codex)
    visit(root.appendingPathComponent(".codex/archived_sessions"), levels: [], group: archived)
    visit(root.appendingPathComponent(".pi/agent/sessions"), levels: [#"[^/.][^/]*"#], group: pi)
    let cursorBase = root.appendingPathComponent(".cursor/projects")
    visit(cursorBase, levels: [#"[^/.][^/]*"#, "agent-transcripts"], group: cursor)
    visit(cursorBase, levels: [#"[^/.][^/]*"#, "agent-transcripts", uuid], group: cursor)
    visit(root.appendingPathComponent(".claude/projects"), levels: [#"[^/.][^/]*"#], group: claude)
    visit(
      root.appendingPathComponent(".codex/worktrees"), levels: [#"[a-zA-Z0-9_-]+"#], group: worktree
    )
    if !protectedThreads.isEmpty {
      result.removeAll { url, group in
        guard group == codex || group == archived,
          let range = url.lastPathComponent.range(of: uuid, options: .regularExpression)
        else { return false }
        return protectedThreads.contains(String(url.lastPathComponent[range]).lowercased())
      }
    }
    return result
  }

  private struct Registration: Equatable {
    let admin: URL, common: URL
  }
  private static func line(_ url: URL) -> String? {
    guard regular(url), let h = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? h.close() }
    guard let data = try? h.read(upToCount: 8193), data.count <= 8192,
      let text = String(data: data, encoding: .utf8)
    else { return nil }
    let trimmed = text.trimmingCharacters(in: .newlines)
    return trimmed.contains("\n") || trimmed.contains("\r") ? nil : trimmed
  }
  private static func registration(_ directory: URL, root: URL) -> Registration? {
    let base = Catalog.canonical(root) + "/"
    let path = Catalog.canonical(directory)
    let pointer = directory.appendingPathComponent(".git")
    guard path.hasPrefix(base),
      matches(String(path.dropFirst(base.count)), #"\.codex/worktrees/[a-zA-Z0-9_-]+/[^/.][^/]*"#),
      Catalog.directory(directory), let ref = line(pointer), ref.hasPrefix("gitdir: /")
    else { return nil }
    let admin = URL(fileURLWithPath: String(ref.dropFirst(8)), isDirectory: true)
    let container = admin.deletingLastPathComponent()
    let common = container.deletingLastPathComponent()
    guard container.lastPathComponent == "worktrees", common.lastPathComponent == ".git",
      Catalog.canonical(common).hasPrefix(base), !Catalog.canonical(common).hasPrefix(path + "/"),
      Catalog.directory(admin), line(admin.appendingPathComponent("commondir")) == "../..",
      let back = line(admin.appendingPathComponent("gitdir")), back.hasPrefix("/"),
      Catalog.canonical(URL(fileURLWithPath: back)) == Catalog.canonical(pointer),
      regular(admin.appendingPathComponent("index")), regular(admin.appendingPathComponent("HEAD")),
      Catalog.directory(common.appendingPathComponent("objects")),
      [
        "locked", "index.lock", "HEAD.lock", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD",
        "rebase-merge", "rebase-apply", "sequencer", "BISECT_LOG",
      ].allSatisfy({ absent(admin.appendingPathComponent($0)) })
    else { return nil }
    return Registration(admin: admin, common: common)
  }

  // Editing a nested file does not update its parent directory's timestamp.
  // Use lstat so links never lead this walk into another repository or volume.
  private static func inactiveTree(_ directory: URL) -> Bool {
    var failed = false
    guard let device = Stamp(directory)?.device,
      let walk = fm.enumerator(
        at: directory, includingPropertiesForKeys: nil, options: [],
        errorHandler: { _, _ in
          failed = true
          return false
        })
    else { return false }
    let cutoff = Cutoff(days: days)
    for case let url as URL in walk {
      var info = stat()
      guard !Task.isCancelled, lstat(url.path, &info) == 0,
        info.st_dev == device, info.st_uid == getuid(),
        [S_IFLNK, S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT),
        cutoff.includes(seconds: info.st_mtimespec.tv_sec, nanos: info.st_mtimespec.tv_nsec)
      else { return false }
      if info.st_mode & S_IFMT == S_IFLNK { walk.skipDescendants() }
    }
    return !failed
  }

  private static func failure(_ reason: String) -> NSError {
    NSError(domain: "Lykos.AI", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
  }

  // Use a detached metadata directory with no repository config, hooks or external clean filters.
  // A dirty index, skipped files, gitlinks, ignored files and untracked files all block removal.
  private static func verifyCheckout(_ path: URL, registration r: Registration) throws {
    let reason = failure(
      "Worktree has changes, ignored files, an unreferenced commit or inaccessible Git data. Keep it and review in Git."
    )
    let headURL = r.admin.appendingPathComponent("HEAD")
    let indexURL = r.admin.appendingPathComponent("index")
    guard let head = line(headURL), let index = Stamp(indexURL), let headStamp = Stamp(headURL),
      stale(index), stale(headStamp),
      absent(r.common.appendingPathComponent("objects/info/alternates"))
    else { throw reason }
    let branchHome = r.common.appendingPathComponent("refs/heads")
    guard Catalog.directory(branchHome) else { throw reason }
    let commit: String
    if head.hasPrefix("ref: refs/heads/") {
      let name = String(head.dropFirst(16))
      guard matches(name, #"[A-Za-z0-9_/-][A-Za-z0-9_./-]*"#), !name.contains(".."),
        !name.hasPrefix("/"),
        let id = line(branchHome.appendingPathComponent(name))
      else { throw reason }
      commit = id
    } else {
      // Detached worktrees may contain otherwise unreachable commits.
      guard children(branchHome).contains(where: { line($0) == head }) else { throw reason }
      commit = head
    }
    guard matches(commit, "[0-9a-f]{40}") else { throw reason }
    try DryRun.requireLive()
    let shadow = fm.temporaryDirectory.appendingPathComponent("Lykos-verify-" + UUID().uuidString)
    try fm.createDirectory(
      at: shadow, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: shadow) }
    try fm.createDirectory(
      at: shadow.appendingPathComponent("refs"), withIntermediateDirectories: false)
    try (commit + "\n").write(
      to: shadow.appendingPathComponent("HEAD"), atomically: false, encoding: .utf8)
    try fm.copyItem(at: indexURL, to: shadow.appendingPathComponent("index"))
    let environment = [
      "PATH": "/usr/bin:/bin", "HOME": shadow.path, "GIT_DIR": shadow.path,
      "GIT_WORK_TREE": path.path,
      "GIT_OBJECT_DIRECTORY": r.common.appendingPathComponent("objects").path,
      "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_OPTIONAL_LOCKS": "0",
      "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_NO_REPLACE_OBJECTS": "1",
    ]
    func inspect(_ args: [String]) throws -> Data {
      let task = Process()
      let out = Pipe()
      task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      task.currentDirectoryURL = path
      task.environment = environment
      task.arguments = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"] + args
      task.standardOutput = out
      task.standardError = out
      try task.run()
      let bytes = out.fileHandleForReading.readDataToEndOfFile()
      task.waitUntilExit()
      guard task.terminationStatus == 0 else { throw reason }
      return bytes
    }
    let files = try inspect(["ls-files", "-v", "--stage", "-z"])
    guard
      files.split(separator: 0).allSatisfy({
        $0.starts(with: "H 100".utf8) || $0.starts(with: "H 120000".utf8)
      }),
      try inspect([
        "status", "--porcelain=v1", "--ignored", "--untracked-files=all",
        "--ignore-submodules=none",
      ]).isEmpty,
      index == Stamp(indexURL), headStamp == Stamp(headURL)
    else { throw reason }
  }

  static func revalidate(_ item: Item, root: URL = home) throws {
    guard manual(item.group) else { return }
    let changed = failure(
      "This item changed, is protected or is no longer inactive. Rescan before trying again.")
    guard !Exclusions.covers(item.id), !item.partial, item.stamp == Stamp(item.url),
      item.group != worktree || stale(item.stamp)
    else { throw changed }
    let savedRegistration = item.group == worktree ? registration(item.url, root: root) : nil
    if item.group == worktree {
      guard savedRegistration != nil, autoreleasepool(invoking: { inactiveTree(item.url) }) else {
        throw changed
      }
    } else if !isSession(item.url, group: item.group, root: root) {
      throw changed
    }
    let probe = Process()
    let output = Pipe()
    probe.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    probe.arguments =
      ["-nP", "-Fp"] + (item.group == worktree ? ["+D", item.id] : ["--", item.id])
    probe.standardOutput = output
    probe.standardError = output
    try probe.run()
    let records = output.fileHandleForReading.readDataToEndOfFile()
    probe.waitUntilExit()
    guard probe.terminationReason == .exit, probe.terminationStatus == 1, records.isEmpty,
      item.stamp == Stamp(item.url), !Exclusions.covers(item.id)
    else {
      throw failure(
        "An open file or incomplete file-use check prevented removal. Close the related tool and try again."
      )
    }
    if let r = savedRegistration {
      guard registration(item.url, root: root) == r else { throw changed }
      try verifyCheckout(item.url, registration: r)
      guard registration(item.url, root: root) == r else { throw changed }
    }
  }
}
