import Foundation

extension SystemClean {
  private func roots() -> [URL] {
    let base = URL(fileURLWithPath: rawValue, isDirectory: true)
    if self == .creativeCloud || self == .adobeGC {
      guard Catalog.directory(URL(fileURLWithPath: Self.adobe.rawValue)) else { return [] }
    }
    guard self == .wallpaper else { return [base] }
    var result = [URL]()
    for prefix in children(base)
    where prefix.lastPathComponent.count == 2 && Catalog.directory(prefix) {
      for account in children(prefix) where Catalog.directory(account) {
        let dir = account.appendingPathComponent("T/com.apple.idleassetsd", isDirectory: true)
        if Self.wallpaperRoot(dir.path) { result.append(dir) }
      }
    }
    return result
  }

  func files(under base: URL, now: Int, progress: CleanProgress? = nil) -> [URL] {
    guard Catalog.directory(base), let device = Stamp(base)?.device else { return [] }
    let root = Catalog.canonical(base) + "/"
    var pending = [(base, 1)]
    var result = [URL]()
    while let (parent, level) = pending.popLast() {
      guard !Task.isCancelled else { return [] }
      progress?.visit(parent)
      for url in children(parent) {
        guard !Task.isCancelled else { return [] }
        var s = stat()
        guard !Self.protected(url.path), lstat(url.path, &s) == 0, s.st_dev == device,
          s.st_flags & UInt32(SF_DATALESS) == 0
        else { continue }
        if s.st_mode & S_IFMT == S_IFDIR {
          if level < depth && !(self == .library && url.path == Self.icons.rawValue) {
            pending.append((url, level + 1))
          }
          continue
        }
        let canonical = Catalog.canonical(url)
        guard canonical.hasPrefix(root) else { continue }
        let relative = String(canonical.dropFirst(root.count))
        guard s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, s.st_size > 0,
          matches(relative: relative, modified: s.st_mtimespec.tv_sec, now: now),
          CleanRules.canonical(url)
        else { continue }
        result.append(url)
      }
    }
    return result
  }

  static func candidates(progress: CleanProgress?) -> [CleanPlan.Target] {
    let now = Int(Date().timeIntervalSince1970)
    var result = [CleanPlan.Target]()
    for rule in allCases where rule != .simulator {
      if Task.isCancelled { return [] }
      for base in rule.roots() {
        for file in rule.files(under: base, now: now, progress: progress) {
          if rule == .logs && CleanRules.rotatedSystemLog(file) { continue }
          var metadata = stat()
          guard lstat(file.path, &metadata) == 0,
            metadata.st_uid == 0 || rule == .icons || rule == .wallpaper
          else { continue }
          result.append((file, group))
        }
      }
    }
    return result
  }

  static func checkedCommand(_ row: Item) throws -> String {
    let path = row.id
    var s = stat()
    guard row.group == group, !row.partial, !row.stamp.directory,
      physical(row.url) == path,
      !Exclusions.covers(path), !protected(path), row.stamp == Stamp(row.url),
      let policy = rule(
        for: path, modified: row.stamp.seconds, now: Int(Date().timeIntervalSince1970)),
      policy != .simulator, row.cleanTicket == nil,
      policy != .logs || !CleanRules.rotatedSystemLog(row.url),
      lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
      s.st_size > 0, s.st_flags & UInt32(SF_DATALESS) == 0,
      s.st_uid == 0 || policy == .icons || policy == .wallpaper,
      physical(row.parent) == row.url.deletingLastPathComponent().path,
      row.stamp == Stamp(row.url)
    else { throw CocoaError(.fileWriteNoPermission) }
    return removalStep(row, size: s.st_size, owner: s.st_uid)
  }

  // cd pins the parent. Compare its physical path and the reviewed file identity
  // after macOS authorization. The unlink uses only a single literal leaf name.
  private static func removalStep(_ row: Item, size: Int64, owner: uid_t) -> String {
    func quote(_ text: String) -> String {
      "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    let directory = quote(row.url.deletingLastPathComponent().path)
    let leaf = quote("./" + row.name)
    let expected = "\(row.stamp.device):\(row.stamp.inode):\(row.stamp.seconds):1:\(size):\(owner)"
    return """
      (cd -P \(directory) && [ "$(/bin/pwd -P)" = \(directory) ] &&
       [ ! -L \(leaf) ] && [ -f \(leaf) ] &&
       [ "$(/usr/bin/stat -f '%d:%i:%m:%l:%z:%u' \(leaf))" = '\(expected)' ] &&
       /bin/rm \(leaf))
      """
  }

  #if TESTING
    static func fixtureStep(_ row: Item) throws -> String {
      var s = stat()
      guard let temp = physical(fm.temporaryDirectory), row.id.hasPrefix(temp + "/"),
        lstat(row.id, &s) == 0, s.st_uid == getuid()
      else { throw CocoaError(.fileWriteNoPermission) }
      return removalStep(row, size: s.st_size, owner: s.st_uid)
    }
  #endif
}

extension Item {
  var systemCleanup: Bool { group == SystemClean.group }
}

extension SystemClean {
  // One authorization for one reviewed set. A failed check stops the batch.
  static func execute(_ rows: [Item]) async -> (Int, String?) {
    guard !DryRun.active else { return (0, DryRun.banner) }
    #if TESTING
      return (0, "Administrator operations are disabled during tests.")
    #else
      do {
        var commands = [String]()
        for row in rows where row.cleanTicket == nil {
          guard !Task.isCancelled, CleanRules.idle(row.url) else {
            return (0, "A system item is open or could not be checked. Scan again.")
          }
          commands.append(try checkedCommand(row))
        }
        let (count, failure) = runBatch(commands, authorize: SessionMode.authorize)
        if let failure { return (count, failure) }
        var completed = count
        for row in rows where row.cleanTicket != nil {
          guard await CleanClient.remove(row) else {
            return (completed, "Helper could not confirm removal. Some files may have changed. Scan again.")
          }
          completed += 1
        }
        return (completed, nil)
      } catch {
        return (0, "System item changed, protected or unavailable. Scan again.")
      }
    #endif
  }

