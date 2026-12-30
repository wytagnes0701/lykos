import Cocoa

// User cache roots can contain offline data. Match known layouts rather than every child.
enum CleanRules {
  // Report local VM storage, not registrations whose disks live elsewhere.
  // Inspect only the VM directory and its standard snapshot directory.
  static func hasVirtualBoxStorage(_ vm: URL) -> Bool {
    guard Catalog.directory(vm) else { return false }
    let formats: Set<String> = ["vdi", "vmdk", "vhd", "vhdx", "hdd", "qcow", "qcow2", "qed", "sav"]
    for folder in [vm, vm.appendingPathComponent("Snapshots")] where Catalog.directory(folder) {
      for file in children(folder) where formats.contains(file.pathExtension.lowercased()) {
        var info = stat()
        if lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 {
          return true
        }
      }
    }
    return false
  }
  static let update = "Update Package Leftovers"
  static let systemLog = "System Logs"
  static func rotatedInstallerLog(_ url: URL, root: URL = URL(fileURLWithPath: "/private/var/log"))
    -> Bool
  {
    url.deletingLastPathComponent().path == root.path
      && url.lastPathComponent.range(
        of: #"^install\.log\.[0-9]+\.gz\z"#, options: .regularExpression) != nil
      && regular(url, age: historyAge)
  }
  static func rotatedSystemLog(_ url: URL, root: URL = URL(fileURLWithPath: "/private/var/log"))
    -> Bool
  {
    if rotatedInstallerLog(url, root: root) { return true }
    guard url.deletingLastPathComponent().path == root.path,
      url.lastPathComponent.range(of: #"^wifi\.log\.[0-9]+\.bz2\z"#, options: .regularExpression)
        != nil,
      regular(url, age: historyAge)
    else { return false }
    var attributes = stat()
    return lstat(url.path, &attributes) == 0 && attributes.st_nlink == 1
      && attributes.st_size > 0 && attributes.st_mode & S_IFMT == S_IFREG
  }
  static let assetCache = "System app asset cache"
  static func knownAssets(_ url: URL) -> Bool {
    let allowed: Set<String>
    switch url.lastPathComponent.lowercased() {
    case "gamekit": allowed = ["StoreBag"]
    case "passkit": allowed = ["PassAssetCache", "RemoteCards", "cache.plist"]
    case "icloudmailagent": allowed = ["com.apple.e5rt.e5bundlecache"]
    default: return false
    }
    guard url.deletingLastPathComponent().lastPathComponent == "Caches", Catalog.directory(url)
    else { return false }
    let entries = children(url)
    return !entries.isEmpty
      && entries.allSatisfy { allowed.contains($0.lastPathComponent) && Stamp($0) != nil }
  }
  static let oldLog = "Old application log"
  static let slack = "Slack App Cache"
  static let inventory = "Cache inventory only"
  static let other = "Additional items"
  static let runtime = "Simulator Runtime"
  static let gradle = "Gradle Daemon"
  static let distribution = "Gradle Distribution"
  static let brew = "Homebrew Cache"
  static let codexTemp = "Codex Temp"
  static let historyAge: Double = 7 * 86400
  static func canonical(_ url: URL) -> Bool {
    Catalog.canonical(url) == Catalog.canonical(url.resolvingSymlinksInPath())
  }
  static func regular(_ url: URL, age: Double = 0) -> Bool {
    guard canonical(url), let stamp = Stamp(url), !stamp.directory else { return false }
    return Date().timeIntervalSince1970 - Double(stamp.seconds) >= age
  }
  // Keep the utilities' own recovery and diagnostic records out of Clean.
  static func diagnosticFolder(_ folder: URL) -> Bool {
    ["mole", "burrow", "burrow next", "lykos"].contains(folder.lastPathComponent.lowercased())
  }
  static func oldLogs(_ base: URL, progress: CleanProgress? = nil) -> [(URL, String)] {
    var result = [(URL, String)]()
    func walk(_ folder: URL, _ depth: Int) {
      guard !Task.isCancelled, Catalog.directory(folder) else { return }
      progress?.visit(folder)
      for url in children(folder) where !url.lastPathComponent.hasPrefix(".") {
        guard let stamp = Stamp(url) else { continue }
        if stamp.directory {
          if depth == 0 && diagnosticFolder(url) { continue }
          // Retired diagnostic reports are archived separately by macOS.
          if folder.lastPathComponent == "DiagnosticReports" && url.lastPathComponent == "Retired" {
            continue
          }
          // Codex Desktop keeps logs in app/year/month/day directories.
          let relative = String(Catalog.canonical(url).dropFirst(Catalog.canonical(base).count + 1))
          let dated =
            relative.range(
              of: #"^com[.]openai[.]codex/[0-9]{4}/[0-9]{2}(/[0-9]{2})?$"#,
              options: .regularExpression) != nil
          if depth < 2 || dated { walk(url, depth + 1) }
        } else if ["log", "diag", "ips", "crash"].contains(url.pathExtension.lowercased()),
          regular(url, age: historyAge)
        {
          result.append((url, oldLog))
        }
      }
    }
    walk(base, 0)
    return result
  }
  static let npmLog = "npm Logs"
  static func npmDebugLog(_ file: URL, root: URL = home) -> Bool {
    Catalog.canonical(file.deletingLastPathComponent()) == Catalog.canonical(root.appendingPathComponent(".npm/_logs"))
      && file.lastPathComponent.range(
        of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}_[0-9]{2}_[0-9]{2}_[0-9]{3}Z-debug-[0-9]+\.log\z"#,
        options: .regularExpression) != nil && regular(file, age: 86400)
  }
  static func updaterDatabase(_ url: URL) -> Bool {
    let java = url.lastPathComponent.lowercased() == "com.oracle.java.java-updater"
    guard java || url.lastPathComponent.lowercased() == "com.google.googleupdater",
      url.deletingLastPathComponent().lastPathComponent == "Caches", Catalog.directory(url),
      let files = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil),
      files.contains(where: { $0.lastPathComponent == "Cache.db" })
    else { return false }
    let allowed: Set<String> = ["Cache.db", "Cache.db-shm", "Cache.db-wal"]
    return files.allSatisfy { entry in
      if entry.lastPathComponent == "fsCachedData" {
        guard Catalog.directory(entry),
          let contents = try? fm.contentsOfDirectory(atPath: entry.path)
        else { return false }
        return contents.isEmpty || (java && contents.allSatisfy {
          UUID(uuidString: $0) != nil && regular(entry.appendingPathComponent($0), age: historyAge)
        })
      }
      return allowed.contains(entry.lastPathComponent) && regular(entry)
    }
  }
  static func cache(_ url: URL, extended: Bool) -> [(URL, String)] {
    guard Catalog.directory(url), !SystemClean.protected(url.path) else { return [] }
    let name = url.lastPathComponent.lowercased()
    if knownAssets(url) { return [(url, assetCache)] }
    if name == "com.google.googleupdater" || name == "com.oracle.java.java-updater" {
      if updaterDatabase(url) { return [(url, "Application caches")] }
      return extended ? [(url, other)] : []
    }
    if name == "homebrew" {
      let downloads = url.appendingPathComponent("downloads")
      return Catalog.directory(downloads) ? [(downloads, brew)] : []
    }
    if name.hasSuffix("-updater") {
      return [url, url.appendingPathComponent("pending")].filter(Catalog.directory).flatMap { dir in
        children(dir).filter { file in
          (["zip", "dmg", "pkg"].contains(file.pathExtension.lowercased())
            || file.lastPathComponent == "update-info.json")
            && regular(file, age: 3 * 86400)
        }.map { ($0, update) }
      }
    }
    if name == "bravesoftware" || name == "google" {
      let browser = url.appendingPathComponent(name == "google" ? "Chrome" : "Brave-Browser")
      guard Catalog.directory(browser) else { return [] }
      return [(browser, "Browser cache")]
    }
    if name == "com.tinyspeck.slackmacgap" { return [(url, slack)] }
    if name.hasPrefix("com.apple.")
      || ["cloudkit", "cleanup at startup", "temporaryitems", "com.tw93.moleapp"].contains(name)
    {
      return []
    }
    if ["siritts", "geoservices", "onedrive", "sublime text"].contains(name)
      || name.hasSuffix(".shipit")
      || (regular(url.appendingPathComponent("Cache.db"))
        && !["com.microsoft.teams", "sharepoint", "standaloneupdater", "java-updater"].contains(
          where: name.contains))
    {
      return [(url, "Application caches")]
    }
    return extended ? [(url, other)] : []
  }
  static func gradleBusy() -> Bool {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    task.arguments = ["-f", "[o]rg[.]gradle[.]launcher[.]daemon[.]bootstrap[.]GradleDaemon( |$)"]
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return true }
    task.waitUntilExit()
    return task.terminationStatus != 1
  }
  static func developer(_ root: URL, progress: CleanProgress? = nil) -> [(URL, String)] {
    var found = [(URL, String)]()
    let logs = root.appendingPathComponent(".npm/_logs")
    if Catalog.directory(logs) {
      for file in children(logs) where npmDebugLog(file, root: root) {
        found.append((file, npmLog))
      }
    }
    for (path, pattern, group) in [
      (".gradle/daemon", #"^[0-9]+(\.[0-9]+){1,3}\z"#, gradle),
      (".gradle/wrapper/dists", #"^gradle-[0-9]+(\.[0-9]+){1,3}-(bin|all)\z"#, distribution),
    ] {
      let base = root.appendingPathComponent(path)
      guard Catalog.directory(base) else { continue }
      progress?.visit(base)
      for dir in children(base)
      where dir.lastPathComponent.range(of: pattern, options: .regularExpression) != nil
        && Catalog.directory(dir)
      {
        if group == distribution {
          let version = dir.lastPathComponent.split(separator: "-")[1]
          let daemon = root.appendingPathComponent(".gradle/daemon/" + String(version))
          if let stamp = Stamp(daemon),
            Date().timeIntervalSince1970 - Double(stamp.seconds) < 30 * 86400
          {
            continue
          }
          guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
          else { continue }
          let recent = children.contains { entry in
            if entry.lastPathComponent == ".DS_Store" { return !regular(entry) }
            guard Catalog.directory(entry),
              let files = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil)
            else { return true }
            return files.contains { file in
              guard let info = Stamp(file) else { return true }
              return Date().timeIntervalSince1970 - Double(info.seconds) < 90 * 86400
            }
          }
          if recent { continue }
        }
        found.append((dir, group))
      }
    }
    return found
  }
  static func idle(_ url: URL) -> Bool {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    process.arguments =
      ["-nP", "-Fp"] + (Stamp(url)?.directory == true ? ["+D", url.path] : ["--", url.path])
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return false }
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return output.isEmpty && process.terminationStatus == 1
  }
}

