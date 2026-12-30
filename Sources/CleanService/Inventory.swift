import Foundation

struct CleanEntry: Equatable {
  let path: String
  let device: Int32
  let inode: UInt64
  let seconds, nanos: Int
  let directory: Bool
  let size: Int64

  init?(_ path: String, _ s: stat) {
    let kind = s.st_mode & S_IFMT
    guard s.st_uid == 0, s.st_flags & UInt32(SF_DATALESS) == 0,
      kind == S_IFDIR || (kind == S_IFREG && s.st_nlink == 1),
      !path.utf8.contains(0), path.utf8.count < MAXPATHLEN
    else { return nil }
    self.path = path
    device = s.st_dev
    inode = s.st_ino
    seconds = s.st_mtimespec.tv_sec
    nanos = s.st_mtimespec.tv_nsec
    directory = kind == S_IFDIR
    size = directory ? 0 : s.st_size
  }

  var ticket: CleanTicket {
    CleanTicket(token: UUID(), path: path, device: device, inode: inode, seconds: seconds,
      nanos: nanos, bytes: size)
  }

  // Reopen the physical parent and compare the reviewed leaf immediately before unlink.
  func remove() -> Bool {
    let url = URL(fileURLWithPath: path, isDirectory: directory)
    let parent = url.deletingLastPathComponent().path
    let fd = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var st = stat()
    var actual = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    let name = url.lastPathComponent
    guard fcntl(fd, F_GETPATH, &actual) == 0, String(cString: actual).utf8.elementsEqual(parent.utf8),
      fstat(fd, &st) == 0, st.st_uid == 0, st.st_mode & 0o022 == 0,
      fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
      let live = CleanEntry(path, st), live.device == device, live.inode == inode,
      directory ? live.directory : live == self
    else { return false }
    return unlinkat(fd, name, directory ? AT_REMOVEDIR : 0) == 0
  }
}

struct CleanRecord {
  let ticket: CleanTicket
  let entries: [CleanEntry]

