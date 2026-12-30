import Cocoa

// Clean only. Startup management and application uninstall have separate policies.
enum OrphanService {
  static let group = "Orphaned services"
  static let helperRoot = "/Library/PrivilegedHelperTools"
  static let registrations = ["/Library/LaunchAgents", "/Library/LaunchDaemons"]
  static let protectedWords = [
    "mdm", "jamf", "crowdstrike", "sentinelone", "carbonblack", "defender", "bitdefender",
    "eset", "sophos", "little snitch", "littlesnitch", "tailscale", "wireguard", "protonvpn",
    "nordvpn", "mullvad", "surge", "clash", "mihomo", "puppet", "symantec", "broadcom",
    "santa", "objective-see", "kandji", "mosyle", "addigy", "intune", "malwarebytes",
    "avast", "avg", "kaspersky", "intego", "trendmicro", "security", "teamviewer", "sentinel",
    "paloaltonetworks", "cisco", "action1", "antivirus", "endpoint", "firewall", "vpn",
    "lykos", "burrow", "moleapp", "homebrew", "chromoting", "autoupdate", "licensing",
  ]
  static let protectedPattern = try! NSRegularExpression(
    pattern:
      "(^|[^a-z0-9])("
      + protectedWords.map(NSRegularExpression.escapedPattern).joined(separator: "|") + ")")

  static let officeApps = ["Word", "Excel", "PowerPoint", "Outlook", "OneNote"]

  static func officeHelper(_ name: String) -> Bool {
    name.lowercased().range(
      of: #"^com\.microsoft\.office\.licensingv[0-9]+\.helper\z"#,
      options: .regularExpression) != nil
  }

  // Keep the general licensing exclusion. Only this exact shared service may
  // proceed to the suite-wide ownership and signature checks.
  static func officeLocation(_ path: String) -> Bool {
    let url = URL(fileURLWithPath: path)
    let leaf = url.lastPathComponent
    if path == helperRoot + "/" + leaf { return officeHelper(leaf) }
    return registrations.contains { path == $0 + "/" + leaf }
      && url.pathExtension == "plist" && officeHelper(url.deletingPathExtension().lastPathComponent)
  }

