import Cocoa

enum InstallFailure: LocalizedError {
  case rejected, rolledBack, retained(URL)
  var errorDescription: String? {
    switch self {
    case .rejected: return "Update validation failed. Quit the app and check its source, signature, version and permissions."
    case .rolledBack: return "Installation failed. The previous app was restored."
    case .retained(let url): return "Automatic recovery stopped. Previous app retained at " + url.path
    }
  }
}

struct AppInstall {
  static func idle(_ app: URL) -> Bool {
    !NSWorkspace.shared.runningApplications.contains {
      $0.bundleURL?.path == app.path || $0.executableURL?.path.hasPrefix(app.path + "/") == true
    }
  }
  static func identifier(_ app: URL) -> String? {
    NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"] as? String
  }
  static func accepts(_ app: URL, id: String, previous: String, release: Release) -> Bool {
    guard Catalog.directory(app), identifier(app) == id, !id.isEmpty,
      release.requiredBundleID == nil || release.requiredBundleID == id, release.compatible(),
      let version = Item.readVersion(app),
      let actual = Item.comparableVersion(version, cask: release.cask),
      let old = Item.comparableVersion(previous, cask: release.cask),
      let target = Item.comparableVersion(release.version, cask: release.cask),
      actual.compare(old, options: .numeric) == .orderedDescending,
      actual.compare(target, options: .numeric) == .orderedSame else { return false }
    return true
  }
  static func requirement(_ app: URL) throws -> String {
    let result = command("/usr/bin/codesign", ["-d", "-r-", app.path])
    guard result.0, let line = result.1.components(separatedBy: "\n").first(where: { $0.hasPrefix("designated => ") }),
      command("/usr/bin/codesign", ["--verify", "--strict", app.path]).0 else { throw InstallFailure.rejected }
    return String(line.dropFirst("designated => ".count))
  }
  static func signed(_ app: URL, requirement: String) -> Bool {
    command("/usr/bin/codesign", ["--verify", "--strict", "--deep", "-R=" + requirement, app.path]).0
      && command("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path]).0
  }

  // The original remains at staged until the readback passes. Never swap
  // a third-party replacement out of the way during rollback.
  static func exchange(_ app: URL, original: Stamp, staged: URL,
    verify: (URL) -> Bool, idle: (URL) -> Bool = idle) throws {
    try DryRun.requireLive()
    guard let candidate = Stamp(staged), candidate.directory, candidate.device == original.device,
      verify(staged), idle(app), Stamp(app) == original, Stamp(staged) == candidate,
      renamex_np(app.path, staged.path, UInt32(RENAME_SWAP)) == 0 else { throw InstallFailure.rejected }
    if Stamp(staged) == original, Stamp(app) == candidate, verify(app), Stamp(app) == candidate { return }
    guard idle(app), Stamp(app) == candidate, Stamp(staged) == original,
      renamex_np(app.path, staged.path, UInt32(RENAME_SWAP)) == 0, Stamp(app) == original else {
      throw InstallFailure.retained(staged)
    }
    throw InstallFailure.rolledBack
  }

  static func extract(_ archive: URL, to dir: URL, appName: String) throws -> URL {
    try DryRun.requireLive()
    let staged = dir.appendingPathComponent(appName)
    switch archive.pathExtension.lowercased() {
    case "zip":
      guard command("/usr/bin/ditto", ["-x", "-k", archive.path, dir.path]).0 else { throw InstallFailure.rejected }
    case "dmg":
      // Keep the mount outside the staging tree, even if detach fails.
      let mount = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try fm.createDirectory(at: mount, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { _ = rmdir(mount.path) }
      guard command("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen",
        "-mountpoint", mount.path, archive.path]).0 else { throw InstallFailure.rejected }
      defer { _ = command("/usr/bin/hdiutil", ["detach", mount.path]) }
      let source = mount.appendingPathComponent(appName)
      guard Catalog.directory(source) else { throw InstallFailure.rejected }
      try fm.copyItem(at: source, to: staged)
    default: throw InstallFailure.rejected
    }
    guard Catalog.directory(staged) else { throw InstallFailure.rejected }
    return staged
  }

  static func install(_ item: Item, from file: URL) throws {
    try DryRun.requireLive()
    guard let installer = item.installer, let release = item.release,
      !item.managedCask, ManagedUpgrade.installed(item) == nil,
      item.app, item.matchesScan, Catalog.directory(item.url), idle(item.url),
      let id = item.bundleID, identifier(item.url) == id,
      let previous = item.installedVersion, previous == Item.readVersion(item.url),
      Stamp(file)?.directory == false, CleanRules.canonical(file) else { throw InstallFailure.rejected }
    let requirement = try requirement(item.url)
    let work = item.url.deletingLastPathComponent().appendingPathComponent(".Lykos-" + UUID().uuidString)
    try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var preserve = false
    defer { if !preserve { try? fm.removeItem(at: work) } }
    let archive = work.appendingPathComponent("source." + file.pathExtension)
    try fm.copyItem(at: file, to: archive)
    guard Stamp(archive)?.directory == false else { throw InstallFailure.rejected }
    try installer.verify(archive)
    let payload = work.appendingPathComponent("payload")
    try fm.createDirectory(at: payload, withIntermediateDirectories: false)
    let staged = try extract(archive, to: payload, appName: item.name)
    try Task.checkCancellation()
    do {
      try exchange(item.url, original: item.stamp, staged: staged, verify: { candidate in
        accepts(candidate, id: id, previous: previous, release: release)
          && signed(candidate, requirement: requirement)
      }, idle: { app in
        idle(app) && (Stamp(app) != item.stamp ||
          (identifier(app) == id && Item.readVersion(app) == previous && signed(app, requirement: requirement)))
      })
    } catch InstallFailure.retained(let url) {
      preserve = true
      throw InstallFailure.retained(url)
    }
  }
}

extension ManagedUpgrade {
  // Homebrew owns its receipts and dependencies. Only the reviewed .app is
  // recoverable here. Keep an independent copy until both checks pass.
  func protectedRun(_ item: Item) -> (Bool, String) {
    guard !DryRun.active else { return (false, DryRun.banner) }
    do {
      guard let installer = item.installer, let release = item.release, release.compatible(),
        let id = item.bundleID, let previous = item.installedVersion,
        item.matchesScan, AppInstall.idle(item.url), Self.match(item, prefix: prefix)?.token == token
      else { throw InstallFailure.rejected }
      let data = try PackageUpdate.brew(prefix, ["info", "--json=v2", "--cask", token])
      guard let info = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let casks = info["casks"] as? [[String: Any]], casks.count == 1,
        casks[0]["token"] as? String == token, Installer(casks[0]) == installer,
        let version = casks[0]["version"] as? String,
        version.split(separator: ",").first.map(String.init) == release.version
      else { throw InstallFailure.rejected }
      let requirement = try AppInstall.requirement(item.url)
      let backup = item.url.deletingLastPathComponent().appendingPathComponent(".Lykos-" + UUID().uuidString)
      try fm.createDirectory(at: backup, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      var keep = false
      defer { if !keep { try? fm.removeItem(at: backup) } }
      let saved = backup.appendingPathComponent(item.name)
      try fm.copyItem(at: item.url, to: saved)
      guard AppInstall.signed(saved, requirement: requirement), Item.readVersion(saved) == previous,
        AppInstall.identifier(saved) == id, item.matchesScan else { throw InstallFailure.rejected }
      let result = run(item) { _, args in
        do { _ = try PackageUpdate.brew(prefix, args); return (true, "") }
        catch { return (false, error.localizedDescription) }
      }
      if result.0, AppInstall.accepts(item.url, id: id, previous: previous, release: release),
        AppInstall.signed(item.url, requirement: requirement) { return result }
      if Stamp(item.url) == item.stamp, Item.readVersion(item.url) == previous,
        AppInstall.signed(item.url, requirement: requirement) { return result }
      keep = true
      try Self.restoreApp(item.url, saved: saved, id: id)
      keep = false
      throw InstallFailure.rolledBack
    } catch { return (false, error.localizedDescription) }
  }

  static func restoreApp(_ app: URL, saved: URL, id: String) throws {
    try DryRun.requireLive()
    let current = Stamp(app)
    guard let original = Stamp(saved), AppInstall.identifier(saved) == id, AppInstall.idle(app),
      current == nil || (Catalog.directory(app) && AppInstall.identifier(app) == id),
      Stamp(app) == current,
      renamex_np(saved.path, app.path, UInt32(current == nil ? RENAME_EXCL : RENAME_SWAP)) == 0,
      Stamp(app) == original else { throw InstallFailure.retained(saved) }
  }
}
