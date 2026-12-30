import Cocoa
import CoreServices

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
func size(_ n: Int64) -> String {
  n == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}
func children(_ url: URL) -> [URL] {
  (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
}
struct Item: Identifiable {
  let url: URL, group: String, bytes: Int64, stamp: Stamp, partial: Bool, parent: URL
  let uninstallMetadata: Stamp?
  var matchesScan: Bool {
    stamp == Stamp(url) && (group != "Applications"
      || uninstallMetadata == Stamp(url.appendingPathComponent("Contents/Info.plist")))
  }
  var cleanTicket: CleanTicket?
  init?(ticket: CleanTicket) {
    guard ticket.allowed else { return nil }
    url = URL(fileURLWithPath: ticket.path, isDirectory: ticket.path == CleanTicket.installer)
    guard url.path == ticket.path else { return nil }
    group = SystemClean.group
    stamp = Stamp(ticket: ticket)
    bytes = ticket.bytes
    parent = url.deletingLastPathComponent()
    partial = false
    uninstallMetadata = nil
    cleanTicket = ticket
  }
  // A log's review label describes its content. Allocation still drives
  // the recoverable-space estimate, history and removal confirmation.
  var logLength: Int64?
  var reviewBytes: Int64 { logLength ?? cleanInventoryBytes }
  var inventorySize: Int64?
  var cleanInventoryBytes: Int64 { inventorySize ?? bytes }
  var relatedCounts: RelatedCounts?
  var relatedLabel: String?
  var aiRetention: AIRetention?
  var chatStorage: AIScan.ChatStorage?
  var intelOnly = false
  var installed = Date.distantPast
  var lastUsed = Date.distantPast
  var gradleLocked = false
  var runtime: SimulatorRuntime?
  var installedVersion: String?
  var release: Release?
  var suggestion: Release?
  var spotlightLaunch = Date.distantPast
  var menuBarApp = false
  var storefrontIdentified = false
  var referenceApp = false
  var sandboxActivity: Date?
  var declaresLocalNetwork = false
  var measuredAppSize: Int64?
  var catalogued = false
  var blockedOS: String?
  var retiredVersion: String?
  var managedCask = false
  var allowed = false
  var service: ServiceInfo?
  var loginLabel: String?
  var startupPublisher: String?
  var registrationNeedsRefresh = false
  // Incomplete services still participate in the default-enabled filter.
  // Neither their indicator nor an expired registration asserts permission.
  var matchesEnabledFilter: Bool { !registrationNeedsRefresh && allowed }
  var startupPermission: Bool? {
    if registrationNeedsRefresh || group == "Login helper" || service?.known == false { return nil }
    return allowed
  }
  var startupEditable: Bool {
    !registrationNeedsRefresh
      && (loginLabel != nil || (service?.editable == true && service?.indirect == false))
  }
  var id: String { url.path }
  var name: String { url.lastPathComponent }
  var amount: String { (partial ? "≥ " : "") + size(bytes) }
  var app: Bool { url.pathExtension.lowercased() == "app" }
  var bundleID: String? { Bundle(url: url)?.bundleIdentifier }
  init?(_ url: URL, _ group: String, reportedBytes: Int64? = nil, incomplete: Bool = false, cleanProgress: CleanProgress? = nil) {
    guard let before = Stamp(url) else { return nil }
    self.url = url
    self.group = group
    // Updates inside Contents need not touch the app directory's timestamp.
    uninstallMetadata = group == "Applications" ? Stamp(url.appendingPathComponent("Contents/Info.plist")) : nil
    if url.pathExtension == "app", let metadata = MDItemCreate(nil, url.path as CFString) {
      installed =
        MDItemCopyAttribute(metadata, kMDItemDateAdded) as? Date
        ?? Date(timeIntervalSince1970: Double(before.seconds))
      lastUsed = AppActivity.validLaunch(MDItemCopyAttribute(metadata, kMDItemLastUsedDate) as? Date)
    }
    if ["Applications", "Updates Available"].contains(group), let bundle = Bundle(url: url) {
      // Bundle caches Info.plist even after another app replaces a bundle in place.
      installedVersion = Self.readVersion(url)
      storefrontIdentified = Self.hasReceipt(url) && Self.storefrontMetadata(url)
      referenceApp = !AppOrder.visible(bundle.bundleIdentifier, includeMole: false)
      spotlightLaunch = lastUsed
      menuBarApp =
        AppActivity.menuBarOnly(bundle.object(forInfoDictionaryKey: "LSUIElement"))
      declaresLocalNetwork =
        bundle.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") != nil
      sandboxActivity = AppActivity.sandboxDate(bundle.bundleIdentifier)
      if menuBarApp && spotlightLaunch == .distantPast {
        sandboxActivity = AppActivity.menuActivity(
          bundle.bundleIdentifier, preference: sandboxActivity)
      }
      lastUsed = AppActivity.date(
        bundle.bundleIdentifier, lastLaunch: lastUsed,
        name: url.deletingPathExtension().lastPathComponent)
      if spotlightLaunch == .distantPast, !menuBarApp,
        let activity = AppActivity.cacheDate(names: [
          url.deletingPathExtension().lastPathComponent,
          bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "",
        ])
      {
        lastUsed = max(lastUsed, activity)
      }
      intelOnly = AppActivity.intelOnly(
        bundle.executableArchitectures?.map {
          $0.int32Value == CPU_TYPE_X86_64
            ? "x86_64" : $0.int32Value == CPU_TYPE_X86 ? "i386" : "arm"
        } ?? [])
    }
    stamp = before
    parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
    var p: Int32 = 0
    if let reportedBytes {
      bytes = reportedBytes
    } else if group == "Uninstalled App Leftovers" && !before.directory
      && url.pathExtension == "plist"
    {
      var counts = RelatedCounts()
      bytes = relatedFootprint(url.path, &p, { Task.isCancelled ? 1 : 0 }, &counts)
    } else if [
      "Related data", "Group scripts", "Developer data", "Protected Apple data",
      "System App Support", "User Data", "Launch Item",
      "Related preferences",
    ].contains(group) {
      var counts = RelatedCounts()
      bytes = relatedFootprint(url.path, &p, { Task.isCancelled ? 1 : 0 }, &counts)
      relatedCounts = counts
    } else if ["Allow in the background", "Login helper", "Updates Available"].contains(group) {
      bytes = 0
    } else {
      bytes = cleanProgress?.measure(url, partial: &p) ?? footprint(url.path, &p, { Task.isCancelled ? 1 : 0 })
    }
    if group == CleanRules.oldLog, !before.directory {
      var info = stat()
      if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        info.st_ino == before.inode, info.st_dev == before.device, before == Stamp(url) {
        logLength = max(0, info.st_size)
      }
    }
    if group == "Developer caches", url.lastPathComponent == "hosted",
      parent.lastPathComponent == ".pub-cache", Catalog.directory(parent)
    {
      // Global Dart tools are counted in the overview but never added to the action.
      var inventoryPartial: Int32 = 0
      let all = cleanProgress?.measure(parent, partial: &inventoryPartial) ?? footprint(parent.path, &inventoryPartial, { Task.isCancelled ? 1 : 0 })
      if inventoryPartial == 0 && all >= bytes { inventorySize = all }
    }
    partial = p != 0 || incomplete
  }
  func trash(using move: (URL) throws -> Void = { try fm.trashItem(at: $0, resultingItemURL: nil) })
    throws
  {
    try DryRun.requireLive()
    try validateMove()
    try move(url)
  }
  func validateMove() throws {
    if group == DiskReview.largeGroup {
      guard DiskReview.eligible(self), CleanRules.idle(url), DiskReview.eligible(self) else {
        throw CocoaError(.fileWriteNoPermission)
      }
    }
    if group == "Disk", !DiskReview.eligible(self) { throw CocoaError(.fileWriteNoPermission) }
    guard !systemCleanup, group != InstalledTools.group, !vendorUninstall, !reviewOnly,
      group != "Related data" || canIncludeRelated,
      !managedExternally,
      matchesScan,
      url.standardizedFileURL.path == id
        || (group == CleanRules.systemLog && SystemClean.physical(url) == id),
      ![
        home.appendingPathComponent(".Trash").path,
        home.appendingPathComponent("Applications").path,
      ].contains(id),
      !id.hasPrefix(home.appendingPathComponent(".Trash").path + "/"),
      !NSWorkspace.shared.runningApplications.contains(where: {
        ($0.bundleURL?.path ?? "").hasPrefix(id + "/")
      }),
      parent == url.deletingLastPathComponent().resolvingSymlinksInPath(), !partial,
      ![
        home.path, "/", "/private/var/log", "/Library/Developer/CoreSimulator/Caches",
        "/Applications", "/System", "/Users", "/Library",
        home.appendingPathComponent("Library").path, Bundle.main.bundleURL.path,
      ].contains(id),
      !Bundle.main.bundleURL.path.hasPrefix(id + "/"), !home.path.hasPrefix(id + "/"),
      !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.path == id })
    else {
      throw NSError(
        domain: "Lykos", code: 1,
        userInfo: [
          NSLocalizedDescriptionKey:
            "Changed, protected, running or unreadable. Rescan before trying again."
        ])
    }

    if [CleanRules.gradle, CleanRules.distribution].contains(group),
      CleanRules.gradleBusy()
        || !CleanRules.developer(home).contains(where: { $0.0.path == id && $0.1 == group })
    {
      throw CocoaError(
        .fileWriteNoPermission,
        userInfo: [
          NSLocalizedDescriptionKey:
            "Gradle is running or this cache is no longer eligible. Quit Gradle and scan again."
        ])
    }
    if group == "Codex Old Version" || group == "Codex Runtime Install" {
      let processes = command("/bin/ps", ["-axo", "comm="])
      guard processes.0, !processes.1.contains(id + "/"),
        group != "Codex Old Version" || Catalog.superseded(url),
        group != "Codex Runtime Install" || (Catalog.runtimeInstaller(url) && CleanRules.idle(url))
      else {
        throw CocoaError(
          .fileWriteNoPermission,
          userInfo: [NSLocalizedDescriptionKey: "Active or changed runtime. Rescan first."])
      }
    }
    if group == Repairs.corrupt {
      let domain = url.deletingPathExtension().lastPathComponent
      guard Repairs.malformed(url),
        NSRunningApplication.runningApplications(withBundleIdentifier: domain).isEmpty,
        CleanRules.idle(url)
      else { throw CocoaError(.fileWriteNoPermission) }
    }
    if (group == Repairs.broken && !Repairs.missingTarget(url))
      || (group == Repairs.saved && !Repairs.oldState(url))
    {
      throw CocoaError(.fileReadUnknown)
    }
    if [
      "Browser cache", CleanRules.gradle, CleanRules.distribution, CleanRules.brew,
      CleanRules.codexTemp,
      CleanRules.oldLog, CleanRules.update, "Developer caches",
    ].contains(group) {
      guard CleanRules.idle(url) else {
        throw CocoaError(
          .fileWriteNoPermission,
          userInfo: [NSLocalizedDescriptionKey: "Files are open or could not be checked."])
      }
    }
    if group == CleanRules.npmLog {
      guard CleanRules.npmDebugLog(url), CleanRules.idle(url) else {
        throw CocoaError(.fileWriteNoPermission)
      }
    }
    if group == "Application caches" &&
      ["com.google.googleupdater", "com.oracle.java.java-updater"].contains(name.lowercased()) {
      guard CleanRules.updaterDatabase(url), CleanRules.idle(url) else {
        throw CocoaError(.fileWriteNoPermission)
      }
    }
    if group == CleanRules.assetCache && (!CleanRules.knownAssets(url) || !CleanRules.idle(url)) {
      throw CocoaError(.fileWriteNoPermission)
    }
    if group == CleanRules.oldLog &&
      (CleanRules.diagnosticFolder(parent) || !CleanRules.regular(url, age: CleanRules.historyAge)) {
      throw CocoaError(.fileReadUnknown)
    }
    if group == CleanRules.systemLog {
      guard CleanRules.rotatedSystemLog(url), CleanRules.idle(url) else {
        throw CocoaError(.fileWriteNoPermission)
      }
    }
    try AIScan.revalidate(self)
    if aiRetention != nil { try AIRetention.validate(self) }
    guard matchesScan else { throw CocoaError(.fileReadUnknown) }
    if group == OrphanService.group && (!OrphanService.verified(url) || !matchesScan) {
      throw CocoaError(.fileReadUnknown)
    }
    if group == SystemTrash.group && (!SystemTrash.verified(url) || !matchesScan) {
      throw CocoaError(.fileReadUnknown)
    }
    if group == SystemClean.installerGroup && (!SystemClean.verifiedInstaller(url) || !matchesScan) {
      throw CocoaError(.fileReadUnknown)
    }
    if group == Scan.sharedCache && !Scan.sharedCandidate(url) {
      throw CocoaError(.fileReadUnknown)
    }
  }
  func recycle() async throws {
    try DryRun.requireLive()
    try await Task.detached(priority: .userInitiated) { try validateMove() }.value
    guard matchesScan, group != OrphanService.group || OrphanService.matchesReview(url, stamp)
    else { throw CocoaError(.fileReadUnknown) }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      NSWorkspace.shared.recycle([url]) { moved, error in
        if moved[self.url] != nil {
          continuation.resume()
        } else {
          continuation.resume(throwing: error ?? CocoaError(.fileWriteNoPermission))
        }
      }
    }
  }
}
enum Scan {
  static let sharedCache = "Shared simulator caches"
  static let simulator = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Caches")
  static func sharedCandidate(_ url: URL, root: URL = simulator) -> Bool {
    guard url.lastPathComponent == "dyld", url.deletingLastPathComponent().path == root.path,
      Catalog.directory(url),
      url.resolvingSymlinksInPath().path == url.path,
      let stamp = Stamp(url), !url.lastPathComponent.hasPrefix("."),
      Date().timeIntervalSince1970 - Double(stamp.seconds) > 90 * 86400
    else { return false }
    let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
    guard !running.contains("com.apple.iphonesimulator"), !running.contains("com.apple.dt.Xcode")
    else { return false }
    return SystemClean.noProcesses("Simulator|launchd_sim") && unusedSimulatorData(url)
  }
  static func unusedSimulatorData(_ url: URL) -> Bool {
    let valid = autoreleasepool { () -> Bool in
      var complete = true
      guard
        let contents = fm.enumerator(
          at: url, includingPropertiesForKeys: nil,
          errorHandler: { _, _ in
            complete = false
            return false
          })
      else { return false }
      var hasCache = false
      for case let entry as URL in contents {
        guard !Task.isCancelled, let s = Stamp(entry),
          Date().timeIntervalSince1970 - Double(s.seconds) > 90 * 86400
        else { return false }
        if s.directory { continue }
        let name = entry.lastPathComponent
        if name.hasPrefix("dyld_sim_shared_cache_") {
          hasCache = true
        } else if ![
          "update_dyld_sim_shared_cache-stdout.txt", "update_dyld_sim_shared_cache-stderr.txt",
        ].contains(name) {
          return false
        }
      }
      return complete && hasCache
    }
    guard valid else { return false }
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    process.arguments = ["-nP", "-Fp", "+D", url.path]
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return false }
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 1 && output.isEmpty
  }
  static func aiTargets(_ root: URL, includeHistory: Bool = true, progress: CleanProgress? = nil)
    -> [(URL, String)]
  {
    let folders = [
      "Library/Caches", "Library/Application Support/Code/User/globalStorage",
      "Library/Application Support/Cursor", "Library/Application Support/Claude",
      "Library/Application Support/com.openai.chat", "Library/Application Support/Codex",
      "Library/Application Support/Code",
    ]
    var list = [(URL, String)]()
    for folder in folders {
      let base = root.appendingPathComponent(folder)
      guard Catalog.directory(base) else { continue }
      for url in children(base) where !url.lastPathComponent.hasPrefix(".") {
        if Task.isCancelled { return [] }
        progress?.visit(url)
        let name = url.lastPathComponent.lowercased()
        let matches =
          folder == "Library/Caches"
          ? [
            "com.openai.", "com.anthropic.", "com.todesktop.230313mzl4w4u92", "claude", "cursor",
            "ollama", "huggingface",
          ].contains(where: name.hasPrefix)
          : [
            "cache", "code cache", "gpucache", "dawncache", "shadercache", "gpupersistentcache",
            "graphitedawncache", "dawnwebgpucache",
          ].contains(name)
        if matches { list.append((url, "AI caches")) }
      }
    }
    list += Catalog.codex(root, includeHistory: includeHistory)
    for key in [".codex/cache", ".codex/tmp", ".cache/claude", ".cache/codex"] {
      let url = root.appendingPathComponent(key)
      if Stamp(url)?.directory == true && url.resolvingSymlinksInPath().path == url.path {
        list.append((url, "AI caches"))
      }
    }
    return list
  }
  static func apps() -> [(URL, String)] {
    [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")].flatMap {
      base in
      children(base).flatMap { u -> [URL] in
        if u.pathExtension == "app" { return [u] }
        if Catalog.directory(u) && !u.lastPathComponent.hasPrefix(".")
          && (u.pathExtension.isEmpty || u.pathExtension == "localized"
            || u.pathExtension.allSatisfy({ $0.isNumber }))
        {
          return children(u).filter { $0.pathExtension == "app" }
        }
        return []
      }
    }.filter { $0.path != Bundle.main.bundleURL.path && Catalog.directory($0) }.map {
      ($0, "Applications")
    }
  }
  static func sandboxLocations(_ item: Item, identifier: String, root: URL) -> [Item] {
    let extensions = item.url.appendingPathComponent("Contents/PlugIns")
    var identifiers = Set([identifier])
    if Catalog.directory(extensions) {
      for plugin in children(extensions) where plugin.pathExtension == "appex" {
        let plist = plugin.appendingPathComponent("Contents/Info.plist")
        guard Catalog.directory(plugin), Stamp(plist)?.directory == false,
          Catalog.canonical(plist.resolvingSymlinksInPath()) == Catalog.canonical(plist),
          let values = NSDictionary(contentsOf: plist),
          let child = values["CFBundleIdentifier"] as? String,
          child.hasPrefix(identifier + ".")
            || (identifier == "com.apple.dt.Xcode" && child.hasPrefix("com.apple.dt.")),
          child.range(of: #"^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+$"#, options: .regularExpression)
            != nil
        else { continue }
        identifiers.insert(child)
      }
    }
    var matches = [Item]()
    for folder in ["Containers", "Application Scripts"] {
      for name in identifiers.sorted() {
        let url = root.appendingPathComponent("Library/" + folder + "/" + name)
        guard Catalog.directory(url) else { continue }
        // A container can hold documents. Only inspect its directory entry.
        if folder == "Containers" {
          if let location = Item(url, "Protected container", reportedBytes: 0) {
            matches.append(location)
          }
        } else if let location = Item(
          url, identifier.hasPrefix("com.apple.") ? "Protected Apple data" : "Related data")
        {
          matches.append(location)
        }
      }
    }
    return matches
  }
  static func otherOwner(_ path: String, registered: [URL]) -> Bool {
    registered.contains { candidate in
      guard candidate.path != path, !candidate.pathComponents.contains(".Trash"),
        !candidate.pathComponents.contains(".Trashes") else { return false }
      var entry = stat()
      return lstat(candidate.path, &entry) == 0 || errno != ENOENT
    }
  }
  static func sharesIdentifier(_ item: Item, with applications: [URL]) -> Bool {
    guard let id = item.bundleID else { return false }
    return applications.contains { $0.path != item.id && Bundle(url: $0)?.bundleIdentifier == id }
  }
  static func extras(
    _ item: Item, root: URL = home, inventory: [URL]? = nil, systemBase: URL? = nil
  ) -> [Item] {
    guard let id = item.bundleID, id.contains("."),
      id.range(of: "^[A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+)+$", options: .regularExpression) != nil
    else { return [] }
    let shared = sharesIdentifier(item, with: inventory ?? (root == home ? apps().map(\.0) : []))
    func protect(_ entries: [Item]) -> [Item] {
      guard shared else { return entries }
      return entries.compactMap { row in
        guard row.group == "Related data" else { return row }
        guard var locked = Item(row.url, "Shared app data", reportedBytes: row.bytes,
          incomplete: row.partial), locked.stamp == row.stamp else { return nil }
        locked.relatedLabel = row.relatedLabel
        locked.relatedCounts = row.relatedCounts
        return locked
      }
    }
    var sandbox = sandboxLocations(item, identifier: id, root: root)
    let groups = AppLocations.sharedLocations(
      AppLocations.appSpecificGroups(AppLocations.applicationGroups(item.url), for: id), root: root)
    let groupPaths = Set(groups.map(\.id))
    sandbox.removeAll { groupPaths.contains($0.id) }
    sandbox += groups
    let base =
      systemBase ?? (root == home ? URL(fileURLWithPath: "/Library/Application Support") : nil)
    let system = base.map { systemSupport(item, base: $0) } ?? []
    let apple = id.hasPrefix("com.apple.")
    var paths = [
      "Caches/" + id, "HTTPStorages/" + id, "WebKit/" + id, "Preferences/" + id + ".plist",
      "Cookies/" + id + ".binarycookies", "HTTPStorages/" + id + ".binarycookies",
      "Caches/" + id + ".ShipIt",
      "Saved Application State/" + id + ".savedState", "Application Support/" + id, "Logs/" + id,
    ].map { root.appendingPathComponent("Library/" + $0) }
    var temporaryCache: URL?
    if root == home {
      var path = [CChar](repeating: 0, count: Int(PATH_MAX))
      let length = confstr(_CS_DARWIN_USER_CACHE_DIR, &path, path.count)
      if length > 1 && length <= path.count {
        let cache = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
        if cache.lastPathComponent == "C",
          cache.path.hasPrefix("/var/folders/") || cache.path.hasPrefix("/private/var/folders/")
        {
          temporaryCache = cache
          paths.insert(cache.appendingPathComponent(id), at: 0)
        }
      }
    }
    let directPaths = Set(paths.map(\.path))
    if id == "com.apple.dt.Xcode" {
      // Companion services use identifiers outside the main app's namespace.
      for relative in [
        "HTTPStorages/" + id + ".ITunesSoftwareService",
        "Caches/" + id + ".ITunesSoftwareService",
        "Preferences/com.apple.dt.SKAgent.plist", "Application Support/Xcode",
      ] {
        paths.append(root.appendingPathComponent("Library/" + relative))
      }
      if let base {
        paths.append(
          base.deletingLastPathComponent().appendingPathComponent("Preferences/" + id + ".plist"))
      }
    }
    var matches = paths.compactMap { url in
      CleanRules.canonical(url) ? Item(url, apple ? "Protected Apple data" : "Related data") : nil
    }
    if apple {
      matches.sort { lhs, rhs in
        let direct = directPaths.contains(lhs.id)
        if direct != directPaths.contains(rhs.id) { return direct }
        return lhs.bytes > rhs.bytes
      }
      return matches + sandbox + system
    }
    // These locations can contain VMs, shared state or startup configuration.
    // Display only known paths and never include them in a removal operation.
    if id == "org.virtualbox.app.VirtualBox" {
      for (relative, group) in [
        ("LaunchAgents/org.virtualbox.vboxwebsrv.plist", "Launch Item"),
        ("VirtualBox", "User Data"),
        ("Preferences/org.virtualbox.app.VirtualBoxVM.plist", "Related preferences"),
      ] {
        let url = root.appendingPathComponent("Library/" + relative)
        guard Catalog.canonical(url.resolvingSymlinksInPath()) == Catalog.canonical(url),
          let row = Item(url, group)
        else { continue }
        matches.append(row)
      }
    }
    matches += AppAgent.related(item.url, id: id, root: root)
    let supplemental = AppLocations.developerFiles(id, root: root, temporaryCache: temporaryCache)
    var seen = Set<String>()
    return protect((sandbox + matches + supplemental + system).filter { seen.insert($0.id).inserted })
  }
  static func systemSupport(_ item: Item, base: URL) -> [Item] {
    let name = item.url.deletingPathExtension().lastPathComponent
    let candidates = Set([name, name.replacingOccurrences(of: " ", with: ""), item.bundleID ?? ""])
    return candidates.sorted().compactMap { component in
      guard component.count >= 4, !component.contains("/"), !component.hasPrefix(".") else {
        return nil
      }
      let folder = base.appendingPathComponent(component)
      guard Catalog.directory(folder) else {
        return nil
      }
      return Item(folder, "System App Support")
    }
  }
}
@MainActor final class Store: ObservableObject {
  @Published var rows = [Item]()
  @Published var reviewState = ReviewState()
  @Published private(set) var previousScan: ScanSummary?
  private let summaryKind: ScanSummary.Kind?
  var previewCategory: String {
    if summaryKind == .ai { return "AI Cleanup" }
    return summaryKind?.rawValue ?? "Cleanup"
  }
  private let liveDefaults: UserDefaults
  var summaryDefaults: UserDefaults { DryRun.active ? PreviewDefaults.shared : liveDefaults }
  init(summaryKind: ScanSummary.Kind? = nil, defaults: UserDefaults = .standard) {
    self.summaryKind = summaryKind
    self.liveDefaults = defaults
    previousScan = summaryKind.flatMap { ScanSummary.read($0, from: defaults) }
  }
  func forgetScan() {
    guard let summaryKind else { return }
    summaryDefaults.removeObject(forKey: summaryKind.key)
    previousScan = nil
  }
  func openCleanup(_ kind: ScanSummary.Kind, directory: URL = home) {
    if scanned {
      review = true
    } else {
      scan(kind.rawValue, directory, openReview: true)
    }
  }
  @Published var packages = [PackageUpdate]()
  @Published var packagesExpanded = false
  @Published var upgradingPackages = false
  @Published var packageWarning = ""
  @Published var updateSelection = UpdateSelection()
  @Published var pendingStoreUpdates = Set<String>()
  func reconcileStoreUpdates() {
    guard !busy, !pendingStoreUpdates.isEmpty else { return }
    for index in rows.indices where pendingStoreUpdates.contains(rows[index].id) {
      let old = rows[index]
      guard let release = old.release, let version = Item.readVersion(old.url),
        version != old.version, var fresh = Item(old.url, old.group, reportedBytes: old.bytes),
        fresh.fromStore, fresh.bundleID == old.bundleID
      else { continue }
      fresh.resolveUpdate(release)
      Operations.record(fresh.updateStatus == "Up to Date"
        ? "App Store version verified" : "App Store version changed, check for remaining updates")
      rows[index] = fresh
      if fresh.release == nil {
        pendingStoreUpdates.remove(old.id)
        updateSelection.ids.remove(old.id)
      }
    }
  }
  var relatedScans = [String: Task<Void, Never>]()
  @Published var related = [String: [Item]]()
  @Published var completedAt: Date?
  @Published var recordsDate: Date?
  @Published var selection = Set<String>()
  @Published var busy = false
  @Published var progress = ""
  private var cleanScanID: UUID?
  @Published private(set) var cleanBytes: Int64 = 0
  @Published var message = ""
  @Published var review = false
  @Published var scanned = false
  @Published var folder = home
  var diskAppFiles = [LargeFile]()
  @Published var largeFiles = [LargeFile]()
  // Keep expansion across tab changes and revisiting a folder in this window.
  @Published var expandedDiskFolders = Set<String>()
  var diskScanID = UUID()
  @Published var diskFailure: String?
  @Published var missingDiskRoots = false
  var incompleteDisk: Bool { missingDiskRoots || rows.contains(where: \.partial) }
  var diskPending = [String: Item]()
  var diskResolvedRoots = [Item]()
  var wholeDiskSnapshot: WholeDiskSnapshot?
  @Published var diskBaseline: DiskBaseline?
  @Published var diskParentSize: Int64?
  @Published var mapView = false
  @Published var diskSelecting = false
  var worker: Task<Void, Never>?
  var chosen: [Item] {
    guard !largeFiles.isEmpty else { return rows.filter { selection.contains($0.id) } }
    let ids = DiskReview.normalized(selection)
    return diskReviewRows.filter { ids.contains($0.id) }
  }
  var total: Int64 { rows.reduce(0) { $0 + $1.bytes } }
  func stop() {
    guard !removing && !upgradingPackages else { return }
    worker?.cancel()
    cleanScanID = nil
    cleanBytes = 0
    diskScanID = UUID()
    missingDiskRoots = false
    diskFailure = nil
    diskPending = [:]
    diskResolvedRoots = []
    largeFiles = []
    cancelRelatedScans()
    related = [:]
    completedAt = nil
    busy = false
    progress = ""
    scanned = false
    reviewState = ReviewState()
    rows = []
    updateSelection = UpdateSelection()
    pendingStoreUpdates.removeAll()
    packages = []
    packageWarning = ""
    selection = []
    review = false
  }
  func scan(
    _ kind: String, _ directory: URL = home, loadRecords: Bool = false, openReview: Bool = false
  ) {
    guard !removing && !upgradingPackages else { return }
    if kind == "Analyze", scanned, folder.path == directory.path, !rows.isEmpty {
      guard !busy else { return }
      selection = []
      message = ""
      busy = true
      progress = "Refining " + directory.path
      expandedDiskFolders.remove(directory.path)
      startDisk(directory, refreshing: true)
      return
    }
    if kind == "Analyze" {
      let parent = rows.first { $0.id == directory.path && $0.group == "Disk" && $0.diskBytes > 0 }
      diskParentSize = directory.path == home.path && (folder.path == "/" || folder.path == DiskCollector.users.path)
        ? parent?.diskBytes : DiskParentEstimates.read(directory)
    }
    stop()
    busy = true
    progress = "Preparing scan…"
    folder = directory
    message = ""
    uninstallReport = ""
    if kind == "Analyze" {
      startDisk(directory)
      return
    }
    let extended = UserDefaults.standard.bool(forKey: "extendedScan")
    let scanID = UUID()
    let reporter: CleanProgress?
    if kind == "Clean" {
      cleanScanID = scanID
      let clean = CleanProgress { [weak self] detail, bytes in
        DispatchQueue.main.async { [weak self] in
          guard let self, self.cleanScanID == scanID else { return }
          self.progress = detail
          self.cleanBytes = bytes
        }
      }
      reporter = clean
      progress = localized("Looking for caches")
    } else {
      reporter = nil
    }
    worker = Task.detached(priority: .utility) {
      var appleErrors = 0
      var appleRecords = [String: Release]()
      var storeCandidates = Set<String>()
      let appleLookup = UserDefaults.standard.bool(forKey: "appleLookup")
      var targets = [(URL, String)]()
      var releases = [String: Release]()
      var discontinued = [String: String]()
      var startup = [BackgroundApp]()
      var overrides = [String: Bool]()
      var services = [String: ServiceInfo]()
      switch kind {
      case "Apps", "Uninstall": targets = Scan.apps()
      case "Updates":
        do {
          (releases, discontinued) = try await Release.fetch()
        } catch {
          let reason = error.localizedDescription
          await MainActor.run { if !Task.isCancelled { self.message = reason } }
        }
        guard !Task.isCancelled else { return }
        let packages = try? PackageUpdate.scan(codex: releases["cli:codex"]?.version)
        await MainActor.run {
          guard !Task.isCancelled else { return }
          self.packages = packages ?? []
          if packages == nil {
            self.packageWarning = "Could not check Homebrew packages. Refresh to retry."
          }
        }
        targets = UpdateScanData.targets(Scan.apps())
      case "Startup":
        var snapshot = StartupSnapshot.read()
        var warning = ""
        if loadRecords {
          let result = command("/usr/bin/sfltool", ["dumpbtm"])
          guard !Task.isCancelled else { return }
          let loaded = result.0 ? BackgroundApp.parse(result.1) : []
          if !loaded.isEmpty {
            let value = StartupScanData.snapshot(
              checked: Date(), entries: loaded.map { ($0, StartupIdentity.metadata($0.url).identity) })
            snapshot = value
            do { if !DryRun.active { try value.save() } } catch { warning = "Could not save the background app list." }
          } else {
            warning = StartupScanData.refreshWarning(hasSnapshot: snapshot != nil)
          }
        }
        let installed = Scan.apps().map { $0.0 }
        let data = StartupScanData(snapshot: snapshot, registrations: snapshot?.apps ?? [])
        let checked = data.checked
        startup = data.needsHistory
          ? data.supplemented(by: StartupSnapshot.historicalApps(installed: Set(installed.map(\.path))))
          : data.registrations
        let notice = warning
        await MainActor.run {
          guard !Task.isCancelled else { return }
          self.recordsDate = checked
          self.message = notice
          self.progress = "Checking background services…"
        }
        overrides = LaunchAgent.settings() ?? [:]
        targets = StartupScanData.targets(startup, bundled: startup.isEmpty ? BackgroundApp.bundled(installed) : [])
        services = ServiceInfo.inventory(apps: installed)
        targets.append(contentsOf: StartupScanData.serviceTargets(services))
      case "Clean":
        guard let reporter else { return }
        let plan = CleanPlan(root: directory, extended: extended)
        let result = await plan.run(progress: reporter)
        guard !Task.isCancelled else { return }
        await MainActor.run {
          guard !Task.isCancelled, self.cleanScanID == scanID else { return }
          self.rows = result
        }
      case "AI":
        targets = Scan.aiTargets(directory, includeHistory: false)
        targets += AIScan.candidates(directory, inventory: true)
      default: break
      }
      if kind == "Uninstall", let prefix = PackageUpdate.prefix {
        let tools = InstalledTools.scan(prefix: prefix)
        await MainActor.run { if !Task.isCancelled { self.rows.append(contentsOf: tools) } }
      }
      if kind == "Uninstall" || kind == "Apps" {
        let total = targets.count
        await AppInventoryScan.measure(targets.map { $0.0 }) { rows, count in
          guard !Task.isCancelled else { return }
          self.rows.append(contentsOf: rows)
          self.progress = "\(count) of \(total)"
        }
        guard !Task.isCancelled else { return }
        targets.removeAll()
      }
      var inactive = kind == "AI" ? AIRetention.inactive(directory) : []
      if kind == "AI" {
        for (file, group) in targets where group == AIScan.codex {
          if let id = AIScan.rolloutID(file.lastPathComponent) { inactive.remove(id) }
        }
      }

      let history = kind == "AI" ? AIScan.historySizes(directory) : [:]
      var batch = [Item]()
      var last = Date.distantPast
      for (i, pair) in targets.enumerated() {
        if Task.isCancelled { return }
        if var row = Item(pair.0, pair.1) {
          if kind == "AI" {
            row.chatStorage = AIScan.chatStorage(row, index: history)
            row.aiRetention = AIRetention.assess(row, inactive: inactive)
          }
          if kind == "Updates" {
            var available = UpdateScanData.available(
              for: row.url, releases: releases, userApplications: home.appendingPathComponent("Applications"))
            if appleLookup, row.fromStore, let id = row.bundleID {
              do { available = try await Release.lookupApple(id) } catch {
                available = nil
                appleErrors += 1
              }
              row.resolveStoreLookup(available)
              if let available { appleRecords[id] = available }
              if row.release != nil { storeCandidates.insert(id) }
            } else {
              row.resolveUpdate(row.fromStore ? nil : available, discontinued: discontinued)
            }
            batch.append(row)
          } else if kind == "Startup" {
            row = StartupScanData.project(row, service: services[row.id], registrations: startup)
            if row.app { row.startupPublisher = StartupIdentity.metadata(row.url).publisher }
            if row.group == "Allow in the background", !row.registrationNeedsRefresh,
              let helper = LaunchAgent.loginHelper(row.url, overrides: overrides)
            {
              row.loginLabel = helper
              row.allowed = overrides[helper] == false
            }
            batch.append(row)
          } else if row.bytes > 0 || kind == "Analyze" || row.app {
            batch.append(row)
          }
        }
        if Date().timeIntervalSince(last) > 0.25 || i == targets.count - 1 {
          let items = batch
          let info =
            kind == "AI"
            ? (pair.0.path as NSString).abbreviatingWithTildeInPath + " · \(i+1) / \(targets.count)"
            : "\(i+1) of \(targets.count)  ·  \(pair.0.lastPathComponent)"
          await MainActor.run {
            guard !Task.isCancelled else { return }
            self.rows.append(contentsOf: items)
            self.progress = info
          }
          batch = []
          last = Date()
        }
      }
      let catalog = await Release.checkAppleProducts(appleRecords)
      let candidates = UpdateScanData.candidates(
        originals: appleRecords, catalog: catalog, selected: storeCandidates)
      let pages = await Release.checkMacPages(candidates)
      let refreshed = UpdateScanData.refreshed(catalog: catalog, pages: pages)
      let failedLookups = appleErrors
      await MainActor.run {
        guard !Task.isCancelled else { return }
        if !refreshed.isEmpty {
          for index in self.rows.indices {
            guard self.rows[index].fromStore, let id = self.rows[index].bundleID,
              let update = refreshed[id]
            else { continue }
            self.rows[index].resolveStoreLookup(update)
          }
        }
        if failedLookups > 0 {
          self.message += " Unable to check \(failedLookups) App Store versions."
        }
        self.completedAt = Date()
        if kind == "Clean" {
          self.rows.sort(by: CleanCluster.before)
        } else {
          self.rows.sort { $0.bytes > $1.bytes }
        }
        if kind == "Clean" || kind == "AI" {
          let running = Set(
            NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
          let candidates =
            kind == "AI"
            ? self.rows.filter { AIReviewGroup.classify($0) != .additional && $0.aiRetention?.locked != true } : self.rows
          self.selection = CleanupSelection.recommended(candidates, running: running)
          if let summaryKind = self.summaryKind, summaryKind.rawValue == kind, directory == home {
            let summary = ScanSummary(summaryKind, rows: self.rows)
            summary.save(to: self.summaryDefaults)
            if !DryRun.active { self.previousScan = summary }
          }
          if kind == "AI" || openReview { self.review = true }
        }
        self.cleanScanID = nil
        if reporter != nil {
          self.progress = ""
          self.cleanBytes = 0
        }
        self.busy = false
        self.scanned = true
      }
      if kind == "Updates" {
        for (url, _) in targets {
          guard !Task.isCancelled else { return }
          var partial: Int32 = 0
          let bytes = footprint(url.path, &partial, { Task.isCancelled ? 1 : 0 })
          guard partial == 0 else { continue }
          await MainActor.run {
            if !Task.isCancelled, let index = self.rows.firstIndex(where: { $0.id == url.path }) {
              self.rows[index].measuredAppSize = bytes
            }
          }
        }
      }
    }
  }
  @Published var uninstallReport = ""
  @Published var removing = false
  @Published private(set) var cleaningPath: String?
  @Published private(set) var stoppingRemoval = false
  @Published private(set) var removalProgress = 0
  @Published private(set) var removalTotal = 0
  func stopAfterCurrentRemoval() {
    if removing { stoppingRemoval = true }
  }
  private var removalStopped: Bool { stoppingRemoval || Task.isCancelled }
  struct ReviewedTarget: Equatable {
    let path: String, group: String, stamp: Stamp
    let uninstallMetadata: Stamp?
    let token: UUID?
    init(_ row: Item) {
      token = row.cleanTicket?.token
      path = row.id; group = row.group; stamp = row.stamp
      uninstallMetadata = row.uninstallMetadata
    }
  }
  #if TESTING
    // Tests must supply a disposable destination to exercise the confirmed move loop.
    var fixtureJournal: RemovalJournal?
    var fixtureMove: ((URL) throws -> Void)?
  #endif
  private func transferReviewed(_ item: Item) async throws {
    #if TESTING
      guard let fixtureMove else { throw CocoaError(.fileWriteNoPermission) }
      try item.trash(using: fixtureMove)
    #else
      if item.group == OrphanService.group || item.group == "Applications" || item.group == SystemTrash.group || item.group == SystemClean.installerGroup || item.group == Scan.sharedCache
        || item.group == CleanRules.systemLog {
        try await item.recycle()
      } else {
        try await Task.detached(priority: .userInitiated) { try item.trash() }.value
      }
    #endif
  }
  func remove(
    quit: Bool, permanent: Set<String> = [], confirmHomebrew: Bool = false,
    confirmedRuntimes: Set<UUID> = [], reviewed: [ReviewedTarget]? = nil,
    confirmSystem: Bool = false, confirmOrphans: Bool = false
  ) async {
    if previewRemoval(permanent) { return }
    guard !removing, !busy, !sizingSelection, !hasProtectedSelection else { return }
    let confirmed = chosen
    guard !confirmed.isEmpty else { return }
    if confirmed.contains(where: { $0.group == OrphanService.group }),
      summaryKind != .clean || !confirmOrphans || reviewed == nil {
      message = "Review the orphaned service files before moving them to Trash."
      return
    }
    if let reviewed, reviewed != confirmed.map(ReviewedTarget.init) {
      message = localized("Stopped because an item changed or was unavailable.")
      return
    }
    guard !Task.isCancelled else { return }
    removalTotal = confirmed.count
    removalProgress = 0
    removing = true
    let operation = ActiveOperations.begin()
    defer {
      ActiveOperations.finish(operation)
      cleaningPath = nil
      removing = false
      stoppingRemoval = false
    }
    guard !confirmed.contains(where: \.vendorUninstall) else {
      message = "Use TeamViewer’s official uninstaller."
      return
    }
    let runtimes = confirmed.filter { $0.group == CleanRules.runtime }
    guard
      runtimes.allSatisfy({ row in
        guard row.selectableRuntime, let runtime = row.runtime else { return false }
        return confirmedRuntimes.contains(runtime.identifier) && !row.partial
          && !Exclusions.covers(row.id)
      })
    else {
      message = "Review the selected simulator runtimes before removing them."
      return
    }
    // Keep the completion prefix in the same order as the two authorization paths.
    let system = confirmed.filter { $0.systemCleanup && $0.cleanTicket == nil }
      + confirmed.filter { $0.systemCleanup && $0.cleanTicket != nil }
    if !system.isEmpty {
      guard summaryKind == .clean, confirmSystem, reviewed != nil,
        !removalStopped, system.allSatisfy({ !Exclusions.covers($0.id) && !$0.partial }),
        !confirmed.contains(where: { $0.group == InstalledTools.group || $0.group == "Applications" })
      else {
        message = "Review the system files and confirm permanent deletion."
        return
      }
      cleaningPath = SystemClean.group
      let (count, failure) = await Task.detached(priority: .userInitiated) {
        await SystemClean.execute(system)
      }.value
      if count > 0 {
        forgetScan()
        let removed = Set(system.prefix(count).map(\.id))
        for item in system.prefix(count) {
          CleanupHistory.record(item, cleanup: true, permanent: true, defaults: summaryDefaults)
        }
        rows.removeAll { removed.contains($0.id) }
        selection.subtract(removed)
        removalProgress += count
      }
      if let failure {
        message = "Removed \(count) of \(system.count) system files. " + failure
        return
      }
    }
    let tools = confirmed.filter { $0.group == InstalledTools.group }
    if !tools.isEmpty {
      guard confirmHomebrew else { return }
      do {
        try await Task.detached(priority: .userInitiated) { try InstalledTools.uninstall(tools) }
          .value
        let removed = Set(tools.map(\.id))
        removalProgress += removed.count
        selection.subtract(removed)
        rows.removeAll { removed.contains($0.id) }
      } catch {
        message =
          "Homebrew could not complete the uninstall. Refresh to check installed tools. Other selected items were left alone."
        return
      }
    }
    let apps = confirmed.filter { $0.group == "Applications" }
    let inventory: [URL]
    if apps.isEmpty { inventory = [] }
    else { inventory = await Task.detached(priority: .userInitiated) { Scan.apps().map(\.0) }.value }
    // Capture identities while the reviewed bundles still exist. A replacement
    // can be installed under a different name between the two transfers.
    var ownerIDs = [String: String]()
    for app in apps { ownerIDs[app.id] = app.bundleID }
    let sharedOwners = Set(apps.filter { Scan.sharesIdentifier($0, with: inventory) }.map(\.id))
    let items =
      apps + confirmed.filter {
        !$0.systemCleanup && $0.group != "Applications" && $0.group != CleanRules.runtime && $0.group != InstalledTools.group
      }
    #if TESTING
      let journal = apps.isEmpty ? nil : fixtureJournal
    #else
      let journal = apps.isEmpty ? nil : RemovalJournal.live
    #endif
    if let journal {
      guard reviewed != nil, permanent.isEmpty else {
        message = "Review the uninstall selection first."
        return
      }
      do { try journal.begin(items) } catch {
        message = journal.pending ? "Review the interrupted uninstall first." : error.localizedDescription
        return
      }
    }
    var moved = Set<String>()
    if quit && !removalStopped {
      let running = NSWorkspace.shared.runningApplications.filter { app in
        apps.contains { $0.id == app.bundleURL?.path } && app.processIdentifier != getpid()
      }
      for app in running { app.terminate() }
      for _ in 0..<80 {
        if removalStopped || running.allSatisfy({ $0.isTerminated }) { break }
        try? await Task.sleep(for: .milliseconds(100))
      }
    }
    var errors = [String]()
    var removedRuntimes = 0
    for item in runtimes {
      if removalStopped { break }
      defer { removalProgress += 1 }
      guard let runtime = item.runtime else { continue }
      if summaryKind == .clean { cleaningPath = (item.id as NSString).abbreviatingWithTildeInPath }
      let result = await Task.detached(priority: .userInitiated) { runtime.remove() }.value
      if result.0 {
        forgetScan()
        rows.removeAll { $0.id == item.id }
        removedRuntimes += 1
        CleanupHistory.record(
          item, cleanup: summaryKind != nil, permanent: true, defaults: summaryDefaults)
      } else {
        errors.append(runtime.title + " — " + result.1)
      }
    }
    var erased = 0
    var rescanDisk = false
    var done = 0
    for item in items {
      if removalStopped { break }
      defer { removalProgress += 1 }
      do {
        if !["Disk", "Applications", "Related data"].contains(item.group)
          && Exclusions.covers(item.id)
        {
          throw CocoaError(
            .fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "Excluded from cleaning."]
          )
        }
        if item.group != "Disk" && !item.app
          && item.held(
            by: Set(
              NSWorkspace.shared.runningApplications.compactMap {
                $0.bundleIdentifier?.lowercased()
              }))
        {
          throw CocoaError(
            .fileWriteFileExists,
            userInfo: [NSLocalizedDescriptionKey: "In use. Quit the app first."])
        }
        if item.group == "Related data" {
          let owners = related.filter { pair in pair.value.contains { $0.id == item.id } }.keys
          guard !owners.isEmpty,
            owners.allSatisfy({ path in
              guard moved.contains(path), !sharedOwners.contains(path) else { return false }
              if item.relatedLabel == "User startup configuration" {
                guard let owner = ownerIDs[path],
                  AppAgent.belongs(item.url, to: URL(fileURLWithPath: path), id: owner) else { return false }
              }
              if let identifier = ownerIDs[path],
                Scan.otherOwner(path, registered: NSWorkspace.shared.urlsForApplications(
                  withBundleIdentifier: identifier)) { return false }
              // A replacement app may now own the data. Only confirmed absence is safe.
              var entry = stat()
              return lstat(path, &entry) == -1 && errno == ENOENT
            })
          else {
            throw CocoaError(
              .fileWriteNoPermission,
              userInfo: [
                NSLocalizedDescriptionKey: "App removal was not confirmed. Kept related data."
              ])
          }
        }
        if summaryKind == .clean { cleaningPath = (item.id as NSString).abbreviatingWithTildeInPath }
        if permanent.contains(item.id) {
          try await Task.detached(priority: .userInitiated) { try item.eraseCache() }.value
          erased += 1
        } else {
          try await transferReviewed(item)
        }
        if moved.isEmpty { forgetScan() }
        if item.group == "Disk" || item.group == DiskReview.largeGroup {
          if invalidateDiskMove(item) { rescanDisk = true }
        }
        moved.insert(item.id)
        CleanupHistory.record(
          item, cleanup: summaryKind != nil, permanent: permanent.contains(item.id),
          defaults: summaryDefaults)
        rows.removeAll { $0.id == item.id }
        done += 1
      } catch { errors.append(item.name + " — " + error.localizedDescription) }
    }
    if let journal, done == items.count || moved.isEmpty {
      do { try journal.clear() } catch { errors.append(error.localizedDescription) }
    }
    selection = []
    if rescanDisk {
      busy = true
      startDisk(folder, refreshing: true)
    }
    let filesSummary =
      permanent.isEmpty
      ? "Moved \(done) of \(items.count) items to Trash."
      : "Permanently deleted \(erased) caches. Moved \(done-erased) items to Trash."
    let stopped = removalStopped && removalProgress < removalTotal
    let summary =
      (stopped ? localized("Stopped") + " · " : "")
      + (system.isEmpty ? "" : "Permanently removed \(system.count) system files. ")
      + (tools.isEmpty
        ? "" : "Homebrew uninstalled " + tools.map(\.name).joined(separator: ", ") + ". ")
      + (runtimes.isEmpty
        ? "" : "Xcode removed \(removedRuntimes) of \(runtimes.count) simulator runtimes. ")
      + (items.isEmpty ? "" : filesSummary)
    Operations.record(summary + " Errors \(errors.count)")
    let report = ([summary] + errors).joined(separator: "\n")
    if !apps.isEmpty && summaryDefaults.bool(forKey: "quickUninstall") {
      uninstallReport = report
    } else {
      message = report
    }
  }
}
