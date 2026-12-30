import CryptoKit
import Foundation

extension Item {
  var diskBytes: Int64 { inventorySize ?? bytes }
  var diskAmount: String { DiskText.amount(diskBytes, partial: partial) }
}

enum DiskKind: String, CaseIterable {
  case app = "App / installer"
  case folder = "Folder"
  case hidden = "Hidden Folder"
  case archive = "Archive"
  case audio = "Audio"
  case backup = "Backup"
  case data = "Data"
  case design = "Design"
  case developer = "Dev files"
  case image = "Images"
  case video = "Videos"
  case disk = "Disk image"
  case document = "Documents"
  case alias = "Alias"
  case other = "Other"

  static func classify(_ url: URL, directory: Bool) -> Self {
    let ext = url.pathExtension.lowercased()
    if ext == "app" { return .app }
    if directory {
      if ["backupbundle", "backupdb"].contains(ext) { return .backup }
      if ["sparsebundle", "vmwarevm"].contains(ext) { return .disk }
      if ["xcodeproj", "xcworkspace", "playground"].contains(ext) { return .developer }
      return url.lastPathComponent.hasPrefix(".") ? .hidden : .folder
    }
    switch ext {
    case "pkg", "mpkg", "ipa": return .app
    case "dmg", "iso", "img", "sparseimage", "vmdk", "qcow2": return .disk
    case "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "zst", "tgz", "xip": return .archive
    case "mp3", "wav", "flac", "m4a", "aif", "aiff", "aac", "ogg", "opus": return .audio
    case "bak", "backup": return .backup
    case "db", "sqlite", "sqlite3", "csv", "json", "plist", "dat": return .data
    case "psd", "ai", "fig", "sketch", "indd", "xd": return .design
    case "swift", "py", "js", "jsx", "tsx", "html", "css", "c", "cpp", "h", "m", "rs",
      "go", "java", "kt", "sh", "dylib", "o", "class", "jar":
      return .developer
    case "jpg", "jpeg", "png", "gif", "bmp", "heic", "heif", "tiff", "tif", "webp", "svg",
      "avif", "dng", "raw":
      return .image
    case "mov", "mp4", "m4v", "avi", "mkv", "webm", "mpeg", "mpg", "wmv", "ts": return .video
    case "pdf", "doc", "docx", "pages", "key", "numbers", "xls", "xlsx", "ppt", "pptx",
      "txt", "rtf", "md", "epub", "odt":
      return .document
    case "alias": return .alias
    default: return .other
    }
  }
}

struct LargeFile: Identifiable {
  let url: URL, bytes: Int64
  var id: String { url.path }
  let activity: Date?
  let reviewItem: Item?

  init(url: URL, bytes: Int64) {
    self.url = url
    self.bytes = bytes
    reviewItem = url.path.lowercased().contains(".app/") || url.pathExtension.lowercased() == "app"
      ? nil : Item(url, DiskReview.largeGroup, reportedBytes: bytes)
    var info = stat()
    if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
      activity = Self.latestActivity([
        info.st_atimespec.tv_sec, info.st_mtimespec.tv_sec, info.st_ctimespec.tv_sec,
        info.st_birthtimespec.tv_sec,
      ])
    } else {
      activity = nil
    }
  }

  static func latestActivity(_ times: [Int]) -> Date? {
    guard times.count == 4, times.allSatisfy({ $0 > 0 }), let latest = times.max() else {
      return nil
    }
    return Date(timeIntervalSince1970: Double(latest))
  }
  var unused: Bool {
    guard let activity, let cutoff = Calendar.current.date(byAdding: .year, value: -1, to: Date())
    else { return false }
    return activity < cutoff
  }
}
enum DiskReview {
  static let largeGroup = "Largest Files"

