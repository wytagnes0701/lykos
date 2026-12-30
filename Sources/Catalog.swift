import Cocoa

// The imported file is read-only. Only explicit Lykos edits go to defaults.
enum Exclusions {
  static var localPaths: [String] {
    get { UserDefaults.standard.stringArray(forKey: "cleanupExclusions") ?? [] }
    set { guard !DryRun.active else { return }; UserDefaults.standard.set(Array(Set(newValue)).sorted(), forKey: "cleanupExclusions") }
  }
  static let whitelist = MoleWhitelist(root: home)
  static var paths: [String] { whitelist.merged(with: localPaths) }

  static func covers(_ path: String, in paths: [String] = paths) -> Bool {
    guard !paths.isEmpty else { return false }
    let target = normalized(path)
    return paths.contains { entry in
      let rule = normalized(entry)
      if rule == "/" || target == rule || target.hasPrefix(rule + "/") || rule.hasPrefix(target + "/") {
        return true
      }
      guard rule.contains(where: { "*?[".contains($0) }) else { return false }
      // Match a glob, its descendants and directories containing a protected match.
      var parent = target
      while !parent.isEmpty {
        if fnmatch(rule, parent, FNM_NOESCAPE) == 0 { return true }
        guard let slash = parent.lastIndex(of: "/") else { break }
        parent.removeSubrange(slash...)
      }
      return rule.indices.contains { i in
        rule[i] == "/" && fnmatch(String(rule[..<i]), target, FNM_NOESCAPE) == 0
      }
    }
  }

  private static func normalized(_ path: String) -> String {
    var value = path.precomposedStringWithCanonicalMapping.lowercased()
    if value.hasPrefix("/private/var/") || value.hasPrefix("/private/tmp/") {
      value.removeFirst(8)
    }
    return value
  }
}

final class MoleWhitelist {
  private let root: URL
  private let file: URL
  private let lock = NSLock()
  private var cached: (Key, [String])?
  private struct Key: Equatable {
    let device: dev_t, inode: ino_t, size: off_t
    let seconds, nanos, change, changeNanos: Int
    init(_ s: stat) {
      device = s.st_dev; inode = s.st_ino; size = s.st_size
      seconds = s.st_mtimespec.tv_sec; nanos = s.st_mtimespec.tv_nsec
      change = s.st_ctimespec.tv_sec; changeNanos = s.st_ctimespec.tv_nsec
    }
  }
  init(root: URL) {
    self.root = root
    file = root.appendingPathComponent(".config/mole/whitelist")
  }

  func merged(with local: [String]) -> [String] {
    let extra = read()
    return extra.isEmpty ? local : Set(local).union(extra).sorted()
  }

  // A missing file is optional. An unreadable or unstable file protects all paths.
  func read() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    var info = stat()
    guard stat(file.path, &info) == 0 else {
      let missing = errno == ENOENT
      cached = nil
      guard missing, lstat(file.path, &info) != 0, errno == ENOENT else { return ["/"] }
      return []
    }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= 1_048_576 else { return ["/"] }
    let key = Key(info)
    if let cached, cached.0 == key { return cached.1 }
    let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return ["/"] }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    guard fstat(fd, &info) == 0, Key(info) == key,
      let data = try? handle.read(upToCount: 1_048_577) ?? Data(),
      data.count == key.size, fstat(fd, &info) == 0, Key(info) == key,
      stat(file.path, &info) == 0, Key(info) == key,
      let text = String(data: data, encoding: .utf8), !text.utf8.contains(0)
    else { return ["/"] }
    var entries = Set<String>()
    for line in text.split(whereSeparator: \.isNewline) {
      var path = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !path.isEmpty, !path.hasPrefix("#"), path != "FINDER_METADATA" else { continue }
      for prefix in ["~", "$HOME", "${HOME}"] where path == prefix || path.hasPrefix(prefix + "/") {
        path = root.path + path.dropFirst(prefix.count)
        break
      }
      guard path.hasPrefix("/"), !path.contains(".."), !path.contains("//"),
        path.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
      let normalized = "/" + path.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
      entries.insert(normalized)
    }
    let result = entries.sorted()
    cached = (key, result)
    return result
  }
}

