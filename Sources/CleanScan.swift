import Cocoa

// Partition one listing of Library/Caches. A named cache has exactly one owner,
// even when it also matches the generic Cache.db rule.
struct CleanPlan {
  typealias Target = (URL, String)
  let root: URL
  let extended: Bool
  private let caches: [CleanLane: [URL]]

  init(root: URL, extended: Bool) {
    self.root = root
    self.extended = extended
    let base = root.appendingPathComponent("Library/Caches")
    let entries = Catalog.directory(base) ? children(base) : []
    caches = Dictionary(grouping: entries.filter { !$0.lastPathComponent.hasPrefix(".") }) {
      Self.owners[$0.lastPathComponent.lowercased()] ?? .caches
    }
  }

  private static let owners: [String: CleanLane] = {
    var map: [String: CleanLane] = [
      "google": .browsers, "bravesoftware": .browsers, "jetbrains": .developer,
      "homebrew": .developer, "onedrive": .cloud, "codex": .ai,
    ]
    for lane in CleanLane.allCases {
      for path in lane.inventoryPaths where path.hasPrefix("Library/Caches/") {
        map[String(path.dropFirst("Library/Caches/".count).split(separator: "/")[0]).lowercased()] =
          lane
      }
    }
    return map
  }()

  func targets(_ lane: CleanLane, progress: CleanProgress? = nil) -> [Target] {
    var list = [Target]()
    for url in caches[lane] ?? [] {
      if Task.isCancelled { return [] }
      progress?.visit(url)
      let name = url.lastPathComponent.lowercased()
      if name == "codex" { continue }
      if name == "jetbrains" && Stamp(url)?.directory == true {
        guard extended else { continue }
        for ide in children(url) where Stamp(ide)?.directory == true {
          for key in ["index", "caches"] {
            let cache = ide.appendingPathComponent(key)
            if let stamp = Stamp(cache),
              Date().timeIntervalSince1970 - Double(stamp.seconds) > 90 * 86400
            {
              list.append((cache, "Developer caches"))
            }
          }
        }
      } else {
        list += CleanRules.cache(url, extended: extended)
      }
    }
    switch lane {
    case .system:
      let saved = root.appendingPathComponent("Library/Saved Application State")
      if Catalog.directory(saved) {
        for state in children(saved) where Repairs.oldState(state, root: root) {
          list.append((state, CleanRules.inventory))
        }
      }
      if root == home {
        for path in [
          "/private/var/db/powerlog", "/private/var/db/uuidtext",
          "/private/var/db/diagnostics/Persist",
        ] {
          let url = URL(fileURLWithPath: path)
          if Stamp(url)?.directory == true { list.append((url, "System Data")) }
        }
        list += SystemClean.candidates(progress: progress)
        for log in children(URL(fileURLWithPath: "/private/var/log"))
        where CleanRules.rotatedSystemLog(log) {
          list.append((log, CleanRules.systemLog))
        }
        for url in children(Scan.simulator) {
          list.append((url, Scan.sharedCandidate(url) ? Scan.sharedCache : "System Data"))
        }
      }
    case .logs:
      list += CleanRules.oldLogs(root.appendingPathComponent("Library/Logs"), progress: progress)
    case .developer:
      for (folder, group) in [
        ("Library/Developer/Xcode/DerivedData", "Xcode derived data"),
        ("Library/Developer/CoreSimulator/Caches", "Simulator caches"),
      ] {
        let base = root.appendingPathComponent(folder)
        guard Catalog.directory(base) else { continue }
        for url in children(base) where !url.lastPathComponent.hasPrefix(".") {
          list.append((url, group))
        }
      }
      list += CleanRules.developer(root, progress: progress)
      for path in [
        ".local/share/NuGet/http-cache", ".npm/_cacache", ".gradle/notifications", ".npm/_npx",
        ".pub-cache/hosted",
        "Library/Developer/Xcode/iOS Device Logs", "Library/Developer/Xcode/iOS DeviceSupport",
        "Library/Developer/Xcode/watchOS DeviceSupport",
      ] {
        let url = root.appendingPathComponent(path)
        if Stamp(url) != nil && url.resolvingSymlinksInPath().path == url.path {
          list.append((url, "Developer caches"))
        }
      }
    case .ai:
      list += Scan.aiTargets(root, includeHistory: false, progress: progress).filter {
        !AIScan.manual($0.1)
          && (extended || $0.0.path.contains("/Caches/Codex/") || $0.1.hasPrefix("Codex "))
      }
    case .leftovers:
      if root == home {
        list += OrphanService.candidates()
        let ids = Set(
          Scan.apps().compactMap { app in
            progress?.visit(app.0)
            return Bundle(url: app.0)?.bundleIdentifier
          })
        let leftovers = Catalog.leftovers(root, installed: ids, progress: progress) {
          NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
        let support = Set(
          leftovers.filter {
            $0.0.deletingLastPathComponent().lastPathComponent == "Application Support"
          }.map { $0.0.lastPathComponent })
        list += leftovers.filter { entry in
          extended || entry.0.pathExtension != "plist"
            || support.contains(entry.0.deletingPathExtension().lastPathComponent)
        }
      }
    case .installers:
      if root == home {
        list += SystemClean.installerCandidates()
        list += SystemTrash.candidates()
      }
      let downloads = root.appendingPathComponent("Downloads")
      if extended && Catalog.directory(downloads) {
        for url in children(downloads)
        where !url.lastPathComponent.hasPrefix(".")
          && ["dmg", "pkg", "mpkg", "xip"].contains(url.pathExtension.lowercased())
        {
          list.append((url, "Installers"))
        }
      }
    case .storage:
      let machines = root.appendingPathComponent("VirtualBox VMs")
      if Catalog.directory(machines) {
        for url in children(machines) where CleanRules.hasVirtualBoxStorage(url) {
          list.append((url, "Manage Separately"))
        }
      }
    case .caches, .applications, .browsers, .cloud, .design, .communication:
      break  // Their named probes and cache entries are shared above and below.
    }

    // Named probes contribute sizes only. Removal requires a separate eligibility rule.
    let known = Set(list.map { $0.0.path })
    for path in lane.inventoryPaths {
      if Task.isCancelled { return [] }
      let url = root.appendingPathComponent(path, isDirectory: true)
      guard !known.contains(url.path), Catalog.directory(url) else { continue }
      progress?.visit(url)
      list.append((url, CleanRules.inventory))
    }
    return list
  }
}

extension CleanPlan {
  func run(progress: CleanProgress) async -> [Item] {
    await Self.collect(progress: progress) { lane in
      if lane == .system && root == home {
        progress.visit(Scan.simulator)
        let protected = await CleanClient.scan()
        for row in protected { progress.measured(row) }
        return protected + measure(lane, progress: progress, protected: protected)
      }
      return measure(lane, progress: progress)
    }
  }