  static func eligible(_ item: Item, root: URL = home, exclusions: [String] = Exclusions.paths) -> Bool {
    let path = item.id
    let personal = path.hasPrefix(root.path + "/")
    guard item.bytes > 0, !item.partial, !Exclusions.covers(path, in: exclusions),
      personal || path.hasPrefix("/Applications/"), item.url.standardizedFileURL.path == path,
      !item.url.pathComponents.contains(where: { $0.hasPrefix(".") }),
      path != root.appendingPathComponent("Library").path,
      path != root.appendingPathComponent("Applications").path
    else { return false }
    guard item.group == largeGroup else { return true }
    guard personal, !item.stamp.directory,
      !path.hasPrefix(root.appendingPathComponent("Library").path + "/"),
      !item.url.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }),
      Catalog.canonical(item.parent) == Catalog.canonical(item.url.deletingLastPathComponent()),
      CleanRules.canonical(item.url), item.stamp == Stamp(item.url)
    else { return false }
    var info = stat()
    return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
      && info.st_nlink == 1 && info.st_uid == getuid() && info.st_ino == item.stamp.inode
      && info.st_dev == item.stamp.device && info.st_blocks * 512 == item.bytes
  }

  // A file can be visible under its folder and in Largest Files simultaneously.
  static func normalized(_ ids: Set<String>) -> Set<String> {
    guard ids.count > 1 else { return ids }
    return ids.filter { path in
      var parent = URL(fileURLWithPath: path).deletingLastPathComponent()
      while !parent.path.isEmpty && parent.path != "/" {
        if ids.contains(parent.path) { return false }
        parent.deleteLastPathComponent()
      }
      return true
    }
  }
}

extension Store {
  var diskReviewRows: [Item] {
    guard !largeFiles.isEmpty else { return rows }
    var ids = Set<String>()
    let strict = largeFiles.compactMap(\.reviewItem).filter { ids.insert($0.id).inserted }
    return rows.filter { !ids.contains($0.id) } + strict
  }

  func diskFileEligible(_ item: Item) -> Bool {
    if let direct = rows.first(where: { $0.id == item.id }) {
      guard !direct.partial, direct.stamp == item.stamp, direct.bytes == item.bytes else { return false }
    }
    return DiskReview.eligible(item)
  }

  func invalidateDiskMove(_ item: Item) -> Bool {
    wholeDiskSnapshot = nil
    summaryDefaults.removeObject(forKey: DiskIndex.key)
    largeFiles.removeAll { $0.id == item.id || $0.id.hasPrefix(item.id + "/") }
    let hasParent = rows.contains { item.id.hasPrefix($0.id + "/") }
    if hasParent {
      rows.removeAll { item.id.hasPrefix($0.id + "/") }
      diskParentSize = nil
    }
    return hasParent
  }
}

