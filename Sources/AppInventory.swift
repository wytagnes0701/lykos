import SwiftUI

enum AppOrder {
  // App searches match every word across the display name and bundle ID.
  // Startup also exposes the service identifier and path.
  static func matches(_ item: Item, terms: [String], startup: Bool = false, fuzzy: Bool = false) -> Bool {
    guard !terms.isEmpty else { return true }
    var fields = [item.displayName, item.bundleID ?? ""]
    if startup {
      if let service = item.service {
        fields += service.searchFields
      } else {
        fields += [item.id, item.loginLabel ?? "", item.startupPublisher ?? ""]
      }
    }
    if fuzzy {
      // A word cannot bridge the end of a label and the start of a path.
      let folded = fields.map { $0.lowercased() }
      return terms.allSatisfy { term in
        let letters = term.lowercased()
        return folded.contains { field in
          var rest = field[...]
          for letter in letters {
            guard let index = rest.firstIndex(of: letter) else { return false }
            rest = rest[rest.index(after: index)...]
          }
          return true
        }
      }
    }
    return terms.allSatisfy { term in fields.contains { $0.localizedCaseInsensitiveContains(term) } }
  }
  // Prefer literal results across the list before trying ordered abbreviations.
  static func search(_ items: [Item], terms: [String], startup: Bool) -> [Item] {
    guard !terms.isEmpty else { return items }
    let direct = items.filter { matches($0, terms: terms, startup: startup) }
    if !direct.isEmpty { return direct }
    return items.filter { matches($0, terms: terms, startup: startup, fuzzy: true) }
  }
  static func visible(_ bundleID: String?, includeMole: Bool) -> Bool {
    includeMole || bundleID != "com.tw93.MoleApp"
  }
  static func activityDate(_ item: Item) -> Date {
    // Sandboxed preferences can be rewritten in the background long after launch.
    if item.sandboxActivity != nil && item.spotlightLaunch != .distantPast {
      return item.spotlightLaunch
    }
    // Resident agents can launch automatically during login or installation.
    // A Spotlight launch alone does not establish interactive use.
    if item.menuBarApp { return item.sandboxActivity ?? .distantPast }
    return item.lastUsed
  }
  static func lastUsedBefore(_ a: Item, _ b: Item) -> Bool? {
    let left = activityDate(a)
    let right = activityDate(b)
    if left == right { return nil }
    if left == .distantPast { return false }
    if right == .distantPast { return true }
    return left < right
  }
  static func selectionLabel(_ names: [String]) -> String {
    switch names.count {
    case 0: return ""
    case 1: return names[0]
    case 2: return names[0] + " and " + names[1]
    default: return names[0] + ", " + names[1] + " and " + String(names.count - 2) + " more"
    }
  }
  static func descending(_ column: String, previous: String, descending: Bool) -> Bool {
    column == previous ? !descending : column == "App Size" || column == "Installed"
  }
}