  // Completion order drives the counter. Registration order determines ownership
  // when the same directory is discovered by more than one section.
  static func collect(
    progress: CleanProgress,
    worker: @escaping @Sendable (CleanLane) async -> [Item]
  ) async -> [Item] {
    await withTaskGroup(of: (CleanLane, [Item]).self) { group in
      for lane in CleanLane.allCases {
        group.addTask {
          guard !Task.isCancelled else { return (lane, []) }
          return (lane, await worker(lane))
        }
      }
      var results = [CleanLane: [Item]]()
      for await (lane, items) in group {
        guard !Task.isCancelled else { return [] }
        results[lane] = items
        progress.finished(lane)
      }
      guard !Task.isCancelled else { return [] }
      var seen = Set<String>()
      let ordered = CleanLane.allCases.flatMap { results[$0] ?? [] }
      let existing = ordered.filter {
        $0.group != CleanRules.inventory && seen.insert($0.id).inserted
      }
      // Ignore read-only probes already covered by an established target, in either direction.
      var paths = Array(seen)
      var extra = [Item]()
      for row in ordered where row.group == CleanRules.inventory {
        guard !Exclusions.covers(row.id, in: paths) else { continue }
        paths.append(row.id)
        extra.append(row)
      }
      return existing + extra
    }
  }

  private func measure(_ lane: CleanLane, progress: CleanProgress, protected: [Item] = []) -> [Item] {
    var candidates = targets(lane, progress: progress)
    guard !Task.isCancelled else { return [] }
    if !protected.isEmpty {
      let paths = Set(protected.map(\.id))
      let simulator = paths.contains { $0.hasPrefix(Scan.simulator.path + "/") }
      candidates.removeAll { paths.contains($0.0.path) || (simulator && $0.0.path.hasPrefix(Scan.simulator.path + "/")) }
    }
    var runtimes = [String: SimulatorRuntime]()
    if lane == .developer && root == home {
      progress.visit(
        URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Volumes", isDirectory: true))
      for runtime in SimulatorRuntime.installed() where runtimes[runtime.runtimeBundlePath] == nil {
        runtimes[runtime.runtimeBundlePath] = runtime
        candidates.append((URL(fileURLWithPath: runtime.runtimeBundlePath), CleanRules.runtime))
      }
    }
    let busy = lane == .developer && !Task.isCancelled && CleanRules.gradleBusy()
    var items = [Item]()
    for (url, group) in candidates {
      guard !Task.isCancelled else { return [] }
      let locked = busy && [CleanRules.gradle, CleanRules.distribution].contains(group)
      if locked && !extended { continue }
      let runtime = runtimes[url.path]
      guard var row = Item(url, group, reportedBytes: runtime?.sizeBytes, cleanProgress: progress),
        row.bytes > 0 || row.app
      else { continue }
      row.runtime = runtime
      row.gradleLocked = locked
      items.append(row)
      progress.measured(row)
    }
    return items
  }
}