final class DiskCollector {
  // A task group may finish equal-size entries in any order.
  static func rankedBefore(_ lhs: LargeFile, _ rhs: LargeFile) -> Bool {
    if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
    return lhs.id < rhs.id
  }
  var files = [LargeFile]()
  var appFiles = [LargeFile]()
  func record(_ url: URL, bytes: Int64) {
    guard !url.path.contains("/.Trash/") else { return }
    if url.path.contains(".app/") {
      appFiles.append(LargeFile(url: url, bytes: bytes))
      appFiles.sort(by: DiskCollector.rankedBefore)
      if appFiles.count > 30 { appFiles.removeLast() }
      return
    }
    files.append(LargeFile(url: url, bytes: bytes))
    files.sort(by: DiskCollector.rankedBefore)
    if files.count > 30 { files.removeLast() }
  }
  static func share(_ bytes: Int64, total: Int64) -> String {
    guard total > 0, bytes > 0 else { return "0%" }
    let percent = Int(100 * Double(bytes) / Double(total))
    return percent < 1 ? "<1%" : "\(min(100, percent))%"
  }
  static func overviewRows(_ rows: [Item], expanded: Bool) -> (visible: [Item], small: [Item]) {
    let small = smallGroup(rows, expanded: expanded)
    guard !small.isEmpty else { return (rows, []) }
    return (rows.filter { $0.diskBytes >= 1_000_000 || $0.diskBytes == 0 }, small)
  }
  static func smallGroup(_ rows: [Item], expanded: Bool) -> [Item] {
    guard !expanded, rows.contains(where: { $0.diskBytes >= 1_000_000 }) else { return [] }
    // Keep zero-byte access rows visible in both list and map modes.
    let small = rows.filter { $0.diskBytes > 0 && $0.diskBytes < 1_000_000 }
    return small.count > 1 ? small : []
  }
  private var pass: DiskPass?
  private var progress: ((Int64) -> Void)?
  private var lastUpdate = Date.distantPast
  private func update(_ bytes: Int64) {
    guard let progress, Date().timeIntervalSince(lastUpdate) > 0.6 else { return }
    lastUpdate = Date()
    progress(bytes)
  }
  // Explicitly opening a protected location still uses the ordinary scan.
  static func measure(_ url: URL, limitedHome: URL? = nil, pass: DiskPass? = nil, progress: ((Int64) -> Void)? = nil) -> (
    Item?, [LargeFile], [LargeFile]
  ) {
    guard let before = Stamp(url) else { return (nil, [], []) }
    var scope = AnalyzeOrdinary
    if let root = limitedHome {
      let library = root.appendingPathComponent("Library")
      let parent = url.deletingLastPathComponent().path
      if url.path == root.path { scope = AnalyzeHome }
      if url.path == library.path { scope = AnalyzeLibrary }
      if url.path == root.appendingPathComponent("Pictures").path { scope = AnalyzePictures }
      if before.directory && (
        (parent == root.path && ["Desktop", "Documents", "Downloads"].contains(url.lastPathComponent)) ||
        (parent == library.path && ["Containers", "Group Containers", "CloudStorage", "Mobile Documents"].contains(url.lastPathComponent))
      ) {
        return (Item(url, "Disk", reportedBytes: 0, incomplete: true), [], [])
      }
    }
    let collector = DiskCollector()
    var partial: Int32 = 0
    collector.progress = progress
    collector.pass = pass
    var expired: Int32 = 0
    let bytes = progressiveDiskFootprint(
      url.path, Int32(scope), &partial, { Task.isCancelled ? 1 : 0 },
      Unmanaged.passUnretained(collector).toOpaque(),
      { context, path, bytes in
        guard let context, let path else { return }
        let url = URL(fileURLWithPath: String(cString: path))
        Unmanaged<DiskCollector>.fromOpaque(context).takeUnretainedValue().record(url, bytes: bytes)
      },
      { context, bytes in
        guard let context else { return }
        Unmanaged<DiskCollector>.fromOpaque(context).takeUnretainedValue().update(bytes)
      },
      { context, name, inode, bytes in
        guard let context, let name, let child = String(validatingUTF8: name) else { return }
        Unmanaged<DiskCollector>.fromOpaque(context).takeUnretainedValue().pass?.child(
          child, inode: inode, bytes: bytes)
      }, pass?.budget ?? 0, &expired)
    pass?.expired = expired
    guard !Task.isCancelled,
      var item = Item(
        url, "Disk", reportedBytes: bytes, incomplete: partial != 0 || before != Stamp(url))
    else { return (nil, [], []) }
    // Use file length for individual file labels. Keep the measured allocation
    // for removal estimates and avoid inflating totals for sparse files.
    if !before.directory {
      var info = stat()
      guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        info.st_ino == before.inode, info.st_dev == before.device,
        before == Stamp(url)
      else { return (nil, [], []) }
      item.inventorySize = min(bytes, max(0, info.st_size))
    }
    return (item, collector.files, collector.appFiles)
  }
  static func available(capacity: Int64, free: Int64, estimate: Int64?) -> Int64 {
    guard let estimate, estimate > 0, estimate <= capacity else {
      return max(0, min(capacity, free))
    }
    return estimate
  }
  // Foundation spells the physical /private/tmp directory as /tmp on macOS.
  // Accept that alias only here, and only for the same on-disk directory.
  static func readableRoot(_ url: URL) -> Bool {
    if Catalog.directory(url) { return true }
    guard url.path == "/private/tmp", let original = Stamp(url), original.directory,
      url.resolvingSymlinksInPath().path == "/tmp"
    else { return false }
    var resolved = stat()
    return stat("/tmp", &resolved) == 0 && resolved.st_dev == original.device
      && resolved.st_ino == original.inode
  }
  static let users = URL(fileURLWithPath: "/Users", isDirectory: true)
  // Only the current account and Shared participate. Never walk /Users recursively.
  static func userFolders(account: URL = home, parent: URL = users) -> [URL] {
    let shared = parent.appendingPathComponent("Shared", isDirectory: true)
    guard account.deletingLastPathComponent().path == parent.path,
      account.path != shared.path else { return [account] }
    var info = stat()
    return lstat(shared.path, &info) == 0 || errno != ENOENT ? [account, shared] : [account]
  }
  static func groupedUsers(_ rows: [Item], account: URL = home, parent: URL = users)
    -> (rows: [Item], children: [Item])
  {
    let paths = Set([account.path, parent.appendingPathComponent("Shared").path])
    let children = rows.filter { paths.contains($0.id) }
    guard account.deletingLastPathComponent().path == parent.path,
      !children.isEmpty, readableRoot(parent),
      let combined = Item(parent, "Disk", reportedBytes: children.reduce(0) { $0 + $1.diskBytes },
        incomplete: children.contains(where: \.partial)) else { return (rows, []) }
    let visible = (rows.filter { !paths.contains($0.id) } + [combined]).sorted {
      $0.diskBytes == $1.diskBytes ? $0.id < $1.id : $0.diskBytes > $1.diskBytes
    }
    return (visible, children)
  }
  // Start the longest root alongside Applications and Library. The small
  // overview has enough workers to keep producing progress without restarting
  // those walks. Large folder listings still get a short, fair first pass.
  static func scanPlan(_ targets: [URL], overviewRoots: Bool, firstPass: UInt64)
    -> (targets: [URL], budget: UInt64, workers: Int)
  {
    guard overviewRoots else { return (targets, firstPass, 3) }
    var ordered = targets
    if let index = ordered.firstIndex(where: { $0.path == home.path }) {
      let account = ordered.remove(at: index)
      ordered.insert(account, at: 0)
    }
    return (ordered, 300_000_000_000, 4)
  }
  static var roots: [URL] {
    (["/Applications", "/Library", "/opt", "/private/tmp"] + userFolders().map(\.path)).map {
      URL(fileURLWithPath: $0)
    }.filter { url in
      // A missing optional location is not a coverage gap. A denied root is:
      // keep it in the plan, then revalidate before traversal.
      var info = stat()
      return lstat(url.path, &info) == 0 || errno != ENOENT
    }
  }
}

