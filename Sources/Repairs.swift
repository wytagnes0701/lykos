import SQLite3
import SwiftUI

enum Repairs {
  static let saved = "Old saved window states"
  static let broken = "Broken background services"
  static func missingTarget(_ url: URL, root: URL = home) -> Bool {
    guard LaunchAgent.read(url, overrides: [:], root: root) != nil,
      let data = try? Data(contentsOf: url),
      let record = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let path = record["Program"] as? String ?? (record["ProgramArguments"] as? [String])?.first,
      path.hasPrefix("/Applications/") || path.hasPrefix(root.path + "/Applications/"),
      path.contains(".app/Contents/"), !path.contains("\0"),
      URL(fileURLWithPath: path).standardizedFileURL.path == path
    else { return false }
    var statbuf = stat()
    return lstat(path, &statbuf) != 0 && errno == ENOENT
  }
  static func oldState(_ url: URL, root: URL = home) -> Bool {
    guard
      url.deletingLastPathComponent().path
        == root.appendingPathComponent("Library/Saved Application State").path,
      url.pathExtension == "savedState", Catalog.directory(url),
      let stamp = Stamp(url), Date().timeIntervalSince1970 - Double(stamp.seconds) > 90 * 86400,
      let content = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil),
      !content.isEmpty
    else { return false }
    return content.allSatisfy { file in
      guard let stamp = Stamp(file), !stamp.directory else { return false }
      return Date().timeIntervalSince1970 - Double(stamp.seconds) > 90 * 86400
    }
  }
  enum Review: String, Identifiable, CaseIterable {
    case services = "Remove broken background services"
    case windows = "Clear old saved window states"
    case preferences = "Repair corrupted preference files"
    var id: String { rawValue }
    var caution: String {
      switch self {
      case .services:
        return
          "Check each path. An app on a disconnected drive may only be temporarily unavailable."
      case .windows:
        return
          "Only saved states older than 90 days are listed. Moving one to Trash can discard window restoration data."
      case .preferences:
        return
          "Review each malformed preference file. Moving it to Trash can reset the app’s settings."
      }
    }
  }
  // Optional folders can be absent. A denied or redirected folder is not an empty scan.
  static func entries(_ folder: URL) throws -> [URL] {
    var info = stat()
    if lstat(folder.path, &info) != 0 {
      if errno == ENOENT { return [] }
      throw CocoaError(.fileReadNoPermission)
    }
    guard Catalog.directory(folder) else { throw CocoaError(.fileReadNoPermission) }
    return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
  }
  static func candidates(_ review: Review, root: URL = home) throws -> [Item] {
    let items: [Item]
    switch review {
    case .services:
      items = try entries(root.appendingPathComponent("Library/LaunchAgents")).filter {
        missingTarget($0, root: root)
      }.compactMap { Item($0, broken) }
    case .windows:
      items = try entries(root.appendingPathComponent("Library/Saved Application State")).filter {
        oldState($0, root: root)
      }.compactMap { Item($0, saved) }
    case .preferences:
      items = try entries(root.appendingPathComponent("Library/Preferences")).filter {
        malformed($0, root: root)
      }.compactMap { Item($0, corrupt) }
    }
    return items.filter { !$0.partial && !Exclusions.covers($0.id) }
  }
  static func auditLinks(root: URL = home) -> (Bool, String) {
    let broken: [URL]
    do { broken = try CommandLink.scan(root: root).map(\.url) }
    catch { return (false, error.localizedDescription) }
    return (
      broken.isEmpty,
      broken.isEmpty
        ? "No broken user command links found." : broken.map(\.path).joined(separator: "\n")
    )
  }
  static func compact(_ url: URL) -> (Bool, String) {
    guard !DryRun.active else { return (false, DryRun.banner) }
    let failure = (false, "Skipped an unavailable, linked, busy or invalid database.")
    guard let stamp = Stamp(url), !stamp.directory, url.resolvingSymlinksInPath().path == url.path,
      !Exclusions.covers(url.path), let attrs = try? fm.attributesOfItem(atPath: url.path),
      attrs[.ownerAccountID] as? UInt32 == getuid(), attrs[.referenceCount] as? Int == 1,
      let bytes = attrs[.size] as? Int64,
      let free = try? fm.attributesOfFileSystem(forPath: url.path)[.systemFreeSize] as? Int64,
      free / 3 > bytes
    else { return failure }
    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    check.arguments = ["-nP", "-Fp", "--", url.path]
    let pipe = Pipe()
    check.standardOutput = pipe
    check.standardError = pipe
    do { try check.run() } catch { return failure }
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    check.waitUntilExit()
    guard output.isEmpty, check.terminationStatus == 1, Stamp(url) == stamp else { return failure }
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard
      sqlite3_open_v2(
        url.path.hasPrefix("/var/") ? "/private" + url.path : url.path, &db,
        SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK
    else { return failure }
    func execute(_ sql: String) -> Bool { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK }
    func scalar(_ sql: String) -> String? {
      var stmt: OpaquePointer?
      defer { sqlite3_finalize(stmt) }
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
        sqlite3_step(stmt) == SQLITE_ROW,
        let result = sqlite3_column_text(stmt, 0)
      else { return nil }
      return String(cString: result)
    }
    guard
      execute("PRAGMA trusted_schema=OFF; PRAGMA locking_mode=EXCLUSIVE; BEGIN EXCLUSIVE; COMMIT;"),
      scalar("PRAGMA quick_check") == "ok", Stamp(url) == stamp
    else { return failure }
    guard let count = Int(scalar("PRAGMA freelist_count") ?? ""), count > 0 else {
      return (true, "No unused pages.")
    }
    // VACUUM may renumber implicit row IDs. Preserve tables that rely on them.
    guard
      scalar(
        """
        SELECT count(*) FROM pragma_table_list t
        WHERE t.schema='main' AND t.type='table' AND t.name NOT LIKE 'sqlite_%' AND t.wr=0
        AND NOT EXISTS (SELECT 1 FROM pragma_table_info(t.name) c WHERE c.pk=1 AND upper(c.type)='INTEGER'
          AND (SELECT count(*) FROM pragma_table_info(t.name) WHERE pk>0)=1
          AND NOT EXISTS (SELECT 1 FROM pragma_index_list(t.name) WHERE origin='pk'))
        """) == "0"
    else { return (false, "Skipped to preserve implicit row identifiers.") }
    guard execute("VACUUM"), scalar("PRAGMA quick_check") == "ok" else {
      return (false, "Could not confirm database compaction.")
    }
    return (true, "Compacted and verified. Previously unused pages: \(count).")
  }
  static func messagesAndMail(
    root: URL = home,
    isRunning: () -> Bool = {
      ["com.apple.mail", "com.apple.MobileSMS"].contains {
        !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
      }
    },
    list: (URL) throws -> [URL] = entries,
    process: (URL) -> (Bool, String) = compact
  ) -> (Bool, String) {
    let busy = localized("Quit both apps first. Busy databases are skipped.")
    guard !isRunning() else { return (false, busy) }
    let library = root.appendingPathComponent("Library")
    let versions: [URL]
    do { versions = try list(library.appendingPathComponent("Mail")) }
    catch { return (false, error.localizedDescription) }
    var files = [library.appendingPathComponent("Messages/chat.db")]
    files += versions.filter {
      $0.lastPathComponent.range(of: "^V[0-9]+$", options: .regularExpression) != nil
    }.map { $0.appendingPathComponent("MailData/Envelope Index") }
    var lines = [String]()
    var success = true
    for file in files {
      guard !isRunning() else { return (false, (lines + [busy]).joined(separator: "\n")) }
      let result = process(file)
      success = success && result.0
      lines.append(file.lastPathComponent + " — " + result.1)
    }
    return (success, lines.joined(separator: "\n"))
  }
}
struct RepairReview: View {
  @ObservedObject private var simulation = DryRun.shared
  let review: Repairs.Review
  @StateObject private var store = Store()
  @Environment(\.dismiss) var dismiss
  @State var confirm = false
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(localized(review.rawValue)).font(.title3.bold())
        Spacer()
        Button(localized("Done")) { dismiss() }.keyboardShortcut(.cancelAction)
      }
      Text(localized(review.caution)).foregroundStyle(.secondary)
      if store.busy {
        ProgressView()
      } else if store.rows.isEmpty && store.message.isEmpty {
        Text(localized("No matching items found."))
      }
      ScrollView {
        ForEach(store.rows) { item in
          HStack {
            Check(item: item, store: store)
            VStack(alignment: .leading) {
              Text(localized(item.group)).font(.caption).foregroundStyle(.secondary)
              Button(item.id) { reveal(item) }.buttonStyle(.plain).lineLimit(1).truncationMode(
                .middle)
            }
            Spacer()
            Text(item.amount)
          }.padding(.vertical, 6)
        }
      }
      HStack {
        Text(store.message).lineLimit(3)
        Spacer()
        Button(DryRun.title(localized("Review selected…"))) { if !store.previewRemoval() { confirm = true } }.disabled(store.selection.isEmpty)
      }
    }.padding(24).frame(width: 700, height: 470)
      .task {
        store.busy = true
        let scope = review
        do { store.rows = try await Task.detached { try Repairs.candidates(scope) }.value }
        catch { store.message = error.localizedDescription }
        store.busy = false
      }
      .sheet(isPresented: $confirm) { Confirmation(store: store, visible: $confirm) }
  }
}