enum AppActivity {
  static func validLaunch(_ date: Date?, now: Date = Date()) -> Date {
    guard let date, date <= now else { return .distantPast }
    return date
  }
  static func running(_ app: URL, id: String?, bundle: URL?, identifier: String?) -> Bool {
    if let id, id == identifier { return true }
    guard let path = bundle?.standardizedFileURL.path else { return false }
    let base = app.standardizedFileURL.path
    return path == base || path.hasPrefix(base + "/Contents/")
  }
  static func elapsed(_ date: Date, now: Date = Date(), calendar: Calendar = .current)
    -> DateComponents
  {
    for unit: Calendar.Component in [.year, .month, .weekOfMonth, .day, .hour, .minute] {
      let count = calendar.dateComponents([unit], from: date, to: now).value(for: unit) ?? 0
      if count > 0 {
        var result = DateComponents()
        result.setValue(-count, for: unit)
        return result
      }
    }
    return DateComponents(second: 0)
  }
  static func relative(_ date: Date) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.dateTimeStyle = .numeric
    return formatter.localizedString(from: elapsed(date))
  }
  static func menuBarOnly(_ flag: Any?) -> Bool {
    if let number = flag as? NSNumber { return number.boolValue }
    guard let text = flag as? String else { return false }
    return ["1", "true", "yes"].contains(text.lowercased())
  }

  private static func modificationDate(_ stamp: Stamp) -> Date {
    Date(timeIntervalSince1970: Double(stamp.seconds) + Double(stamp.nanos) / 1e9)
  }

  static func menuActivity(_ id: String?, preference: Date?, root: URL = home) -> Date? {
    guard let preference, let id, id.contains("."), !id.contains("/"), id != "..", id != "." else {
      return preference
    }
    let container = root.appendingPathComponent("Library/Containers/" + id)
    guard Catalog.directory(container), let stamp = Stamp(container) else { return preference }
    let date = modificationDate(stamp)
    return date <= Date() ? date : preference
  }
  static func sandboxDate(_ id: String?, root: URL = home) -> Date? {
    guard let id, id.contains("."), !id.contains("/"), id != "..", id != "." else { return nil }
    let file = root.appendingPathComponent(
      "Library/Containers/\(id)/Data/Library/Preferences/\(id).plist")
    guard let stamp = Stamp(file), !stamp.directory,
      Catalog.canonical(file.resolvingSymlinksInPath()) == Catalog.canonical(file)
    else { return nil }
    let date = modificationDate(stamp)
    return date <= Date() ? date : nil
  }
  // Electron and Chromium can refresh a cache without touching its parent.
  // Inspect only known cache directories, never their contents.
  static func cacheDate(names: [String], root: URL = home, now: Date = Date()) -> Date? {
    let support = root.appendingPathComponent("Library/Application Support")
    let caches = [
      "CachedExtensionVSIXs", "DawnWebGPUCache", "DawnGraphiteCache",
      "GraphiteDawnCache", "GrShaderCache", "GPUCache", "Code Cache",
    ]
    var latest: Date?
    for name in Set(names) where name.count >= 3 && !name.hasPrefix(".") && !name.contains("/") {
      let base = support.appendingPathComponent(name)
      guard Catalog.directory(base) else { continue }
      for cache in caches {
        let url = base.appendingPathComponent(cache)
        guard let stamp = Stamp(url), stamp.directory, CleanRules.canonical(url) else { continue }
        let date = modificationDate(stamp)
        if date <= now && date > (latest ?? .distantPast) { latest = date }
      }
    }
    return latest
  }
  // Read timestamps only. Never enumerate recent documents or open list contents.
  static func recentDocumentDate(_ id: String, root: URL, now: Date) -> Date? {
    guard id.contains("."), !id.hasPrefix("."), !id.contains("/"), !id.utf8.contains(0)
    else { return nil }
    let lists = root.appendingPathComponent(
      "Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments")
    guard Catalog.directory(lists) else { return nil }
    var latest: Date?
    for suffix in ["sfl4", "sfl3", "sfl2"] {
      let file = lists.appendingPathComponent(id.lowercased() + "." + suffix)
      guard let stamp = Stamp(file), !stamp.directory else { continue }
      let time = modificationDate(stamp)
      if time <= now { latest = max(latest ?? time, time) }
    }
    return latest
  }

  static func date(_ id: String?, lastLaunch: Date, root: URL = home, name: String? = nil) -> Date {
    guard let id, id.contains("."), !id.contains("/"), id != "..", id != "." else {
      return lastLaunch
    }
    // Inspect timestamps only. Never open preference files.
    var paths = ["Preferences/\(id).plist", "Containers/\(id)", "Application Support/\(id)"]
    if let name, !name.hasPrefix("."), !name.contains("/"), name.count >= 3 {
      paths.append("Application Support/" + name)
    }
    let now = Date()
    var latest = lastLaunch
    if lastLaunch == .distantPast {
      latest = recentDocumentDate(id, root: root, now: now) ?? .distantPast
      let saved = root.appendingPathComponent("Library/Saved Application State/\(id).savedState")
      if Catalog.directory(saved), let stamp = Stamp(saved) {
        let time = modificationDate(stamp)
        if time <= now { latest = max(latest, time) }
      }
    }
    // A background rewrite of a sandbox plist is not a new container activity.
    return paths.reduce(latest) {
      date, name in
      let entry = root.appendingPathComponent("Library/" + name)
      guard let stamp = Stamp(entry) else { return date }
      let time = modificationDate(stamp)
      return time <= now ? max(date, time) : date
    }
  }
  static func intelOnly(_ architectures: [String]) -> Bool {
    architectures.contains(where: { $0.hasPrefix("x86") || $0 == "i386" })
      && !architectures.contains(where: { $0.hasPrefix("arm") })
  }
}