// A whole-disk scan can take minutes. Keep only the last finished map for this window.
struct WholeDiskSnapshot {
  let rows: [Item]
  let userRows: [Item]
  let large: [LargeFile]
  let date: Date
  let baseline: DiskBaseline?
  let missingRoots: Bool
}
private struct DiskBatch {
  var hasReadableItems = false
  var missingRoots = false
  var rows = [Item]()
  var large = [LargeFile]()
  var components = [LargeFile]()

  mutating func append(_ row: Item, files: [LargeFile], components new: [LargeFile]) {
    if !row.partial || row.bytes > 0 { hasReadableItems = true }
    guard row.bytes > 0 || row.partial else { return }
    rows.append(row)
    if !files.isEmpty {
      large = Array((large + files).sorted(by: DiskCollector.rankedBefore).prefix(30))
    }
    if !new.isEmpty {
      components = Array((components + new).sorted(by: DiskCollector.rankedBefore).prefix(300))
    }
  }
}

extension Store {
  func showWholeDisk() {
    guard !removing else { return }
    guard let snapshot = wholeDiskSnapshot, folder.path != "/" else {
      scan("Analyze", URL(fileURLWithPath: "/"))
      return
    }
    stop()
    folder = URL(fileURLWithPath: "/")
    diskParentSize = nil
    diskAppFiles = []
    diskBaseline = snapshot.baseline
    missingDiskRoots = snapshot.missingRoots
    rows = snapshot.rows
    largeFiles = snapshot.large
    completedAt = snapshot.date
    mapView = true
    scanned = true
    summaryDefaults.set(false, forKey: "resumeAnalyzeApplications")
  }
  var diskTotal: Int64 { rows.reduce(0) { $0 + $1.diskBytes } }
  // Retain ungrouped completed roots during progress. A newly measured home
  // replaces its preview without adding it to a previously combined Users row.
  private func publishDisk(_ batch: DiskBatch, finished: Bool = false) {
    let raw = (batch.rows + Array(diskPending.values)).sorted {
      $0.diskBytes == $1.diskBytes ? $0.id < $1.id : $0.diskBytes > $1.diskBytes
    }
    if folder.path == "/" && !finished {
      diskResolvedRoots = batch.rows
      rows = DiskCollector.groupedUsers(raw).rows
    } else {
      rows = raw
    }
    largeFiles = batch.large
    diskAppFiles = batch.components
  }