  static func protected(_ value: String) -> Bool {
    let lower = value.lowercased()
    return SystemClean.protected(value) || lower.contains("com.apple.")
      || lower.contains("sh.brew.")
      || protectedPattern.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower))
        != nil
  }

  static func program(_ plist: [String: Any]) -> String? {
    if let program = plist["Program"] {
      guard let value = program as? String else { return nil }
      if !value.isEmpty { return value }
    }
    return (plist["ProgramArguments"] as? [String])?.first
  }

  static func read(_ file: URL) -> [String: Any]? {
    var s = stat()
    guard lstat(file.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG,
      s.st_size > 0, s.st_size <= 4_194_304, let data = try? Data(contentsOf: file),
      let object = try? PropertyListSerialization.propertyList(from: data, format: nil)
    else { return nil }
    return object as? [String: Any]
  }

  static func missingProgram(_ file: URL) -> Bool {
    guard file.pathExtension == "plist", !protected(file.lastPathComponent),
      CleanRules.regular(file),
      let plist = read(file), let label = plist["Label"] as? String,
      LaunchAgent.validLabel(label), !protected(label), let path = program(plist),
      path.hasPrefix("/"), !SystemClean.protected(path), !path.contains("//"),
      !path.contains("/./"),
      !path.hasSuffix("/."), !path.hasSuffix("/")
    else { return false }
    return SystemTrash.absent(path)
  }

  // Build 432 applies a basename check before consulting the app index.
  // Reject neighboring metadata, even when its prefix names a known product.
  static let sidecars: Set<String> = [
    "json", "cfg", "conf", "me2me_enabled", "log", "dat", "db", "xml", "yml", "yaml",
    "ini", "txt", "pid", "sock", "lock", "plist",
  ]

  static func helperNameAllowed(_ name: String) -> Bool {
    guard name.utf8.count <= 255, !protected(name) || officeHelper(name),
      name.range(
        of: #"^[a-z]{2,}(\.[A-Za-z0-9][A-Za-z0-9-]*)+\z"#,
        options: .regularExpression) != nil
    else { return false }
    let labels = name.split(separator: ".")
    guard let first = labels.first, let last = labels.last, !sidecars.contains(last.lowercased())
    else { return false }
    return labels.count >= 3 || ["com", "org", "net", "io"].contains(String(first))
  }

  // Limit executable moves to consumer products with a known host mapping.
  // A reverse-DNS filename by itself is not evidence that a product is gone.
  static func owner(_ name: String) -> (app: String, id: String, team: String, signingID: String)? {
    guard helperNameAllowed(name) else { return nil }
    if officeHelper(name) {
      return ("Microsoft Word.app", "com.microsoft.word", "UBF8T346G9", name)
    }
    switch name.lowercased() {
    case "com.brave.browser.updaterprivilegedhelper":
      return (
        "Brave Browser.app", "com.brave.browser", "KL8N8XSYF4",
        "com.brave.Browser.UpdaterPrivilegedHelper"
      )
    case "com.xk72.charles.proxyhelper":
      return ("Charles.app", "com.xk72.charles", "9A5PCU4FSD", "com.xk72.charles.ProxyHelper")
    case "eu.exelban.stats.smc.helper":
      return ("Stats.app", "eu.exelban.stats", "RP2S87B72W", "eu.exelban.Stats.SMC.Helper")
    case "com.google.chrome.updaterprivilegedhelper":
      return (
        "Google Chrome.app", "com.google.chrome", "EQHXZ8M8AV",
        "com.google.Chrome.UpdaterPrivilegedHelper"
      )
    case "com.microsoft.edgeupdater.helper":
      return (
        "Microsoft Edge.app", "com.microsoft.edgemac", "UBF8T346G9",
        "com.microsoft.EdgeUpdater.helper"
      )
    case "com.docker.vmnetd":
      return ("Docker.app", "com.docker.docker", "9BNSXJN65R", "com.docker.vmnetd")
    case "com.docker.socket":
      return ("Docker.app", "com.docker.docker", "9BNSXJN65R", "com.docker")
    case "us.zoom.zoomdaemon":
      return ("zoom.us.app", "us.zoom.xos", "BJ4HAAB9B3", "us.zoom.ZoomDaemon")
    default: return nil
    }
  }

  // The signed browser helpers also serve prerelease channels and standalone updaters.
  static func sharedClients(_ name: String) -> (ids: [String], apps: [String], paths: [String]) {
    switch name.lowercased() {
    case "com.brave.browser.updaterprivilegedhelper":
      return (
        [
          "com.brave.browser.beta", "com.brave.browser.dev", "com.brave.browser.nightly",
          "com.brave.updater",
        ],
        ["Brave Browser Beta.app", "Brave Browser Dev.app", "Brave Browser Nightly.app"],
        [
          "Library/Application Support/BraveSoftware/BraveUpdater",
          "Library/BraveSoftware/BraveUpdater",
        ]
      )
    case "com.google.chrome.updaterprivilegedhelper":
      return (
        [
          "com.google.chrome.beta", "com.google.chrome.canary", "com.google.chrome.dev",
          "com.google.googleupdater", "com.google.keystone", "com.google.keystone.agent",
        ],
        ["Google Chrome Beta.app", "Google Chrome Canary.app", "Google Chrome Dev.app"],
        ["Library/Google/GoogleUpdater", "Library/Google/GoogleSoftwareUpdate"]
      )
    case "com.microsoft.edgeupdater.helper":
      return (
        [
          "com.microsoft.edgemac.beta", "com.microsoft.edgemac.canary",
          "com.microsoft.edgemac.dev", "com.microsoft.edgemac.local", "com.microsoft.edgeupdater",
        ],
        ["Microsoft Edge Beta.app", "Microsoft Edge Canary.app", "Microsoft Edge Dev.app"],
        ["Library/Application Support/Microsoft/EdgeUpdater"]
      )
    default: return ([], [], [])
    }
  }

  static func identities(_ name: String) -> Set<String> {
    let lower = name.lowercased()
    var ids: Set<String> = [lower]
    for suffix in [".helper", ".daemon", ".agent", ".xpc"] where lower.hasSuffix(suffix) {
      ids.insert(String(lower.dropLast(suffix.count)))
    }
    if let host = owner(name) { ids.insert(host.id) }
    if officeHelper(name) {
      ids.formUnion(officeApps.map { "com.microsoft." + $0.lowercased() })
    }
    ids.formUnion(sharedClients(name).ids)
    return ids
  }

  static func unreferenced(_ helper: URL, roots: [URL]) -> Bool {
    guard roots.count == 2, Set(roots.map(\.path)).count == 2 else { return false }
    for root in roots {
      guard Catalog.directory(root), SystemClean.physical(root) == root.path,
        let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      else { return false }
      for file in files where file.pathExtension.lowercased() == "plist" {
        guard !Task.isCancelled, let plist = read(file) else { return false }
        if let path = program(plist) {
          guard path.hasPrefix("/"), !path.utf8.contains(0),
            URL(fileURLWithPath: path).standardizedFileURL.path.lowercased()
              != helper.path.lowercased(),
            SystemClean.physical(URL(fileURLWithPath: path)) != helper.path
          else { return false }
        } else if plist["Program"] != nil || plist["ProgramArguments"] != nil {
          return false
        }
      }
    }
    return true
  }

  // Product names used by Mole where the service identifier differs from the host.
  // These checks can veto an orphan finding. They do not authorize a binary move.
  static func alternateHost(_ label: String) -> String? {
    let id = label.lowercased()
    if id.hasPrefix("com.sogou.") { return "/Library/Input Methods/SogouInput.app" }
    let mappings = [
      ("com.west2online.clashx.", "ClashX.app"), ("com.clashmac.", "ClashMac.app"),
      ("com.nektony.ac", "App Cleaner & Uninstaller.app"), ("cn.i4tools.", "i4Tools.app"),
      ("com.macpaw.cleanmymac", "CleanMyMac X.app"), ("us.zoom.", "zoom.us.app"),
      ("com.docker.", "Docker.app"),
    ]
    if id == "org.wireshark.chmodbpf" { return "/Applications/Wireshark.app" }
    if id == "it.remote.cli" { return "/Applications/Remote.It.app" }
    return mappings.first { id.hasPrefix($0.0) }.map { "/Applications/" + $0.1 }
  }

  static func alternateAbsent(_ label: String) -> Bool {
    guard let path = alternateHost(label) else { return true }
    guard SystemTrash.absent(path) else { return false }
    if !path.hasPrefix("/Applications/") { return true }
    let app = URL(fileURLWithPath: path).lastPathComponent
    return SystemTrash.absent(home.appendingPathComponent("Applications/" + app).path)
      && SystemTrash.absent("/Applications/Setapp/" + app)
  }

  static func hostNames(_ name: String) -> [String] {
    if officeHelper(name) { return officeApps.map { "Microsoft " + $0 + ".app" } }
    if let host = owner(name) { return [host.app] + sharedClients(name).apps }
    return []
  }

  static func knownHostsAbsent(_ name: String, at base: URL) -> Bool {
    let hosts = hostNames(name)
    return !hosts.isEmpty
      && hosts.allSatisfy { app in
        SystemTrash.absent(base.appendingPathComponent(app).path)
          && SystemTrash.absent(base.appendingPathComponent("Setapp/" + app).path)
      }
  }

  static func trashHit(_ path: String, userHome: String = home.path) -> Bool {
    guard !path.contains("/../"), !path.contains("/./"), !path.contains("//") else { return false }
    return path.hasPrefix(userHome + "/.Trash/")
      || path.range(of: #"^/(Volumes/[^/]+/)?\.Trashes/[0-9]+/.+"#, options: .regularExpression)
        != nil
  }

  static func noHost(_ name: String) -> Bool {
    guard owner(name) != nil, alternateAbsent(name),
      sharedClients(name).paths.allSatisfy({
        SystemTrash.absent("/" + $0) && SystemTrash.absent(home.appendingPathComponent($0).path)
      })
    else { return false }
    let ids = identities(name)
    let end = ContinuousClock.now.advanced(by: .seconds(8))
    func query(_ args: [String]) -> [String]? {
      guard !Task.isCancelled, ContinuousClock.now < end else { return nil }
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
      p.arguments = args
      p.standardError = FileHandle.nullDevice
      return HardwareOutput.collect(p, timeout: ContinuousClock.now.duration(to: end))?
        .split(separator: "\n").map(String.init)
    }
    guard
      let volumes = try? fm.contentsOfDirectory(
        at: URL(fileURLWithPath: "/Volumes"),
        includingPropertiesForKeys: nil)
    else { return false }
    let roots =
      [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
      + volumes.map { $0.appendingPathComponent("Applications") }
    return hostsAbsent(name, roots: roots, ids: ids, end: end, query: query)
  }

  static func hostsAbsent(
    _ name: String, roots: [URL], ids: Set<String>,
    end: ContinuousClock.Instant, query: ([String]) -> [String]?
  ) -> Bool {
    guard !roots.isEmpty, owner(name) != nil, ids == identities(name), !Task.isCancelled,
      ContinuousClock.now < end
    else { return false }
    var seen = Set<String>()
    for root in roots where !SystemTrash.absent(root.path) {
      guard let physical = SystemClean.physical(root) else { return false }
      if !seen.insert(physical).inserted { continue }
      let base = URL(fileURLWithPath: physical)
      guard knownHostsAbsent(name, at: base),
        let top = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
      else { return false }
      var apps = top.filter { $0.pathExtension.lowercased() == "app" }
      for folder in top
      where folder.pathExtension.lowercased() != "app" && Catalog.directory(folder) {
        guard !Task.isCancelled, ContinuousClock.now < end,
          let nested = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return false }
        apps += nested.filter { $0.pathExtension.lowercased() == "app" }
      }
      for app in apps {
        guard !Task.isCancelled, ContinuousClock.now < end else { return false }
        let info = app.appendingPathComponent("Contents/Info.plist")
        if !SystemTrash.absent(info.path) {
          guard let plist = read(info) else { return false }
          if let id = plist["CFBundleIdentifier"] as? String, ids.contains(id.lowercased()) {
            return false
          }
        }
        let embedded = app.appendingPathComponent("Contents/Library/LaunchServices")
        if !SystemTrash.absent(embedded.path) {
          guard
            let tools = try? fm.contentsOfDirectory(at: embedded, includingPropertiesForKeys: nil),
            !tools.contains(where: {
              [$0.lastPathComponent, $0.deletingPathExtension().lastPathComponent]
                .contains { $0.caseInsensitiveCompare(name) == .orderedSame }
            })
          else { return false }
        }
      }
    }
    guard !seen.isEmpty, !Task.isCancelled, ContinuousClock.now < end else { return false }
    let predicate = ids.sorted().map { "kMDItemCFBundleIdentifier == '" + $0 + "'c" }.joined(
      separator: " || ")
    guard let hits = query([predicate]),
      hits.allSatisfy({ trashHit($0) || SystemTrash.absent($0) }),
      let control = query([
        "-onlyin", "/System/Library/CoreServices",
        "kMDItemCFBundleIdentifier == 'com.apple.finder'",
      ]),
      control.contains("/System/Library/CoreServices/Finder.app"), !Task.isCancelled,
      ContinuousClock.now < end
    else { return false }
    return true
  }

  static func unloaded(_ label: String) -> Bool {
    guard LaunchAgent.validLabel(label), !protected(label) || officeHelper(label) else {
      return false
    }
    for domain in ["system", LaunchAgent.domain] {
      let result = command("/bin/launchctl", ["print", domain + "/" + label])
      guard !result.0, result.1.contains("Could not find service \"" + label + "\" in domain")
      else { return false }
    }
    return true
  }

  static func missingApp(_ path: String) -> Bool {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count >= 5, parts[0].isEmpty, parts[1] == "Applications",
      parts[2].hasSuffix(".app"), parts[3] == "Contents", !protected(path),
      !parts.dropFirst().contains(where: { $0 == "." || $0.isEmpty })
    else { return false }
    return SystemTrash.absent("/Applications/" + parts[2])
  }

  // Repeat the identity check relative to the physical service directory.
  // A change to an owner, mode or link count need not change an mtime.
  static func trustedEntry(parent: stat, leaf: stat, reviewed: Stamp, executable: Bool) -> Bool {
    parent.st_mode & S_IFMT == S_IFDIR && parent.st_uid == 0 && parent.st_mode & 0o022 == 0
      && leaf.st_mode & S_IFMT == S_IFREG && leaf.st_uid == 0 && leaf.st_nlink == 1
      && leaf.st_mode & 0o022 == 0 && (!executable || leaf.st_mode & 0o111 != 0)
      && !reviewed.directory && leaf.st_dev == reviewed.device && leaf.st_ino == reviewed.inode
      && leaf.st_mtimespec.tv_sec == reviewed.seconds && leaf.st_mtimespec.tv_nsec == reviewed.nanos
  }

  static func matchesReview(_ file: URL, _ reviewed: Stamp) -> Bool {
    let parent = file.deletingLastPathComponent().path
    let name = file.lastPathComponent
    let executable = parent == helperRoot
    guard !Task.isCancelled, !Exclusions.covers(file.path),
      file.path == parent + "/" + name,
      executable
        ? owner(name) != nil : registrations.contains(parent) && file.pathExtension == "plist"
    else { return false }
    let fd = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var directory = stat()
    var leaf = stat()
    var physical = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    return fstat(fd, &directory) == 0
      && fcntl(fd, F_GETPATH, &physical) == 0 && String(cString: physical) == parent
      && fstatat(fd, name, &leaf, AT_SYMLINK_NOFOLLOW) == 0
      && trustedEntry(parent: directory, leaf: leaf, reviewed: reviewed, executable: executable)
  }

  static func signedHelper(_ file: URL) -> Bool {
    let name = file.lastPathComponent
    guard let host = owner(name), file.path == helperRoot + "/" + name,
      let before = Stamp(file), matchesReview(file, before)
    else { return false }
    return OrphanSignature.matches(file, identifier: host.signingID, team: host.team)
      && matchesReview(file, before)
  }

  static func orphanRegistration(_ file: URL) -> Bool {
    guard file.pathExtension == "plist", let plist = read(file),
      let label = plist["Label"] as? String, LaunchAgent.validLabel(label),
      label + ".plist" == file.lastPathComponent, !protected(label) || officeHelper(label),
      plist["BundleProgram"] == nil, plist["RootDirectory"] == nil,
      let path = program(plist), !path.utf8.contains(0),
      !protected(path) || (officeHelper(label) && path == helperRoot + "/" + label),
      !officeHelper(label) || (path == helperRoot + "/" + label && officeLocation(file.path))
    else { return false }
    guard alternateAbsent(label) else { return false }
    if missingApp(path) {
      // A renamed or moved host may still use the registered service.
      if owner(label) != nil && !noHost(label) { return false }
      return SystemTrash.absent(path)
    }
    let tool = URL(fileURLWithPath: path)
    let name = tool.lastPathComponent
    guard path == helperRoot + "/" + name, owner(name) != nil, name == label,
      !Exclusions.covers(path), unloaded(label)
    else { return false }
    if SystemTrash.absent(path) { return noHost(name) && SystemTrash.absent(path) }
    guard let original = Stamp(tool), signedHelper(tool), CleanRules.idle(tool), noHost(name)
    else { return false }
    return matchesReview(tool, original) && signedHelper(tool)
  }

  static func verified(_ file: URL) -> Bool {
    let parent = file.deletingLastPathComponent().path
    let name = file.lastPathComponent
    guard !protected(file.path) || officeLocation(file.path),
      let before = Stamp(file), matchesReview(file, before)
    else { return false }
    let label: String
    if parent == helperRoot {
      guard signedHelper(file), unloaded(name),
        unreferenced(file, roots: registrations.map { URL(fileURLWithPath: $0) }),
        noHost(name), unreferenced(file, roots: registrations.map { URL(fileURLWithPath: $0) })
      else { return false }
      label = name
    } else {
      guard orphanRegistration(file) else { return false }
      label = file.deletingPathExtension().lastPathComponent
    }
    guard unloaded(label), CleanRules.idle(file), matchesReview(file, before) else { return false }
    return parent != helperRoot || signedHelper(file)
  }

  static func candidates() -> [CleanPlan.Target] {
    var result = [CleanPlan.Target]()
    for path in registrations + [helperRoot] {
      let root = URL(fileURLWithPath: path, isDirectory: true)
      guard Catalog.directory(root), SystemClean.physical(root) == path else { continue }
      for file in children(root) {
        if Task.isCancelled { return [] }
        if path == helperRoot {
          guard owner(file.lastPathComponent) != nil else { continue }
        } else if owner(file.deletingPathExtension().lastPathComponent) == nil
          && !missingProgram(file)
        {
          continue
        }
        if verified(file) {
          result.append((file, group))
        } else if path != helperRoot && missingProgram(file) {
          result.append((file, CleanRules.inventory))
        }
      }
    }
    return result
  }
}