extension Item {
  var reminderKey: String { bundleID ?? id }
  var canIncludeRelated: Bool { group == "Related data" && !partial && !Exclusions.covers(id) }
  var sensitiveRelatedData: Bool {
    group == "Protected container" && relatedLabel == "Sensitive data"
  }
  var relatedAmount: String {
    if group == "Protected container" { return localized("Unmeasured") }
    if bytes == 0 && !partial {
      return (relatedCounts?.files ?? 0) == 0
        ? localized("Empty") : ByteCountFormatter.string(fromByteCount: 0, countStyle: .file)
    }
    return amount
  }
  var relatedPath: String {
    let abbreviated = (id as NSString).abbreviatingWithTildeInPath
    return abbreviated.hasPrefix("/var/folders/") ? "/private" + abbreviated : abbreviated
  }
  func recommendedForUninstall(exclusions: [String]) -> Bool {
    guard group == "Related data", !partial, !Exclusions.covers(id, in: exclusions) else { return false }
    // Only disposable caches. HTTP storage, settings, and app support can contain user state.
    return ["Temporary Cache", "Cache", "Electron Cache", "VS Code Cache"].contains(relatedKind)
  }
  var reviewOnly: Bool {
    [
      "Protected container", "Group scripts", "Developer data", "Protected Apple data",
      "Shared app data", "System App Support",
      "User Data", "Launch Item",
      "Related preferences",
    ].contains(group)
  }
  var relatedSummary: String {
    guard let counts = relatedCounts, !partial else { return "" }
    let format = IntegerFormatStyle<Int64>.number.locale(Language.locale)
    let files = counts.files == 1
      ? localized("1 file") : localized("{value} files", counts.files.formatted(format))
    let folders = counts.folders == 1
      ? localized("1 folder") : localized("{value} folders", counts.folders.formatted(format))
    return files + " · " + folders
  }
  var relatedKind: String {
    if let relatedLabel { return relatedLabel }
    if ["System App Support", "User Data", "Launch Item"].contains(group) { return group }
    if url.pathExtension == "binarycookies" { return "Cookies" }
    if url.deletingLastPathComponent().path == "/Library/Preferences" {
      return "System Preferences"
    }
    switch url.deletingLastPathComponent().lastPathComponent {
    case "Application Support": return "App Support"
    case "Saved Application State": return "Saved State"
    case "Caches": return "Cache"
    case "Containers": return "Container"
    case "Group Containers": return "Group Container"
    case "Application Scripts": return "App Scripts"
    case "C": return "Temporary Cache"
    case "HTTPStorages": return "HTTP Storage"
    default: return url.deletingLastPathComponent().lastPathComponent
    }
  }
}

struct UpdateReminders {
  private(set) var ignored: Set<String>
  init(_ data: Data) {
    ignored = (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
  }
  func setting(_ item: Item, ignored flag: Bool) -> Data {
    var keys = ignored
    if flag { keys.insert(item.reminderKey) } else { keys.remove(item.reminderKey) }
    return (try? JSONEncoder().encode(keys.sorted())) ?? Data()
  }
  func hides(_ item: Item) -> Bool { ignored.contains(item.reminderKey) }
}

struct AppCheckStyle: ToggleStyle {
  var accent = Color(rgb: 0xc67e70)
  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      RoundedRectangle(cornerRadius: 4)
        .fill(configuration.isOn ? accent : .clear)
        .overlay(
          RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(configuration.isOn ? 0 : 0.68))
        )
        .overlay {
          if configuration.isOn {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
          }
        }
        .frame(width: 15, height: 15).padding(3).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }
    }
  }
}

struct RelatedReview {
  var ready = [Item]()
  var optional = [Item]()
  var protected = [Item]()
  init(_ rows: [Item], exclusions: [String]) {
    for row in rows {
      if row.recommendedForUninstall(exclusions: exclusions) { ready.append(row) }
      else if row.group == "Related data" && !row.partial && !Exclusions.covers(row.id, in: exclusions) {
        optional.append(row)
      } else { protected.append(row) }
    }
  }
}