  func sizing(_ item: Item) -> Bool {
    guard busy else { return false }
    if folder.path == "/" && item.id == DiskCollector.users.path {
      return diskPending[home.path] != nil || diskPending["/Users/Shared"] != nil
    }
    return diskPending[item.id] != nil
  }

  func cancelDiskScan() {
    guard busy else { return }
    if !scanned {
      stop()
      return
    }
    worker?.cancel()
    worker = nil
    diskScanID = UUID()
    diskPending = [:]
    diskResolvedRoots = []
    progress = ""
    busy = false
  }

  private func diskProgress(_ row: Item, scanID: UUID) {
    guard busy, diskScanID == scanID,
      !(folder.path == "/" ? diskResolvedRoots : rows).contains(where: { $0.id == row.id && diskPending[row.id] == nil }),
      row.bytes > (diskPending[row.id]?.bytes ?? 0) else { return }
    diskPending[row.id] = row
    if folder.path == "/" {
      let roots = (diskResolvedRoots + Array(diskPending.values)).sorted { $0.diskBytes > $1.diskBytes }
      rows = DiskCollector.groupedUsers(roots).rows
    } else {
      rows = (rows.filter { $0.id != row.id } + [row]).sorted { $0.diskBytes > $1.diskBytes }
    }
  }