struct SimulatorRuntime: Decodable, Equatable {
  let identifier: UUID, runtimeIdentifier: String, version: String, build: String,
    runtimeBundlePath: String, sizeBytes: Int64
  let deletable: Bool
  var title: String {
    let platform =
      runtimeIdentifier.split(separator: ".").last?.split(separator: "-").first ?? "Apple"
    return "\(platform) \(version) Simulator Runtime"
  }
  static func parse(_ data: Data) -> [SimulatorRuntime] {
    guard let records = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return []
    }
    return records.compactMap { key, value in
      guard
        let encoded = try? JSONSerialization.data(
          withJSONObject: value, options: .fragmentsAllowed),
        let r = try? JSONDecoder().decode(Self.self, from: encoded),
        r.identifier == UUID(uuidString: key),
        r.runtimeIdentifier.hasPrefix("com.apple.CoreSimulator.SimRuntime."),
        r.sizeBytes > 0, r.runtimeBundlePath.hasPrefix("/Library/Developer/CoreSimulator/Volumes/"),
        r.runtimeBundlePath.hasSuffix(".simruntime"),
        URL(fileURLWithPath: r.runtimeBundlePath).standardizedFileURL.path == r.runtimeBundlePath
      else { return nil }
      return r
    }
  }
  static func installed() -> [SimulatorRuntime] {
    guard fm.fileExists(atPath: "/Library/Developer/CoreSimulator/Volumes") else { return [] }
    let result = command("/usr/bin/xcrun", ["simctl", "runtime", "list", "-j"])
    return result.0 ? parse(Data(result.1.utf8)) : []
  }
  func remove() -> (Bool, String) {
    guard !DryRun.active else { return (false, DryRun.banner) }
    guard deletable, Self.installed().contains(self), !Exclusions.covers(runtimeBundlePath),
      !NSWorkspace.shared.runningApplications.contains(where: {
        ["com.apple.dt.Xcode", "com.apple.iphonesimulator"].contains($0.bundleIdentifier ?? "")
      })
    else { return (false, "Close Xcode and Simulator and scan again.") }
    let devices = command("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"])
    guard devices.0,
      let json = try? JSONSerialization.jsonObject(with: Data(devices.1.utf8)) as? [String: Any],
      let byRuntime = json["devices"] as? [String: [[String: Any]]],
      (byRuntime[runtimeIdentifier] ?? []).allSatisfy({ $0["state"] as? String == "Shutdown" })
    else { return (false, "The runtime may be in use. Shut down its devices first.") }
    return command("/usr/bin/xcrun", ["simctl", "runtime", "delete", identifier.uuidString])
  }
}