struct AppDataReview: View {
  @SessionSetting("diskBannerDismissed") private var diskReminderDismissed = false
  @Environment(\.diskAccess) private var diskAccess
  let item: Item
  @ObservedObject var store: Store
  var extra: [Item]?
  @State private var hovered: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(localized("Ready to remove")).fontWeight(.semibold).layoutPriority(1)
        Spacer()
        if diskAccess.suggestSettings && !diskReminderDismissed {
          Button(localized("Allow disk access to check every location")) { openDiskSettings() }
            .font(.caption).foregroundStyle(.secondary).help(localized("Open System Settings"))
        }
      }
      entry(item, main: true)
      if let extra {
        if !extra.isEmpty {
          let groups = RelatedReview(extra, exclusions: Exclusions.paths)
          ForEach(groups.ready) { row in entry(row, main: false) }
          if !groups.optional.isEmpty {
            let eligible = groups.optional
            let all = !eligible.isEmpty && eligible.allSatisfy { store.selection.contains($0.id) }
            HStack {
              Text(localized("Needs review")).fontWeight(.semibold)
              Spacer()
              if !eligible.isEmpty {
                Button(localized(all ? "Deselect all" : "Select all")) {
                  for row in eligible { store.selectRelated(row, selected: !all) }
                }.foregroundStyle(Color(rgb: 0xe9a18d))
              }
            }.padding(.top, 6)
            ForEach(eligible) { row in entry(row, main: false) }
          }
          if !groups.protected.isEmpty {
            Label(localized("Protected files · {value}", String(groups.protected.count)), systemImage: "lock")
              .fontWeight(.semibold).foregroundStyle(.secondary).padding(.top, 6)
            ForEach(groups.protected) { row in
              entry(row, main: false)
              if row.sensitiveRelatedData {
                Label(localized("Read-only. May contain wallet, key or extension data."),
                      systemImage: "exclamationmark.triangle")
                  .font(.system(size: 12, weight: .medium)).foregroundStyle(Color(rgb: 0xe5b068))
                  .fixedSize(horizontal: false, vertical: true).padding(.leading, 33)
              }
            }
          }
        }
      } else {
        ProgressView().controlSize(.small)
      }
    }.font(.system(size: 12)).padding(.bottom, 14)
  }
  func entry(_ row: Item, main: Bool) -> some View {
    let amount = row.relatedAmount
    return HStack(spacing: 12) {
      if main {
        Image(systemName: "checkmark.square.fill").font(.system(size: 16))
          .foregroundStyle(Color(rgb: 0xc67e70)).frame(width: 21)
      } else if row.group == "Shared app data" {
        Image(systemName: "lock").frame(width: 21).foregroundStyle(.secondary)
          .help(localized("Another installed app uses this bundle identifier. Shared data is protected."))
      } else if row.group == "Protected container" {
        Image(systemName: "lock").frame(width: 21).foregroundStyle(.secondary)
          .help(row.sensitiveRelatedData
            ? localized("Read-only. May contain wallet, key or extension data.")
            : localized("Protected data. Reveal in Finder to review."))
      } else if row.reviewOnly || row.partial || Exclusions.covers(row.id) {
        Image(systemName: "lock").frame(width: 21).foregroundStyle(.secondary)
          .help(Exclusions.covers(row.id) ? localized("Excluded") : localized("Protected data. Reveal in Finder to review."))
      } else {
        Toggle(
          localized("Include {value}", localized(row.relatedKind)),
          isOn: Binding(
            get: { store.selection.contains(row.id) },
            set: { store.selectRelated(row, selected: $0) }
          )
        ).toggleStyle(AppCheckStyle()).labelsHidden().disabled(row.partial)
      }
      Text(main ? "" : localized(row.relatedKind))
        .fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.73)
        .frame(width: 116, alignment: .leading)
      Button {
        reveal(row)
      } label: {
        Text(row.relatedPath)
          .font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
          .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }.help(row.relatedSummary.isEmpty ? row.id : row.id + "\n" + row.relatedSummary)
        .accessibilityValue(
          main
            ? row.amount
            : [
              localized(row.relatedKind), row.relatedSummary,
              amount,
            ].filter { !$0.isEmpty }.joined(separator: ", "))
      if hovered == row.id {
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(row.id, forType: .string)
        } label: {
          Image(systemName: "doc.on.doc")
        }.accessibilityLabel(localized("Copy Path")).help(localized("Copy Path"))
        Button {
          reveal(row)
        } label: {
          Image(systemName: "folder")
        }.accessibilityLabel(localized("Show in Finder")).help(localized("Show in Finder"))
      }
      Text(amount).lineLimit(1).minimumScaleFactor(0.8).frame(width: 86, alignment: .trailing)
    }.frame(height: 22).contentShape(Rectangle()).onHover { hovered = $0 ? row.id : nil }
  }
}