  func startDisk(
    _ directory: URL, refreshing: Bool = false,
    firstPassNS: UInt64 = 1_500_000_000,
    roots: @escaping @Sendable () -> [URL] = { DiskCollector.roots },
    canReadRoot: @escaping @Sendable (URL) -> Bool = { _ in true }
  ) {
    let whole = directory.path == "/"
    let users = directory.path == DiskCollector.users.path
    let overview = whole || users || directory.path == home.path
    let scoped = overview || directory.path == home.appendingPathComponent("Library").path
    let limitedHome = scoped && DiskAccess.probe().restrictScan
      ? home : nil
    let scanID = UUID()
    diskFailure = nil
    diskScanID = scanID
    diskPending = [:]
    diskResolvedRoots = []
    if !refreshing {
      diskBaseline = nil
      mapView = overview
      largeFiles = []
      diskAppFiles = []
    }
    // Drilling into Users can reuse the same measured children and scan time.
    // A refresh always measures the two allowed roots again.
    if users, !refreshing, let snapshot = wholeDiskSnapshot, !snapshot.userRows.isEmpty,
      !snapshot.missingRoots, snapshot.userRows.allSatisfy({ Stamp($0.url) == $0.stamp }) {
      rows = snapshot.userRows
      largeFiles = snapshot.large.filter { file in
        snapshot.userRows.contains { file.id.hasPrefix($0.id + "/") }
      }
      completedAt = snapshot.date
      scanned = true
      progress = ""
      busy = false
      return
    }
    let index = refreshing ? DiskIndex() : DiskIndex.load(summaryDefaults)
    worker = Task.detached(priority: .userInitiated) {
      let targets: [URL]
      do {
        targets =
          whole
          ? roots()
          : users ? DiskCollector.userFolders()
          : try fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: []
          )
      } catch {
        let detail = error.localizedDescription
        await MainActor.run {
          if !Task.isCancelled && self.diskScanID == scanID {
            if refreshing { self.message = detail } else { self.diskFailure = detail }
            self.busy = false
            self.scanned = true
          }
        }
        return
      }
      let limited = limitedHome != nil
      if !index.entries.isEmpty && targets.count <= 2048 {
        let seeds = targets.compactMap { url -> Item? in
          guard !Task.isCancelled, !(whole || users) || (canReadRoot(url) && DiskCollector.readableRoot(url))
          else { return nil }
          return index.preview(url, limited: limited)
        }
        if !seeds.isEmpty {
          await MainActor.run {
            guard !Task.isCancelled, self.diskScanID == scanID else { return }
            for seed in seeds { self.diskPending[seed.id] = seed }
            self.publishDisk(DiskBatch())
          }
        }
      }
      typealias Reading = (URL, Item?, [LargeFile], [LargeFile], DiskIndex, Bool)
      let measure: @Sendable (URL, UInt64) -> Reading = { url, budget in
        if Task.isCancelled || ((whole || users) && (!canReadRoot(url) || !DiskCollector.readableRoot(url))) {
          return (url, nil, [], [], DiskIndex(), false)
        }
        let pass = DiskPass(url, budget: budget, limited: limited)
        let (row, files, apps) = DiskCollector.measure(url, limitedHome: limitedHome, pass: pass) { bytes in
          guard overview, !refreshing, bytes > 0, !Task.isCancelled,
            let row = Item(url, "Disk", reportedBytes: bytes, incomplete: true)
          else { return }
          Task { @MainActor in self.diskProgress(row, scanID: scanID) }
        }
        return (url, row, files, apps, pass.index, pass.expired != 0)
      }
      var batch = DiskBatch()
      var fresh = DiskIndex()
      let plan = DiskCollector.scanPlan(targets, overviewRoots: whole || users, firstPass: firstPassNS)
      var pending = plan.targets
      var count = 0
      for retry in [false, true] {
        guard !Task.isCancelled, !pending.isEmpty else { break }
        let budget: UInt64 = retry ? 300_000_000_000 : plan.budget
        var iterator = pending.makeIterator()
        pending = []
        await withTaskGroup(of: Reading.self) { group in
          for _ in 0..<plan.workers {
            if let url = iterator.next() { group.addTask { measure(url, budget) } }
          }
          for await (url, row, files, appFiles, children, expired) in group {
            guard !Task.isCancelled else { group.cancelAll(); return }
            if expired && !retry && !whole && !users {
              pending.append(url)
              if !refreshing, let row {
                await self.diskProgress(row, scanID: scanID)
              }
            } else {
              count += 1
              if let row {
                batch.append(row, files: files, components: whole ? [] : appFiles)
                if !expired && !row.partial && row.stamp.directory && row.bytes > 0 && fresh.entries.count < 2304 {
                  if fresh.entries.count < 2048 {
                    fresh.entries.merge(children.entries) { _, new in new }
                  }
                  fresh.entries[DiskBaseline.key(row.id)] = DiskIndex.Entry(
                    row.stamp, bytes: row.bytes, limited: limited)
                }
              } else if whole || users { batch.missingRoots = true }
              let progress = overview || retry
                ? "+ \(targets.count - count) still sizing"
                : "Refining " + directory.path + " · \(count) / \(targets.count)"
              let preview = !refreshing && (overview || count <= 10 || count.isMultiple(of: 32)) ? batch : nil
              await MainActor.run {
                guard !Task.isCancelled, self.diskScanID == scanID else { return }
                self.diskPending[url.path] = nil
                if let preview { self.publishDisk(preview) }
                self.progress = progress
              }
            }
            if let next = iterator.next() { group.addTask { measure(next, budget) } }
          }
        }
        if !pending.isEmpty {
          let message = "+ \(pending.count) still sizing"
          await MainActor.run {
            guard !Task.isCancelled, self.diskScanID == scanID else { return }
            self.progress = message
          }
        }
      }
      let completedIndex = fresh
      let result = batch
      await MainActor.run {
        guard !Task.isCancelled, self.diskScanID == scanID else { return }
        self.diskPending = [:]
        self.diskResolvedRoots = []
        if !result.hasReadableItems && (!targets.isEmpty || whole) {
          let error = "No readable items found. Check Disk Access in System Settings."
          if refreshing { self.message = error } else {
            self.rows = []
            self.largeFiles = []
            self.diskAppFiles = []
            self.diskFailure = error
          }
          self.progress = ""
          self.busy = false
          self.scanned = true
          return
        }
        self.missingDiskRoots = result.missingRoots
        self.publishDisk(result, finished: true)
        DiskIndex.commit(completedIndex, targets: targets, defaults: self.summaryDefaults)
        DiskParentEstimates.record(self.rows, defaults: self.summaryDefaults)
        self.progress = ""
        var userRows = [Item]()
        if whole {
          let grouped = DiskCollector.groupedUsers(self.rows)
          self.rows = grouped.rows
          userRows = grouped.children
          self.diskBaseline = result.missingRoots ? nil : DiskBaseline.compareWhole(
            self.rows, defaults: self.summaryDefaults)
        } else {
          self.diskBaseline = DiskBaseline.compare(
            directory, rows: self.rows, appFiles: self.diskAppFiles, defaults: self.summaryDefaults)
        }
        if !self.rows.isEmpty {
          self.summaryDefaults.set(
            directory.path == "/Applications", forKey: "resumeAnalyzeApplications")
        }
        let completed = Date()
        if whole && !self.rows.isEmpty {
          self.wholeDiskSnapshot = WholeDiskSnapshot(
            rows: self.rows, userRows: userRows, large: self.largeFiles, date: completed, baseline: self.diskBaseline,
            missingRoots: result.missingRoots)
        }
        self.completedAt = completed
        self.busy = false
        self.scanned = true
      }
    }
  }
}

