import Cocoa

// These two Mole operations move a whole reviewed folder to the user's Trash.
// They never enter the permanent deletion service.
enum SystemTrash {
  static let group = "System folders"
  static let sounds = [
    "/Library/Application Support/GarageBand", "/Library/Application Support/Logic",
    "/Library/Audio/Apple Loops",
  ]
  static let staging = "/System/Volumes/Data/.adobeTemp"
  static let hosts = ["com.apple.garageband10", "com.apple.logic10", "com.apple.mainstage3", "com.apple.FinalCut"]

  static func absent(_ path: String) -> Bool {
    var s = stat()
    return lstat(path, &s) != 0 && errno == ENOENT
  }

  static func hostsAbsent() -> Bool {
    for name in ["GarageBand", "Logic Pro", "Logic Pro X", "MainStage", "MainStage 3", "Final Cut Pro"] {
      guard absent("/Applications/" + name + ".app") else { return false }
    }
    guard let volumes = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes"),
      includingPropertiesForKeys: nil) else { return false }
    let roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
      + volumes.map { $0.appendingPathComponent("Applications") }
    func clear(_ folder: URL, depth: Int) -> Bool {
      guard !Task.isCancelled, let files = try? fm.contentsOfDirectory(at: folder,
        includingPropertiesForKeys: [.isDirectoryKey]) else { return false }
      for file in files {
        if file.pathExtension.lowercased() == "app" {
          let info = file.appendingPathComponent("Contents/Info.plist")
          if let data = try? Data(contentsOf: info),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let id = plist["CFBundleIdentifier"] as? String, hosts.contains(id) { return false }
        } else if depth > 0 && Catalog.directory(file) && !clear(file, depth: depth - 1) {
          return false
        }
      }
      return true
    }
    for root in roots where !absent(root.path) {
      if !clear(root, depth: 2) { return false }
    }
    let query = hosts.map { "kMDItemCFBundleIdentifier == '" + $0 + "'" }.joined(separator: " || ")
    let (ok, result) = command("/usr/bin/mdfind", [query])
    return ok && result.split(separator: "\n").allSatisfy { path in
      path.hasPrefix(home.path + "/.Trash/") ||
        path.range(of: #"^/(Volumes/[^/]+/)?\.Trashes/[0-9]+/"#, options: .regularExpression) != nil
        || absent(String(path))
    }
  }

  static func bridgeMetadata(_ data: Data) -> Bool {
    guard data.count <= 131072, let text = String(data: data, encoding: .utf8) else { return false }
    return text.contains("<PackageName>AdobeBridge16.0-mul</PackageName>")
      && text.contains("<PackageScheme>hd-standard</PackageScheme>")
      && !text.contains("<!DOCTYPE") && !text.contains("<!ENTITY")
  }

  static func bridge(_ root: URL) -> Bool {
    let name = root.lastPathComponent
    guard UUID(uuidString: name) != nil, root.path == staging + "/" + name else { return false }
    let payload = root.appendingPathComponent("1")
    let bridge = payload.appendingPathComponent("Adobe Bridge")
    let app = bridge.appendingPathComponent("Adobe Bridge 2026.app")
    let marker = root.appendingPathComponent("AdobeBridge16.0-mul.pimx")
    func trusted(_ path: String, _ kind: mode_t) -> Bool {
      var s = stat()
      return lstat(path, &s) == 0 && s.st_uid == 0 && s.st_mode & S_IFMT == kind
        && s.st_mode & 0o022 == 0 && (kind != S_IFREG || s.st_size <= 131072)
    }
    func layout(_ folder: URL, _ expected: Set<String>) -> Bool {
      trusted(folder.path, S_IFDIR) && Set(children(folder).map(\.lastPathComponent)) == expected
        && expected.allSatisfy { trusted(folder.appendingPathComponent($0).path,
          $0 == marker.lastPathComponent ? S_IFREG : S_IFDIR) }
    }
    guard trusted(staging, S_IFDIR), layout(root, ["1", marker.lastPathComponent]),
      layout(payload, ["AMT", "Adobe Bridge", "Extensions", "HelpCfg", "StartupScriptsCC"]),
      layout(bridge, [app.lastPathComponent, "BridgeDependencies", "Presets"]),
      let data = try? Data(contentsOf: marker), bridgeMetadata(data),
      let original = Stamp(root),
      command("/usr/bin/codesign", ["--verify", "--strict",
        "-R=anchor apple generic and identifier \"com.adobe.bridge\" and certificate leaf[subject.OU] = \"JQ525L2MZD\"", app.path]).0
    else { return false }
    let (ok, processes) = command("/bin/ps", ["-axo", "comm"])
    guard ok, !processes.isEmpty, processes.range(
      of: #"adobe|creative cloud|ccxprocess|coresync|hdinstaller|hdbox|(?m:^|/)(installer|setup)(\n|$)"#,
      options: [.regularExpression, .caseInsensitive]) == nil, CleanRules.idle(root)
    else { return false }
    let cutoff = Int(Date().timeIntervalSince1970) - 14 * 86400
    var pending = [root]
    var count = 0
    while let file = pending.popLast() {
      var s = stat()
      guard !Task.isCancelled, count <= 32768, lstat(file.path, &s) == 0,
        s.st_uid == 0, s.st_dev == original.device, s.st_mtimespec.tv_sec < cutoff else { return false }
      count += 1
      if s.st_mode & S_IFMT == S_IFLNK && file.path.hasPrefix(app.path + "/") { continue }
      guard s.st_mode & 0o022 == 0 else { return false }
      if s.st_mode & S_IFMT == S_IFDIR {
        guard let files = try? fm.contentsOfDirectory(at: file, includingPropertiesForKeys: nil)
        else { return false }
        pending += files
      } else if s.st_mode & S_IFMT != S_IFREG { return false }
    }
    return original == Stamp(root)
  }

  static func verified(_ url: URL) -> Bool {
    guard !Exclusions.covers(url.path), SystemClean.physical(url) == url.path, Catalog.directory(url)
    else { return false }
    if sounds.contains(url.path) { return hostsAbsent() && CleanRules.idle(url) }
    return bridge(url)
  }

  static func candidates() -> [CleanPlan.Target] {
    let roots = sounds.map { URL(fileURLWithPath: $0, isDirectory: true) }
    let adobe = URL(fileURLWithPath: staging, isDirectory: true)
    let available = roots.filter { Catalog.directory($0) && SystemClean.physical($0) == $0.path }
    var result = [CleanPlan.Target]()
    if !available.isEmpty && hostsAbsent() {
      result += available.filter { !Task.isCancelled && CleanRules.idle($0) }.map { ($0, group) }
    }
    if Catalog.directory(adobe), SystemClean.physical(adobe) == staging {
      result += children(adobe).filter { !Task.isCancelled && verified($0) }.map { ($0, group) }
    }
    return result
  }
}