extension Item {
  var logSource: String? {
    guard group == CleanRules.oldLog,
      let marker = id.range(of: "/Library/Logs/", options: .backwards)
    else { return nil }
    let components = id[marker.upperBound...].split(separator: "/")
    return components.count > 1 ? String(components[0]) : nil
  }
  var reviewName: String {
    if group == OrphanService.group {
      return (parent.path == OrphanService.helperRoot ? "Privileged helper · " : "Orphaned service · ") + name
    }
    if group == SystemTrash.group {
      return SystemTrash.sounds.contains(id) ? "Sound library · " + name : "Adobe Bridge 2026 installer staging"
    }
    if let runtime { return runtime.title }
    switch group {
    case "Application caches" where name.lowercased() == "com.mitchellh.ghostty":
      return "Ghostty Cache"
    case "Browser cache": return name == "Chrome" ? "Chrome Caches" : "Brave Browser Caches"
    case "Application caches" where name.lowercased() == "com.brave.browser": return "Brave Caches"
    case CleanRules.npmLog: return group
    case CleanRules.gradle: return group + " " + name
    case CleanRules.distribution:
      return "Gradle " + (name.dropFirst(7).split(separator: "-").first.map(String.init) ?? name)
        + " Distribution"
    case CleanRules.systemLog, CleanRules.update, CleanRules.slack, CleanRules.brew,
      CleanRules.codexTemp:
      return group
    case Scan.sharedCache: return "Simulator System Caches"
    case "System Data":
      return [
        "Persist": "Unified Logs", "powerlog": "Power Logs", "uuidtext": "Log Support Files",
        "log": "System Logs",
      ][name] ?? name
    case "Developer caches":
      if id.contains("/JetBrains/") {
        return "JetBrains " + parent.lastPathComponent + " "
          + (name == "index" ? "Indexes" : "Caches")
      }
      return [
        "notifications": "Gradle Notifications Cache", "_npx": "npm npx Cache",
        "http-cache": "NuGet HTTP Cache", "hosted": "Dart Pub Cache",
      ][name] ?? name
    case "AI caches" where id.contains("/Caches/Codex/"):
      return "Codex Runtime " + (id.contains("/Partitions/") ? "Partition " : "") + name
    case CleanRules.inventory: return parent.lastPathComponent + " / " + name
    case "Manage Separately": return "VirtualBox " + name
    case "Codex Old Version": return group + " " + name
    case "Uninstalled App Leftovers" where url.pathExtension == "plist":
      return url.deletingPathExtension().lastPathComponent
    case CleanRules.oldLog: return logSource.map { $0 + "/" + name } ?? name
    default: return group.hasPrefix("Codex ") || AIScan.manual(group) ? group + " · " + name : name
    }
  }
}