enum Catalog {
  // Foundation represents the same temporary volume as /var and /private/var.
  static func canonical(_ url: URL) -> String {
    url.path.hasPrefix("/private/var/") ? String(url.path.dropFirst(8)) : url.path
  }
  static func directory(_ url: URL) -> Bool {
    Stamp(url)?.directory == true && canonical(url.resolvingSymlinksInPath()) == canonical(url)
  }
  static func superseded(_ release: URL) -> Bool {
    let releases = release.deletingLastPathComponent()
    let current = releases.deletingLastPathComponent().appendingPathComponent("current")
      .resolvingSymlinksInPath()
    let pattern = #"^[0-9]+(\.[0-9]+){2}-(aarch64|x86_64)-apple-darwin$"#
    guard directory(release), directory(current),
      canonical(current.deletingLastPathComponent()) == canonical(releases),
      [release, current].allSatisfy({
        $0.lastPathComponent.range(of: pattern, options: .regularExpression) != nil
      }),
      release.lastPathComponent.split(separator: "-").dropFirst()
        == current.lastPathComponent.split(separator: "-").dropFirst()
    else { return false }
    return release.lastPathComponent.compare(current.lastPathComponent, options: .numeric)
      == .orderedAscending
  }
  static func runtimeInstaller(_ url: URL, root: URL = home, now: Date = Date()) -> Bool {
    let parent = root.appendingPathComponent(".cache/codex-runtimes")
    guard canonical(url.deletingLastPathComponent()) == canonical(parent),
      url.lastPathComponent.hasPrefix("codex-runtime-install-"), directory(url),
      let stamp = Stamp(url) else { return false }
    return now.timeIntervalSince1970 - Double(stamp.seconds) > 7 * 86400
  }
  static func codex(_ root: URL, includeHistory: Bool = true) -> [(URL, String)] {
    var result = [(URL, String)]()
    for profile in ["Default", "Default/Partitions/codex-browser-app"] {
      for name in ["Cache", "Code Cache", "GPUCache"] {
        let path = root.appendingPathComponent("Library/Caches/Codex/" + profile + "/" + name)
        if directory(path) { result.append((path, "AI caches")) }
      }
    }
    let plugins = root.appendingPathComponent(".codex/.tmp/plugins")
    if directory(plugins) { result.append((plugins, CleanRules.codexTemp)) }
    for package in ["standalone", "app-server-daemon"] {
      let folder = root.appendingPathComponent(".codex/packages/" + package + "/releases")
      guard directory(folder) else { continue }
      for release in children(folder) where superseded(release) {
        result.append((release, "Codex Old Version"))
      }
    }
    let runtimes = root.appendingPathComponent(".cache/codex-runtimes")
    if directory(runtimes) {
      for url in children(runtimes)
      where runtimeInstaller(url, root: root) {
        result.append((url, "Codex Runtime Install"))
      }
    }
    if includeHistory { result += AIScan.candidates(root) }
    return result
  }
  static func leftoverIdentifier(_ key: String) -> Bool {
    let id = key.lowercased()
    return id.utf8.count <= 255
      && id.range(
        of: #"^(com|org|io|net|app)\.[a-z0-9_-]+(?:\.[a-z0-9_-]+)+\z"#,
        options: .regularExpression) != nil
      && !id.hasPrefix("com.apple.") && !id.hasPrefix("org.apple.") && !id.contains("group.")
  }
  static func leftovers(
    _ root: URL, installed: Set<String>, exact: String? = nil, progress: CleanProgress? = nil, registered: (String) -> Bool
  ) -> [(
    URL, String
  )] {
    var result = [(URL, String)]()
    if let exact, !leftoverIdentifier(exact) { return [] }
    for folder in ["Application Support", "Preferences"] {
      let dir = root.appendingPathComponent("Library/" + folder)
      guard directory(dir) else { continue }
      let preference = folder == "Preferences"
      let paths =
        exact.map { [dir.appendingPathComponent($0 + (preference ? ".plist" : ""))] }
        ?? children(dir)
      for path in paths {
        progress?.visit(path)
        guard !preference || path.pathExtension == "plist", let stamp = Stamp(path),
          preference != stamp.directory,
          Date().timeIntervalSince1970 - Double(stamp.seconds) > 30 * 86400
        else { continue }
        let key = (preference ? path.deletingPathExtension() : path).lastPathComponent
        let id = key.lowercased()
        guard
          leftoverIdentifier(key),
          !installed.contains(where: {
            $0.lowercased().hasPrefix(
              id.split(separator: ".").prefix(2).joined(separator: ".") + ".")
          }),
          !registered(key)
        else { continue }
        result.append((path, "Uninstalled App Leftovers"))
      }
    }
    return result
  }
}