  static func children(_ path: String) -> [String]? {
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    guard let handle = fdopendir(fd) else { close(fd); return nil }
    defer { closedir(handle) }
    var names = [String]()
    while true {
      errno = 0
      guard let entry = readdir(handle) else { return errno == 0 ? names.sorted() : nil }
      let name = withUnsafePointer(to: &entry.pointee.d_name) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(validatingUTF8: $0) }
      }
      guard let name, names.count < 100_000 else { return nil }
      if name != "." && name != ".." { names.append(path + "/" + name) }
    }
  }

  static func updatesIdle() -> Bool {
    let prefs = URL(fileURLWithPath: "/Library/Preferences/com.apple.SoftwareUpdate.plist")
    guard let data = try? Data(contentsOf: prefs),
      let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      let pending = dict["RecommendedUpdates"] as? [Any], pending.isEmpty
    else { return false }
    return SystemClean.noProcesses("Install macOS|startosinstall|osinstallersetupd|installassistant|updatebrainservice", arguments: true)
  }

  // All descendants must be accounted for. Refuse links, writable directories,
  // unreadable entries, foreign volumes and oversized or fresh staging trees.
  static func installer() -> CleanRecord? {
    let root = CleanTicket.installer
    var s = stat()
    guard lstat(root, &s) == 0, let base = CleanEntry(root, s), base.directory, updatesIdle()
    else { return nil }
    let cutoff = Int(Date().timeIntervalSince1970) - 14 * 86400
    var entries = [CleanEntry]()
    var pending = [root]
    var bytes: Int64 = 0
    while let path = pending.popLast() {
      guard entries.count <= 8192, lstat(path, &s) == 0, let entry = CleanEntry(path, s),
        entry.device == base.device, entry.seconds < cutoff, s.st_mode & 0o022 == 0,
        entry.size >= 0, entry.size <= Int64.max - bytes
      else { return nil }
      bytes += entry.size
      entries.append(entry)
      if entry.directory {
        guard let names = children(path), entries.count + pending.count + names.count <= 8193
        else { return nil }
        pending += names
      }
    }
    guard bytes > 0, lstat(root, &s) == 0, CleanEntry(root, s) == base else { return nil }
    return CleanRecord(ticket: CleanTicket(token: UUID(), path: root, device: base.device,
      inode: base.inode, seconds: base.seconds, nanos: base.nanos, bytes: bytes),
      entries: entries.reversed())
  }

  static func inventory() -> [CleanRecord] {
    var records = [CleanRecord]()
    if let data = installer() { records.append(data) }
    var roots = [SystemClean.library.rawValue, SystemClean.icons.rawValue]
    if SystemClean.noProcesses("Simulator|launchd_sim") { roots.append(SystemClean.simulator.rawValue) }
    for prefix in children(SystemClean.wallpaper.rawValue) ?? [] where prefix.split(separator: "/").last?.count == 2 {
      for account in children(prefix) ?? [] {
        let path = account + "/T/com.apple.idleassetsd"
        if SystemClean.wallpaperRoot(path) { roots.append(path) }
      }
    }
    var visited = 0
    for root in roots {
      let depth = root == SystemClean.simulator.rawValue ? 8 : SystemClean.wallpaperRoot(root) ? 3 : 5
      var s = stat()
      guard lstat(root, &s) == 0, s.st_mode & S_IFMT == S_IFDIR else { continue }
      let device = s.st_dev
      var pending = [(root, 1)]
      while let (parent, level) = pending.popLast() {
        guard let names = children(parent) else { continue }
        for path in names {
          visited += 1
          if visited > 200_000 || records.count >= 8192 { return records }
          guard path != SystemClean.icons.rawValue, !SystemClean.protected(path),
            lstat(path, &s) == 0, s.st_dev == device, let entry = CleanEntry(path, s)
          else { continue }
          if entry.directory {
            if level < depth { pending.append((path, level + 1)) }
          } else {
            let ticket = entry.ticket
            guard ticket.allowed, lstat(parent, &s) == 0, s.st_uid == 0, s.st_mode & 0o022 == 0 else { continue }
            records.append(CleanRecord(ticket: ticket, entries: [entry]))
          }
        }
      }
    }
    return records
  }

  func remove(active: () -> Bool) -> Bool {
    guard ticket.allowed, active() else { return false }
    if ticket.path == CleanTicket.installer {
      guard Self.installer()?.entries == entries, Self.updatesIdle() else { return false }
    } else {
      guard entries.count == 1, entries[0].path == ticket.path, !entries[0].directory else { return false }
      if ticket.path.hasPrefix(SystemClean.simulator.rawValue + "/"),
        !SystemClean.noProcesses("Simulator|launchd_sim") { return false }
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    process.arguments = ["-nP", "-Fp", ticket.path == CleanTicket.installer ? "+D" : "--", ticket.path]
    process.standardOutput = FileHandle.nullDevice
    let errors = Pipe()
    process.standardError = errors
    do { try process.run() } catch { return false }
    let warnings = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard warnings.isEmpty, process.terminationReason == .exit, process.terminationStatus == 1 else { return false }
    return entries.allSatisfy { active() && $0.remove() }
  }
}

struct CleanCatalog {
  private var owner: uid_t?
  private var expires = ContinuousClock.now
  private var records = [UUID: CleanRecord]()
  mutating func replace(_ scan: [CleanRecord], uid: uid_t, now: ContinuousClock.Instant = .now) {
    records = Dictionary(uniqueKeysWithValues: scan.map { ($0.ticket.token, $0) })
    owner = uid
    expires = now.advanced(by: .seconds(1800))
  }
  mutating func take(_ token: String, uid: uid_t, now: ContinuousClock.Instant = .now) -> CleanRecord? {
    guard uid == owner, now < expires, let key = UUID(uuidString: token) else { return nil }
    return records.removeValue(forKey: key)
  }
}