struct DatabaseReview: View {
  @ObservedObject private var simulation = DryRun.shared
  @Environment(\.dismiss) var dismiss
  @State var files = [URL]()
  @State var messages = [URL: String]()
  @State var pending: URL?
  @State var running = false
  static func databases(root: URL = home) -> [URL] {
    var files = [
      "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
      ".local/share/opencode/opencode.db",
    ].map { root.appendingPathComponent($0) }
    let codex = root.appendingPathComponent(".codex")
    if Catalog.directory(codex) {
      files += children(codex).filter {
        $0.lastPathComponent.range(
          of: #"^(state|logs)_[0-9]+\.sqlite\z"#, options: .regularExpression) != nil
      }
    }
    return files.filter {
      Stamp($0)?.directory == false && !Exclusions.covers($0.path)
        && Catalog.canonical($0.resolvingSymlinksInPath()) == Catalog.canonical($0)
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Database maintenance").font(.title2.bold())
        Spacer()
        Button(localized("Done")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(running)
      }
      Text(
        "Quit the related tool first. Compaction rebuilds an idle SQLite database to reclaim unused pages. Open, incompatible or excluded databases are skipped."
      ).foregroundStyle(.secondary)
      if files.isEmpty { Text("No supported databases found.") }
      ScrollView {
        ForEach(files, id: \.self) { url in
          HStack {
            VStack(alignment: .leading) {
              Text(url.lastPathComponent).bold()
              Text(url.path).font(.caption).lineLimit(1).truncationMode(.middle)
              if let status = messages[url] { Text(status).foregroundStyle(.secondary) }
            }
            Spacer()
            Button(DryRun.title("Compact…")) { if !DryRun.preview("Compact database", url.path) { pending = url } }.disabled(running)
          }.padding(.vertical, 6)
        }
      }
    }.padding(24).frame(width: 620, height: 390).interactiveDismissDisabled(running)
      .onAppear { files = Self.databases() }
      .alert(
        "Compact this database?",
        isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
        presenting: pending
      ) { url in
        Button(localized("Cancel"), role: .cancel) {}
        Button(DryRun.title("Compact")) {
          if DryRun.preview("Compact database", url.path) { return }
          let operation = ActiveOperations.begin()
          running = true
          messages[url] = "Checking…"
          Task {
            defer { ActiveOperations.finish(operation) }
            let result = await Task.detached { Repairs.compact(url) }.value
            messages[url] = result.1
            running = false
          }
        }
      } message: { url in
        Text(url.path)
      }
  }
}