// Keep a daily baseline, not a log of the user's file names.
struct DiskBaseline: Codable {
  let date: Date
  let total: Int64
  let sizes: [String: Int64]
  let componentSizes: [String: Int64]?
  struct Change: Identifiable {
    let url: URL
    let delta: Int64
    var id: String { url.path }
  }
  static func componentKey(_ file: LargeFile) -> String {
    // Versioned frameworks move when an application updates.
    key(
      file.id.replacingOccurrences(
        of: #"(\.framework/Versions/)[^/]+/"#, with: "$1*/", options: .regularExpression))
  }
  func componentChanges(_ files: [LargeFile]) -> [Change] {
    guard let componentSizes else { return [] }
    return Dictionary(grouping: files, by: Self.componentKey).compactMap {
      key, matches -> Change? in
      guard matches.count == 1, let file = matches.first, let old = componentSizes[key] else {
        return nil
      }
      let delta = file.bytes - old
      return abs(delta) >= 1_000_000 ? Change(url: file.url, delta: delta) : nil
    }.sorted { abs($0.delta) > abs($1.delta) }
  }
  static func key(_ path: String) -> String {
    SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
  }
  init(rows: [Item], date: Date = Date(), appFiles: [LargeFile] = []) {
    componentSizes = Dictionary(grouping: appFiles.prefix(300), by: Self.componentKey)
      .compactMapValues { $0.count == 1 ? $0.first?.bytes : nil }
    self.date = date
    total = rows.reduce(0) { $0 + $1.diskBytes }
    sizes = Dictionary(
      uniqueKeysWithValues: rows.prefix(300).map { (Self.key($0.id), $0.diskBytes) })
  }
  func difference(_ item: Item) -> Int64? {
    guard let old = sizes[Self.key(item.id)] else { return nil }
    let diff = item.diskBytes - old
    return abs(diff) >= 1_000_000 ? diff : nil
  }
  func changes(_ rows: [Item]) -> [Item] {
    var ranked: [(item: Item, magnitude: Int64)] = []
    for row in rows {
      if let delta = difference(row) { ranked.append((row, abs(delta))) }
    }
    ranked.sort { lhs, rhs in
      if lhs.magnitude == rhs.magnitude { return lhs.item.id < rhs.item.id }
      return lhs.magnitude > rhs.magnitude
    }
    return ranked.map { $0.item }
  }
  static func compareWhole(_ rows: [Item], now: Date = Date(), defaults: UserDefaults = .standard)
    -> DiskBaseline?
  {
    // Two partial measurements of the same root may cover different subtrees.
    // Their difference is not a reliable change in stored bytes.
    guard !rows.isEmpty, !rows.contains(where: \.partial) else { return nil }
    let coverage = rows.map { $0.id + ":complete" }.sorted().joined(separator: "|")
    return compareRows(
      key: Self.key("whole:" + coverage), rows: rows, appFiles: [], now: now, defaults: defaults)
  }
  static func compare(
    _ directory: URL, rows: [Item], appFiles: [LargeFile] = [], now: Date = Date(),
    defaults: UserDefaults = .standard
  ) -> DiskBaseline? {
    guard !rows.isEmpty, !rows.contains(where: { $0.partial }) else { return nil }
    // Earlier folder scans omitted dot-prefixed entries outside Home.
    // Start a separate baseline so the added coverage cannot look like growth.
    let coverage = directory.path == home.path ? directory.path : "all-entries:" + directory.path
    return compareRows(
      key: Self.key(coverage), rows: rows, appFiles: appFiles, now: now, defaults: defaults)
  }
  private static func compareRows(
    key: String, rows: [Item], appFiles: [LargeFile], now: Date, defaults: UserDefaults
  ) -> DiskBaseline? {
    let name = "folderSizeBaselines"
    var saved = defaults.dictionary(forKey: name) as? [String: Data] ?? [:]
    let decoder = PropertyListDecoder()
    let old = saved[key].flatMap { try? decoder.decode(Self.self, from: $0) }
    // Keep yesterday's reference stable for every refresh today.
    let priorKey = "previousFolderSizeBaselines"
    var prior = defaults.dictionary(forKey: priorKey) as? [String: Data] ?? [:]
    if let old, Calendar.current.isDate(old.date, inSameDayAs: now) {
      if old.componentSizes == nil && !appFiles.isEmpty {
        saved[key] = try? PropertyListEncoder().encode(
          Self(rows: rows, date: now, appFiles: appFiles))
        defaults.set(saved, forKey: name)
      }
      return prior[key].flatMap { try? decoder.decode(Self.self, from: $0) } ?? old
    }
    prior[key] = saved[key]
    saved[key] = try? PropertyListEncoder().encode(Self(rows: rows, date: now, appFiles: appFiles))
    if saved.count > 24 {
      let dates = saved.compactMapValues { try? decoder.decode(Self.self, from: $0).date }
      let retain = Set(dates.sorted { $0.value > $1.value }.prefix(24).map(\.key))
      saved = saved.filter { retain.contains($0.key) }
    }
    defaults.set(prior.filter { saved[$0.key] != nil }, forKey: priorKey)
    defaults.set(saved, forKey: name)
    return old
  }
}

// Remember only measured child directories, keyed by a digest of the path.
// An estimate belongs to the directory identity, not a replacement at that path.
enum DiskParentEstimates {
  private static let name = "analyzeParentEstimates"
  static func record(_ rows: [Item], defaults: UserDefaults = .standard) {
    var saved = defaults.dictionary(forKey: name) as? [String: [String: NSNumber]] ?? [:]
    let now = Date().timeIntervalSince1970
    for item in rows.filter({ $0.stamp.directory && !$0.app }).prefix(128) {
      let key = DiskBaseline.key(item.id)
      guard !item.partial && item.bytes > 0 else {
        saved[key] = nil
        continue
      }
      saved[key] = [
        "inode": NSNumber(value: item.stamp.inode), "device": NSNumber(value: item.stamp.device),
        "bytes": NSNumber(value: item.bytes), "date": NSNumber(value: now),
      ]
    }
    if saved.count > 256 {
      saved = Dictionary(
        uniqueKeysWithValues: saved.sorted {
          ($0.value["date"]?.doubleValue ?? 0) > ($1.value["date"]?.doubleValue ?? 0)
        }.prefix(256).map { ($0.key, $0.value) })
    }
    defaults.set(saved, forKey: name)
  }
  static func read(_ url: URL, defaults: UserDefaults = .standard) -> Int64? {
    guard let stamp = Stamp(url), stamp.directory,
      let entry = defaults.dictionary(forKey: name)?[DiskBaseline.key(url.path)]
        as? [String: NSNumber],
      entry["inode"]?.uint64Value == stamp.inode, entry["device"]?.int32Value == stamp.device,
      let bytes = entry["bytes"]?.int64Value, bytes > 0
    else { return nil }
    return bytes
  }
}
