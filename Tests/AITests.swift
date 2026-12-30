import Foundation
import SQLite3

enum AITests {
  static func run() throws {
    precondition(AIReviewGroup.ageTitle(0) == "Don't list")
    for group in AIReviewGroup.allCases where group.personal {
      let tree = group == .worktrees
      precondition(group.ageSummary([]) == (tree ? "No worktrees" : "No chats"))
      precondition(group.countTitle(1) == (tree ? "1 worktree" : "1 chat"))
      precondition(group.countTitle(2) == (tree ? "2 worktrees" : "2 chats"))
      for days in group.ages {
        precondition(AIReviewGroup.ageTitle(days) == "Older than \(days) days")
        precondition(group.emptyAgeDescription(days).contains("\(days) days"))
      }
    }
    for (language, _) in Language.choices.dropFirst() {
      let path = ".build/translations/" + language + ".lproj/Localizable.strings"
      let data = try Data(contentsOf: URL(fileURLWithPath: path))
      let labels = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: String]
      let keys = [
        "Don't list", "Older than {value} days", "{value} age", "No chats", "No worktrees",
        "1 chat", "1 worktree", "{value} chats", "{value} worktrees",
        "No chats last updated more than {value} days ago", "No worktrees older than {value} days",
      ] + AIReviewGroup.allCases.filter(\.personal).map(\.rawValue)
      for key in keys {
        precondition(labels[key]?.isEmpty == false, language + " missing " + key)
      }
    }
    print("PASS — AI age picker labels, counts and empty results")
    let root = fm.temporaryDirectory.appendingPathComponent("Lykos-AI-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let old = Date(timeIntervalSinceNow: -100 * 86400)
    func age(_ url: URL) throws {
      try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
    }
    @discardableResult func write(_ path: String, text: String = "fixture", stale: Bool = true)
      throws -> URL
    {
      let url = root.appendingPathComponent(path)
      try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: url)
      if stale { try age(url) }
      return url
    }
    func refused(_ item: Item) -> Bool {
      do {
        try AIScan.revalidate(item, root: root)
        return false
      } catch { return true }
    }
    let uuid = "11111111-aaaa-bbbb-cccc-111111111111"
    let name = "rollout-2026-01-11T02-30-00-" + uuid + ".jsonl"
    let session = try write(".codex/sessions/2026/01/11/" + name)
    let archive = try write(".codex/archived_sessions/" + name)
    let claude = try write(".claude/projects/-example/" + uuid + ".jsonl")
    try write(".codex/sessions/2026/01/12/" + name, stale: false)
    try write(".codex/sessions/2026/01/11/notes.jsonl")
    try write(".claude/projects/-example/agent-" + uuid + ".jsonl")
    try write(".claude/projects/-other/" + uuid + ".jsonl")
    try write(".claude/projects/-other/" + uuid + "/subagents/item")
    try fm.createSymbolicLink(
      at: root.appendingPathComponent(".codex/sessions/2025"),
      withDestinationURL: root.appendingPathComponent(".codex/sessions/2026"))
    try fm.createSymbolicLink(
      at: root.appendingPathComponent(".claude/projects/-example/" + UUID().uuidString + ".jsonl"),
      withDestinationURL: claude)
    let pi = try write(".pi/agent/sessions/--example--/2026-02-01T03-21-59.111Z_" + uuid + ".jsonl")
    let cursor = try write(
      ".cursor/projects/example/agent-transcripts/" + uuid + "/" + uuid + ".jsonl")
    try write(".cursor/projects/example/agent-transcripts/notes.txt")
    do {
      let files = [(session, AIScan.codex), (archive, AIScan.archived), (cursor, AIScan.cursor),
        (claude, AIScan.claude), (pi, AIScan.pi)]
      let instant = Date(timeIntervalSince1970: 1_750_000_000.5)
      for (url, provider) in files {
        try fm.setAttributes([.modificationDate: instant], ofItemAtPath: url.path)
        var item = Item(url, provider, reportedBytes: 4096)!
        let group = AIReviewGroup.classify(item)
        precondition(item.stamp.nanos == 500_000_000 && group.personal)
        for days in group.ages {
          let threshold = instant.addingTimeInterval(Double(days * 86400))
          precondition(group.listed([item], age: days, now: threshold.addingTimeInterval(-0.25)).isEmpty)
          precondition(group.listed([item], age: days, now: threshold).isEmpty)
          precondition(group.listed([item], age: days, now: threshold.addingTimeInterval(0.25)).count == 1)
        }
        if provider == AIScan.claude || provider == AIScan.pi {
          item.chatStorage = AIScan.chatStorage(item, index: [item.id: 999])
          precondition(AIReviewGroup.inventoryBytes([item]) == 7 && item.bytes == 4096)
          precondition(CleanupSelection.bulk([item], running: []).isEmpty)
        }
        try age(url)
      }
      let boundary = AIScan.Cutoff(days: 30, now: instant)
      precondition(boundary.includes(seconds: boundary.seconds, nanos: 499_999_999))
      precondition(!boundary.includes(seconds: boundary.seconds, nanos: 500_000_000))
      precondition(!boundary.includes(seconds: boundary.seconds, nanos: 500_000_001))
      let future = Date(timeIntervalSinceNow: 86400)
      try fm.setAttributes([.modificationDate: future], ofItemAtPath: archive.path)
      let grouped = AIScan.candidates(root, inventory: true).compactMap { Item($0.0, $0.1) }
        .filter { AIReviewGroup.classify($0) == .codex }
      precondition(grouped.isEmpty)
      precondition(AIReviewGroup.codex.listed(grouped, age: 15).isEmpty)
      precondition(refused(Item(archive, AIScan.archived)!))
      try age(archive)
      print("PASS — strict AI retention boundaries, future archive protection and Claude Code/Pi preview sizes")
    }
    try AIScan.revalidate(Item(pi, AIScan.pi)!, root: root)
    try AIScan.revalidate(Item(cursor, AIScan.cursor)!, root: root)
    var transcript = Item(cursor, AIScan.cursor, reportedBytes: 4096)!
    transcript.chatStorage = AIScan.chatStorage(transcript, index: [transcript.id: 9000])
    precondition(AIReviewGroup.inventoryBytes([transcript]) == 7)
    precondition(AIReviewGroup.size([transcript], filesOnly: true) == cleanSize(4096))
    do {
      let nested = ".cursor/projects/example/agent-transcripts/" + uuid + "/subagents/"
      let child = try write(nested + UUID().uuidString + ".jsonl", text: "test")
      try write(nested + "notes.jsonl")
      try fm.createSymbolicLink(
        at: child.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".jsonl"),
        withDestinationURL: child)
      transcript.chatStorage = AIScan.chatStorage(transcript, index: [:])
      precondition(AIReviewGroup.inventoryBytes([transcript]) == 11)
      precondition(AIReviewGroup.size([transcript], filesOnly: true) == cleanSize(4096))
      precondition(!AIScan.candidates(root, inventory: true).contains { $0.0 == child })
      print("PASS — nested Cursor transcript lengths, ignored links and parent-only cleanup")
    }
    print(
      "PASS — Cursor previews use transcript length while Trash estimates use allocated storage")
    let candidates = Catalog.codex(root)
    precondition(candidates.count == 5)
    let items = candidates.compactMap { Item($0.0, $0.1) }
    precondition(items.count == 5 && items.allSatisfy { $0.category == "Sessions" })
    precondition(
      CleanupSelection.recommended(items, running: []).isEmpty
        && CleanupSelection.bulk(items, running: []).isEmpty)
    let compressed = try write(".codex/sessions/2026/01/13/" + name + ".zst")
    let zippedArchive = try write(".codex/archived_sessions/" + name + ".zst")
    try write(".codex/archived_sessions/" + name + ".zst.tmp")
    let recent = try write(".codex/sessions/2026/01/14/" + name, stale: false)
    let linked = try write(
      ".codex/sessions/2026/01/11/rollout-2026-01-11T03-00-00-" + uuid + "_" + UUID().uuidString
        + ".jsonl.zst")
    try write(".codex/sessions/2026/01/11/rollout-2026-01-11T03-00-00-" + uuid + "_bad.jsonl")
    let inventory = AIScan.candidates(root, inventory: true).compactMap { Item($0.0, $0.1) }
    let chats = inventory.filter { AIReviewGroup.classify($0) == .codex }
    precondition(
      chats.count == 7
        && chats.contains { Catalog.canonical($0.url) == Catalog.canonical(compressed) },
      "Expected seven transcript files. Got \(chats.count).")
    precondition(AIReviewGroup.codex.listed(chats, age: 0).isEmpty)
    precondition(AIReviewGroup.codex.count(chats) == 1)
    precondition(AIReviewGroup.codex.listed(chats, age: 30).isEmpty)
    let older = [Item(session, AIScan.codex)!, Item(linked, AIScan.codex)!]
    precondition(AIReviewGroup.codex.listed(older, age: 30).count == 2)
    precondition(AIReviewGroup.codex.count(older) == 1)
    do {
      let file = root.appendingPathComponent(".codex/state_5.sqlite")
      let other = UUID().uuidString
      let third = UUID().uuidString
      let ids = Set(older.map(AIScan.threadID) + [other, third])
      precondition(AIScan.projectSummary(root, threads: ids).isEmpty)
      var db: OpaquePointer?
      precondition(sqlite3_open(file.path, &db) == SQLITE_OK)
      let sql = """
        CREATE TABLE threads(id TEXT PRIMARY KEY, cwd TEXT);
        INSERT INTO threads VALUES ('\(uuid)', '/test/Alpha'), ('\(other)', '/test/Zebra'),
          ('\(third)', '/test/Zebra'), ('\(UUID().uuidString)', '/test/Ignore');
        """
      precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
      precondition(sqlite3_close(db) == SQLITE_OK)
      let before = Stamp(file)
      precondition(AIScan.projectSummary(root, threads: []).isEmpty)
      precondition(AIScan.projectSummary(root, threads: ids) == ", mostly from Zebra and Alpha")
      precondition(
        AIScan.projectSummary(root, threads: [uuid, other]) == ", mostly from Alpha and Zebra")
      precondition(Stamp(file) == before)
      let moved = root.appendingPathComponent("state-copy")
      try fm.moveItem(at: file, to: moved)
      try fm.createSymbolicLink(at: file, withDestinationURL: moved)
      precondition(AIScan.projectSummary(root, threads: ids).isEmpty)
      print("PASS — age-filtered Codex project summaries, ties, missing and linked databases")
    }
    do {
      let file = root.appendingPathComponent(".codex/thread_history_1.sqlite")
      precondition(AIScan.historySizes(root).isEmpty)
      var db: OpaquePointer?
      precondition(sqlite3_open(file.path, &db) == SQLITE_OK)
      let sql = """
        CREATE TABLE thread_items(thread_id TEXT, item_json TEXT);
        INSERT INTO thread_items VALUES
          ('\(uuid)', 'a'), ('\(uuid)', 'bc'), ('\(uuid.uppercased())', '界'), ('unrelated', 'ignored');
        """
      precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
      let update = "PRAGMA journal_mode=DELETE; BEGIN IMMEDIATE; UPDATE thread_items SET item_json='pending';"
      precondition(sqlite3_exec(db, update, nil, nil, nil) == SQLITE_OK)
      precondition(sqlite3_db_cacheflush(db) == SQLITE_OK)
      precondition(AIScan.historySizes(root).isEmpty)
      precondition(sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
      precondition(sqlite3_close(db) == SQLITE_OK)
      let before = Stamp(file)
      let index = AIScan.historySizes(root)
      precondition(index == [uuid: 6] && Stamp(file) == before)
      var files = older
      for i in files.indices { files[i].chatStorage = AIScan.chatStorage(files[i], index: index) }
      precondition(AIReviewGroup.inventoryBytes(files) == 20)
      precondition(AIReviewGroup.codex.entries(files).first?.bytes == 20)
      precondition(AIReviewGroup.size(files, filesOnly: true) == AIReviewGroup.size(older))
      precondition(sqlite3_open(file.path, &db) == SQLITE_OK)
      let realtime = """
        CREATE TABLE thread_realtime_items(thread_id TEXT, item_json TEXT);
        INSERT INTO thread_realtime_items VALUES ('\(uuid)', 'bc'), ('\(uuid.uppercased())', '界');
        """
      precondition(sqlite3_exec(db, realtime, nil, nil, nil) == SQLITE_OK)
      precondition(sqlite3_close(db) == SQLITE_OK)
      let combined = AIScan.historySizes(root)
      precondition(combined == [uuid: 11])
      for i in files.indices { files[i].chatStorage = AIScan.chatStorage(files[i], index: combined) }
      precondition(AIReviewGroup.inventoryBytes(files) == 25)
      precondition(AIReviewGroup.size(files, filesOnly: true) == AIReviewGroup.size(older))
      print("PASS — additive realtime history changes preview bytes only")
      let moved = root.appendingPathComponent("history-copy")
      try fm.moveItem(at: file, to: moved)
      try fm.createSymbolicLink(at: file, withDestinationURL: moved)
      precondition(AIScan.historySizes(root).isEmpty)
      print("PASS — read-only Codex history byte counts, duplicate files and separate Trash totals")
    }
    let entries = AIReviewGroup.codex.entries(older)
    precondition(entries.count == 1 && entries[0].files.count == 2)
    var selection: Set<String> = [cursor.path]
    let paths = Set(older.map(\.id))
    AIReviewGroup.codex.toggleSelection(older, eligible: [older[0].id], selection: &selection)
    precondition(selection == [cursor.path])
    AIReviewGroup.codex.toggleSelection(older, eligible: paths, selection: &selection)
    precondition(selection == paths.union([cursor.path]))
    AIReviewGroup.codex.toggleSelection(older, eligible: paths, selection: &selection)
    precondition(selection == [cursor.path])
    print("PASS — grouped chat selection respects unavailable files and other sources")
    var reviewState = ReviewState()
    precondition(reviewState.groups == [.caches] && !reviewState.runtimeOpen)
    precondition(reviewState.ages.isEmpty)
    print("PASS — the AI cache summary starts open with personal groups and runtime files closed")
    reviewState.applyAge(30, to: .codex, rows: older, selection: &selection)
    precondition(reviewState.groups == [.caches, .codex] && selection == [cursor.path])
    selection.formUnion(paths)
    reviewState.applyAge(120, to: .codex, rows: older, selection: &selection)
    precondition(reviewState.groups == [.caches] && selection == [cursor.path])
    reviewState.applyAge(30, to: .codex, rows: older, selection: &selection)
    reviewState.applyAge(0, to: .codex, rows: older, selection: &selection)
    precondition(reviewState.ages[.codex] == nil && reviewState.groups == [.caches])
    print("PASS — choosing an AI age reveals matches without selecting them and hides empty groups")
    precondition(AIReviewGroup.codex.listed(chats, age: 120).isEmpty)
    precondition(AIReviewGroup.worktrees.listed(chats, age: 15).isEmpty)
    precondition(CleanupSelection.recommended(inventory, running: []).isEmpty)
    precondition(CleanupSelection.bulk(inventory, running: []).isEmpty)
    precondition(refused(Item(recent, AIScan.codex)!))
    try AIScan.revalidate(Item(zippedArchive, AIScan.archived)!, root: root)
    var locked = Item(compressed, CleanRules.gradle)!
    locked.gradleLocked = true
    precondition(!CleanupSelection.eligible(locked, running: []))
    print(
      "PASS — compressed chat metadata, opt-in source filters, recent chat refusal and Gradle locks"
    )
    let original = Item(session, AIScan.codex)!
    precondition(!CleanupSelection.eligible(original, running: ["com.openai.codex"]))
    try AIScan.revalidate(original, root: root)
    let handle = try FileHandle(forReadingFrom: archive)
    let openFile = Item(archive, AIScan.archived)!
    precondition(refused(openFile))
    try handle.close()
    try AIScan.revalidate(openFile, root: root)
    try write(".codex/sessions/2026/01/11/" + name, text: "updated", stale: false)
    precondition(refused(original))
    let invalid = try write("other/" + name)
    precondition(refused(Item(invalid, AIScan.archived)!))
    let saved = Item(claude, AIScan.claude)!
    try write(".claude/projects/-example/" + uuid + "/subagents/item")
    precondition(refused(saved))
    print(
      "PASS — stale transcript recognition, sidecars, open files, invalid paths, age and bulk protection"
    )

    func git(_ args: [String]) throws {
      let task = Process()
      task.environment = [
        "HOME": root.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": "/dev/null",
      ]
      task.standardOutput = FileHandle.nullDevice
      task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      task.arguments =
        [
          "-C", root.path, "-c", "core.hooksPath=/dev/null", "-c", "user.name=Lykos Fixture", "-c",
          "user.email=fixture@example.invalid",
        ] + args
      try task.run()
      task.waitUntilExit()
      precondition(task.terminationStatus == 0)
    }
    let dir = ".codex/worktrees/1234/demo"
    let checkout = root.appendingPathComponent(dir)
    try git(["init", "--quiet", "--initial-branch=main"])
    try write("file.txt")
    try write("nested/deep.txt")
    try write(".gitignore", text: "*.tmp\n")
    try git(["add", "file.txt", "nested/deep.txt", ".gitignore"])
    try git(["commit", "--quiet", "-m", "fixture"])
    try git(["worktree", "add", "--quiet", "--detach", dir, "HEAD"])
    let admin = root.appendingPathComponent(".git/worktrees/demo")
    try age(checkout)
    for entry in [".git", ".gitignore", "file.txt", "nested", "nested/deep.txt"] {
      try age(checkout.appendingPathComponent(entry))
    }
    try age(admin.appendingPathComponent("index"))
    try age(admin.appendingPathComponent("HEAD"))
    let matches = Catalog.codex(root).filter { $0.1 == AIScan.worktree }
    precondition(matches.count == 1)
    let clean = Item(checkout, AIScan.worktree)!
    precondition(CleanupSelection.bulk([clean], running: []).isEmpty)
    try AIScan.revalidate(clean, root: root)
    try write(dir + "/nested/deep.txt", stale: false)
    precondition(refused(clean))
    try age(checkout.appendingPathComponent("nested/deep.txt"))
    try AIScan.revalidate(clean, root: root)
    try write(dir + "/file.txt", text: "unsaved work")
    precondition(refused(clean))
    try write(dir + "/file.txt")
    try write(dir + "/cache.tmp")
    try age(checkout)
    precondition(refused(Item(checkout, AIScan.worktree)!))
    try write(".git/worktrees/demo/locked")
    precondition(!Catalog.codex(root).contains { $0.1 == AIScan.worktree })
    precondition(refused(Item(checkout, AIScan.worktree)!))
    print("PASS — registered worktree, local edits, ignored files and Git locks")
  }
}