extension Store {
  var hasProtectedSelection: Bool {
    chosen.contains { item in
      if item.group == DiskReview.largeGroup {
        return !diskFileEligible(item)
      }
      return item.reviewOnly || (item.group == "Related data" && !item.canIncludeRelated)
    }
  }
  var sizingSelection: Bool {
    chosen.contains { $0.group == "Applications" && related[$0.id] == nil }
  }

  func cancelRelatedScans() {
    for task in relatedScans.values { task.cancel() }
    relatedScans.removeAll()
  }

  func setUninstallSelection(_ item: Item, selected: Bool) {
    guard item.group == "Applications", !item.partial, !item.vendorUninstall, !removing else {
      return
    }
    if !selected {
      relatedScans.removeValue(forKey: item.id)?.cancel()
      selection.remove(item.id)
      selection.subtract((related[item.id] ?? []).map(\.id))
      return
    }
    guard selection.insert(item.id).inserted else { return }
    if let cached = related[item.id] {
      applyRelatedDefaults(cached, owner: item)
      return
    }
    // The scan belongs to the selection even when the list filters the row out.
    relatedScans[item.id] = Task { [weak self] in
      let work = Task.detached(priority: .utility) { Scan.extras(item) }
      let values = await withTaskCancellationHandler(
        operation: { await work.value }, onCancel: { work.cancel() })
      guard !Task.isCancelled, let self else { return }
      self.relatedScans[item.id] = nil
      self.applyRelatedDefaults(values, owner: item)
    }
  }

  func applyRelatedDefaults(_ values: [Item], owner: Item) {
    guard selection.contains(owner.id), !removing else { return }
    let exclusions = Exclusions.paths
    let candidates = values.filter { $0.recommendedForUninstall(exclusions: exclusions) }
    let groups = Dictionary(grouping: candidates, by: \.relatedKind)
    let ready = groups.keys.sorted { a, b in
      let left = groups[a]?.map(\.bytes).max() ?? 0
      let right = groups[b]?.map(\.bytes).max() ?? 0
      return left == right ? a < b : left > right
    }.flatMap { kind in
      (groups[kind] ?? []).sorted { a, b in
        a.bytes == b.bytes
          ? a.name.localizedStandardCompare(b.name) == .orderedAscending : a.bytes > b.bytes
      }
    }
    let ids = Set(ready.map(\.id))
    related[owner.id] = ready + values.filter { !ids.contains($0.id) }
    let known = Set(rows.map(\.id))
    rows.append(contentsOf: ready.filter { !known.contains($0.id) })
    selection.formUnion(ids)
  }

  func selectRelated(_ row: Item, selected: Bool) {
    guard row.canIncludeRelated else { return }
    if selected {
      guard
        related.contains(where: {
          selection.contains($0.key) && $0.value.contains(where: { $0.id == row.id })
        })
      else { return }
      if !rows.contains(where: { $0.id == row.id }) { rows.append(row) }
      selection.insert(row.id)
    } else {
      selection.remove(row.id)
    }
  }
}

// Independent bundles have independent inode sets. Bound concurrent walks and
// batch the UI updates so a large bundle cannot stall every following row.
enum AppInventoryScan {
  static func measure(_ apps: [URL], publish: @MainActor ([Item], Int) -> Void) async {
    await withTaskGroup(of: Item?.self) { group in
      var pending = apps.makeIterator()
      func enqueue(_ url: URL) {
        _ = group.addTaskUnlessCancelled {
          guard !Task.isCancelled, let row = Item(url, "Applications"),
            !Task.isCancelled, Stamp(url) == row.stamp else { return nil }
          return row
        }
      }
      for _ in 0..<4 {
        if let url = pending.next() { enqueue(url) }
      }
      var batch = [Item]()
      var count = 0
      var last = ContinuousClock.now
      for await item in group {
        guard !Task.isCancelled else { return }
        if let url = pending.next() { enqueue(url) }
        count += 1
        if let item { batch.append(item) }
        if count == 1 || count == apps.count || last.duration(to: .now) >= .milliseconds(250) {
          await publish(batch, count)
          batch.removeAll(keepingCapacity: true)
          last = .now
        }
      }
    }
  }
}