  static func runBatch(_ steps: [String], authorize: (String) -> (Bool, String)) -> (Int, String?) {
    guard !DryRun.active else { return (0, DryRun.banner) }
    guard !steps.isEmpty else { return (0, nil) }
    let script =
      steps.enumerated().map { index, step in
        "\(step) 2>/dev/null || { echo \(index); exit 0; }"
      }.joined(separator: "\n") + "\necho \(steps.count)"
    guard script.utf8.count <= 100_000, !Task.isCancelled else {
      return (0, "System cleanup stopped. Review a smaller selection.")
    }
    let result = authorize(script)
    if !result.0 && result.1.contains("(-128)") { return (0, "Administrator approval cancelled.") }
    guard result.0, let count = Int(result.1), (0...steps.count).contains(count) else {
      return (0, "System cleanup could not be verified. Scan again.")
    }
    return (
      count,
      count == steps.count ? nil : "A system file changed or could not be removed. Scan again."
    )
  }

  static func staleInstaller(_ root: URL, now: Int = Int(Date().timeIntervalSince1970)) -> Bool {
    guard Catalog.directory(root), let original = Stamp(root) else { return false }
    var count = 0
    let cutoff = now - 14 * 86400
    guard original.seconds < cutoff else { return false }
    var complete = true
    guard
      let walker = fm.enumerator(
        at: root, includingPropertiesForKeys: nil,
        errorHandler: { _, _ in
          complete = false
          return false
        })
    else { return false }
    for case let url as URL in walker {
      count += 1
      guard !Task.isCancelled, count <= 8192, let stamp = Stamp(url),
        stamp.device == original.device, stamp.seconds < cutoff
      else { return false }
    }
    return complete && original == Stamp(root)
  }

  static func olderInstaller(
    _ url: URL, current: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
  ) -> Bool {
    let info = url.appendingPathComponent("Contents/Info.plist")
    guard url.lastPathComponent.hasPrefix("Install macOS "), url.pathExtension == "app",
      CleanRules.regular(info), let data = try? Data(contentsOf: info),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let identifier = plist["CFBundleIdentifier"] as? String,
      identifier == "com.apple.InstallAssistant"
        || (identifier.hasPrefix("com.apple.InstallAssistant.") && identifier.last != "."),
      let target = plist["DTPlatformVersion"] as? String,
      target.range(of: #"^[0-9]{1,3}(\.[0-9]+)*\z"#, options: .regularExpression) != nil,
      let major = Int(target.prefix(while: { $0 != "." })), major > 0, major < current,
      current <= 999
    else { return false }
    return true
  }

  static func installerCandidates() -> [CleanPlan.Target] {
    let data = URL(fileURLWithPath: "/macOS Install Data", isDirectory: true)
    let candidates = children(URL(fileURLWithPath: "/Applications")).filter {
      $0.lastPathComponent.hasPrefix("Install macOS ") && $0.pathExtension == "app"
    }
    guard !candidates.isEmpty || Catalog.directory(data),
      noProcesses(
        "Install macOS.*|startosinstall|osinstallersetupd|installassistant|updatebrainservice")
    else { return [] }
    var result: [CleanPlan.Target] = candidates.filter { verifiedInstaller($0) }
      .map { ($0, installerGroup) }
    let preferences = URL(fileURLWithPath: "/Library/Preferences/com.apple.SoftwareUpdate.plist")
    if Catalog.directory(data), let content = try? Data(contentsOf: preferences),
      let dict = try? PropertyListSerialization.propertyList(from: content, format: nil)
        as? [String: Any],
      let updates = dict["RecommendedUpdates"] as? [Any], updates.isEmpty, staleInstaller(data)
    {
      result.append((data, CleanRules.inventory))
    }
    return result
  }
}

extension SystemClean {
  static let installerGroup = "Old macOS installer"
  static func verifiedInstaller(_ url: URL) -> Bool {
    guard url.deletingLastPathComponent().path == "/Applications",
      olderInstaller(url), Catalog.directory(url),
      noProcesses(
        "Install macOS.*|startosinstall|osinstallersetupd|installassistant|updatebrainservice"),
      command("/usr/bin/codesign", ["--verify", "--strict", "-R=anchor apple", url.path]).0,
      CleanRules.idle(url)
    else { return false }
    return staleInstaller(url)
  }
}
