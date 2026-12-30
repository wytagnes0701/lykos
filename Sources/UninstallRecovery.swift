import SwiftUI

enum AppAgent {
  // A matching name alone is not evidence of ownership. Only consider the
  // current user's regular, private plist pointing inside the reviewed bundle.
  static func belongs(_ file: URL, to app: URL, id: String) -> Bool {
    var st = stat()
    guard CleanRules.canonical(file), lstat(file.path, &st) == 0,
      st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, st.st_uid == getuid(),
      st.st_mode & 0o022 == 0, st.st_size < 1_048_576,
      let data = try? Data(contentsOf: file),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      let label = plist["Label"] as? String, LaunchAgent.validLabel(label),
      label == id || label.hasPrefix(id + "."), file.lastPathComponent == label + ".plist",
      let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first,
      program.hasPrefix(app.path + "/Contents/"), URL(fileURLWithPath: program).standardizedFileURL.path == program
    else { return false }
    return true
  }
  static func related(_ app: URL, id: String, root: URL) -> [Item] {
    let folder = root.appendingPathComponent("Library/LaunchAgents")
    guard Catalog.directory(folder) else { return [] }
    return children(folder).compactMap { file in
      guard file.lastPathComponent.hasPrefix(id + "."), belongs(file, to: app, id: id),
        var row = Item(file, "Related data") else { return nil }
      row.relatedLabel = "User startup configuration"
      return row
    }
  }
}

// Persist the entire approved plan before the first move. A crash between a
// Trash rename and its callback cannot lose the identity of the moved object.
struct RemovalJournal {
  struct Entry: Codable {
    let path: String
    let stamp: Stamp
    let parent: Stamp
    let metadata: Stamp?
    var url: URL { URL(fileURLWithPath: path) }
    func matches(_ candidate: URL) -> Bool {
      Stamp(candidate) == stamp && (metadata == nil ||
        Stamp(candidate.appendingPathComponent("Contents/Info.plist")) == metadata)
    }
  }
  let file: URL
  let trash: URL
  static var live: Self {
    let dir = home.appendingPathComponent("Library/Application Support/local.burrow.Cleaner.Next")
    return Self(file: dir.appendingPathComponent("interrupted-uninstall.json"),
                trash: home.appendingPathComponent(".Trash"))
  }
  var pending: Bool { fm.fileExists(atPath: file.path) }
  func begin(_ items: [Item]) throws {
    try DryRun.requireLive()
    let dir = file.deletingLastPathComponent()
    try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard Catalog.directory(dir), !pending else { throw CocoaError(.fileWriteFileExists) }
    let plan = try items.map { row -> Entry in
      guard row.matchesScan, !row.partial, let parent = Stamp(row.url.deletingLastPathComponent()),
        row.group == "Applications" || row.canIncludeRelated else { throw CocoaError(.fileReadUnknown) }
      return Entry(path: row.id, stamp: row.stamp, parent: parent, metadata: row.uninstallMetadata)
    }
    let temp = dir.appendingPathComponent(UUID().uuidString)
    try JSONEncoder().encode(plan).write(to: temp, options: .withoutOverwriting)
    defer { try? fm.removeItem(at: temp) }
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
    let handle = try FileHandle(forWritingTo: temp)
    defer { try? handle.close() }
    try handle.synchronize()
    guard renamex_np(temp.path, file.path, UInt32(RENAME_EXCL)) == 0 else {
      throw CocoaError(.fileWriteFileExists)
    }
  }
  func load() throws -> [Entry] {
    guard Stamp(file)?.directory == false, CleanRules.canonical(file) else { throw CocoaError(.fileReadUnknown) }
    return try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))
  }
  func clear() throws { try DryRun.requireLive(); try fm.removeItem(at: file) }
  func restore(_ reviewed: [Entry]) throws {
    try DryRun.requireLive()
    guard try load() == reviewed, Catalog.directory(trash) else { throw CocoaError(.fileReadUnknown) }
    let contents = try fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
    // Applications precede their associated data. A conflict stops recovery
    // before restoring settings for an unrelated replacement application.
    for entry in reviewed {
      let parent = entry.url.deletingLastPathComponent()
      guard Catalog.directory(parent), let now = Stamp(parent),
        now.device == entry.parent.device, now.inode == entry.parent.inode,
        entry.url.standardizedFileURL.path == entry.path else { throw CocoaError(.fileWriteNoPermission) }
      if entry.matches(entry.url) { continue }
      guard let source = contents.first(where: entry.matches),
        renamex_np(source.path, entry.path, UInt32(RENAME_EXCL)) == 0 else {
        throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey:
          "Cannot safely restore " + entry.path + ". Check Trash and the original location."])
      }
    }
    try clear()
  }
}
extension RemovalJournal.Entry: Equatable {}

struct RecoveryReview: View {
  @ObservedObject private var simulation = DryRun.shared
  let journal: RemovalJournal
  let complete: () -> Void
  @State private var plan = [RemovalJournal.Entry]()
  @State private var detail = ""
  @State private var discard = false
  @State private var restoring = false
  var body: some View {
    VStack(alignment: .leading) {
      Text("Interrupted uninstall").font(.headline)
      Text("Restore missing items from Trash without overwriting existing files. Items still in place are skipped.")
      ScrollView {
        VStack(alignment: .leading) {
          ForEach(plan, id: \.path) { entry in Text(verbatim: entry.path).textSelection(.enabled) }
        }
      }
      if !detail.isEmpty { Text(verbatim: detail).foregroundStyle(.orange) }
      HStack {
        Button("Check Trash") { NSWorkspace.shared.open(journal.trash) }
        Button(DryRun.title("Forget recovery record…")) { if !DryRun.preview("Discard recovery", journal.file.path) { discard = true } }
        Spacer()
        Button(DryRun.title("Restore reviewed items")) {
          if DryRun.preview("Restore", plan.map(\.path).joined(separator: "\n")) { return }
          restoring = true
          let reviewed = plan
          let operation = ActiveOperations.begin()
          Task {
            defer { ActiveOperations.finish(operation) }
            defer { restoring = false }
            do {
              try await Task.detached { try journal.restore(reviewed) }.value
              complete()
            } catch { detail = error.localizedDescription }
          }
        }.disabled(plan.isEmpty)
      }
    }.padding().frame(width: 620, height: 360).disabled(restoring)
      .interactiveDismissDisabled(restoring)
      .onAppear { do { plan = try journal.load() } catch { detail = error.localizedDescription } }
      .alert("Forget this record and leave all files where they are?", isPresented: $discard) {
        Button("Cancel", role: .cancel) {}
        Button("Forget record", role: .destructive) {
          do { try journal.clear(); complete() } catch { detail = error.localizedDescription }
        }
      }
  }
}