enum ReviewReport {
  static func make(rows: [Item], selected: Set<String>, running: Set<String>, ai: Bool) -> String {
    func field(_ input: String) -> String {
      input.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "`", with: "'")
    }
    var lines = [
      "# Lykos \(ai ? "AI" : "Clean") review", "",
      "Review these paths for active work, files without a backup and items that cannot be regenerated. No changes have been made by this scan.",
      "",
    ]
    for on in [true, false] {
      let items = rows.filter { selected.contains($0.id) == on }
      lines.append("## \(on ? "Selected" : "Not selected")")
      lines.append("\(items.count) items · \(size(items.reduce(0){$0+$1.bytes}))")
      let groups = Dictionary(grouping: items) { ai ? AIScan.section($0.group) : $0.category }
      for key in groups.keys.sorted() {
        lines += [
          "", "### " + key, "", "| Item | Size | Path | Note |", "| --- | --- | --- | --- |",
        ]
        for item in groups[key] ?? [] {
          let note: String
          if Exclusions.covers(item.id) {
            note = "Excluded"
          } else if on && item.systemCleanup {
            note = "Permanent deletion with administrator approval"
          } else if on && item.selectableRuntime {
            note = "Permanent removal through Xcode"
          } else if item.managedExternally {
            note = "Manage separately"
          } else if item.partial {
            note = "Incomplete scan"
          } else if item.held(by: running) {
            note = "In use"
          } else if !on {
            note = "Not selected"
          } else {
            note =
              !ai && UserDefaults.standard.bool(forKey: "eraseCaches") && item.disposableCache()
              ? "Delete permanently" : "Trash"
          }
          let path = (item.id as NSString).abbreviatingWithTildeInPath
          lines.append(
            "| \(field(item.reviewName)) | \(item.amount) | `\(field(path))` | \(note) |")
        }
      }
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }
}
