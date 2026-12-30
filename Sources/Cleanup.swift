import SwiftUI

func cleanSize(_ bytes: Int64) -> String {
  guard bytes >= 1_000_000 else { return size(bytes) }
  let units = [(1e12, "TB"), (1e9, "GB"), (1e6, "MB")]
  let unit = units.first { Double(bytes) >= $0.0 }!
  return (Double(bytes) / unit.0).formatted(
    .number.precision(.significantDigits(1...3)).grouping(.never)) + " " + unit.1
}

struct ReviewAmount {
  let count: Int
  let selected: Int64
  let total: Int64
  init(_ rows: [Item], selectedIDs: Set<String>) {
    count = rows.count
    total = rows.reduce(0) { $0 + $1.reviewBytes }
    selected = rows.reduce(0) { $0 + (selectedIDs.contains($1.id) ? ($1.logLength ?? $1.bytes) : 0) }
  }
  var label: String {
    let selectedText = cleanSize(selected > 0 ? max(1000, selected) : 0)
    let totalText = cleanSize(total > 0 ? max(1000, total) : 0)
    return selectedText == totalText ? totalText : selectedText + " / " + totalText
  }
}

extension Item {
  var cleanupDescription: String {
    if let ticket = cleanTicket {
      return (ticket.path == CleanTicket.installer ? "Permanently delete folder and all contents" : "Permanent deletion via Clean helper") + " · " + id
    }
    if systemCleanup { return "Permanent deletion with administrator approval · " + id }
    if let runtime {
      let platform =
        runtime.runtimeIdentifier.split(separator: ".").last?.split(separator: "-").first ?? "Apple"
      return "\(platform) \(runtime.version) (\(runtime.build))"
    }
    if group == "System Data" && ["powerlog", "uuidtext"].contains(name) {
      return "Managed by macOS, no manual cleanup needed"
    }
    if group == "System Data" && name == "Persist" {
      return "System diagnostic history · Size only · Managed by macOS"
    }
    if group == "Manage Separately" {
      return "Delete unused VMs or images in the app itself"
    }
    if group == "Application caches" && name.lowercased().hasSuffix(".shipit") {
      return "May hold app data or development files you still need"
    }
    if inventorySize != nil {
      return (parent.path as NSString).abbreviatingWithTildeInPath + " · " + cleanSize(bytes)
        + " hosted packages"
    }
    return (id as NSString).abbreviatingWithTildeInPath
  }
  // Keep auxiliary probes available without mixing them with the main review rows.
  var supplementalMeasurement: Bool {
    group == CleanRules.inventory || (group == "System Data" && name == "powerlog")
  }
  var includedInCleanTotal: Bool {
    group != CleanRules.inventory && group != "Manage Separately"
      && !(group == "System Data" && ["powerlog", "uuidtext"].contains(name))
  }
  var selectableRuntime: Bool {
    guard group == CleanRules.runtime, let runtime else { return false }
    return runtime.deletable && runtime.runtimeBundlePath == id && runtime.sizeBytes == bytes
  }
  var managedExternally: Bool {
    group == CleanRules.inventory || group == CleanRules.runtime || group == "System Data" || group == "Manage Separately"
      || id.hasSuffix("/.codex/tmp")
  }
  var category: String {
    if group == SystemTrash.group || group == OrphanService.group { return group }
    if systemCleanup { return SystemClean.group }
    if group == SystemClean.installerGroup { return "Installers" }
    if group == CleanRules.inventory { return "Manage Separately" }
    if AIScan.manual(group) { return AIScan.section(group) }
    if group == CleanRules.other { return group }
    if group == CleanRules.slack { return "Communication" }
    if [CleanRules.npmLog, CleanRules.brew, CleanRules.runtime, CleanRules.gradle, CleanRules.distribution].contains(
      group)
    {
      return "Developer Tools"
    }
    if [
      "Application caches", CleanRules.assetCache, CleanRules.oldLog, CleanRules.update,
      "Browser cache",
    ].contains(group) {
      return "App Caches & Logs"
    }
    if group == Scan.sharedCache || group == CleanRules.systemLog { return "System Data" }
    if group == "Uninstalled App Leftovers" { return group }
    if ["Installers", "System Data", "Manage Separately"].contains(group) { return group }
    if group == "Developer caches" { return "Developer Tools" }
    let path = id.lowercased()
    if group == "AI caches" || group.hasPrefix("Codex ")
      || ["openai", "claude", "anthropic", "cursor", "ollama", "huggingface"].contains(
        where: path.contains)
    {
      return "AI Tools"
    }
    if ["telegram", "whatsapp", "slack", "discord", "wechat", "zoom.us", "microsoft.teams"]
      .contains(where: path.contains)
    {
      return "Communication"
    }
    if [
      "xcode", "developer", "jetbrains", "gradle", "npm", "homebrew", "swiftpm", "cocoapods", "pip",
      "yarn", "vscode",
    ].contains(where: path.contains) {
      return "Developer Tools"
    }

    if path.contains("diagnosticreports") || group == "System Data" { return "System Data" }
    return "App Caches & Logs"
  }
  func held(by running: Set<String>) -> Bool {
    // An inventory-only probe must never put an app on the Quit list.
    if group == CleanRules.inventory || systemCleanup { return false }
    if gradleLocked { return true }
    if group == AIScan.cursor { return running.contains("com.todesktop.230313mzl4w4u92") }
    if group == AIScan.claude { return running.contains("com.anthropic.claudefordesktop") }
    let key = name.lowercased()
    if group == "Browser cache" {
      return running.contains(id.contains("/Google/") ? "com.google.chrome" : "com.brave.browser")
    }
    if key == "sublime text" { return running.contains("com.sublimetext.4") }
    if group == CleanRules.slack { return running.contains("com.tinyspeck.slackmacgap") }
    if group == CleanRules.oldLog { return false }
    if id.contains("/Caches/Codex/") || group.hasPrefix("Codex ")
      || id.contains("/Application Support/Codex/") || id.contains("/.codex/")
    {
      return running.contains("com.openai.codex")
    }
    if id.contains("/Application Support/Cursor/") {
      return running.contains("com.todesktop.230313mzl4w4u92")
    }
    if id.contains("/Application Support/Code/") { return running.contains("com.microsoft.vscode") }
    if id.contains("/Application Support/Claude/") {
      return running.contains("com.anthropic.claudefordesktop")
    }
    if running.contains(key) { return true }
    let aliases = [
      "google": "com.google.chrome", "bravesoftware": "com.brave.browser",
      "microsoft": "com.microsoft.",
    ]
    if let prefix = aliases[key] { return running.contains { $0.hasPrefix(prefix) } }
    return running.contains { key.hasPrefix($0 + ".") || $0.hasPrefix(key + ".") }
  }
}
enum CleanupSelection {
  static func eligible(_ item: Item, running: Set<String>) -> Bool {
    !Exclusions.covers(item.id) && (!item.managedExternally || item.selectableRuntime)
      && !item.partial
      && !item.held(by: running)
  }
  static func bulk(_ items: [Item], running: Set<String>) -> Set<String> {
    Set(
      items.filter {
        !$0.systemCleanup && $0.group != OrphanService.group && $0.group != SystemTrash.group && $0.group != SystemClean.installerGroup && !AIScan.manual($0.group)
          && $0.group != CleanRules.other
          && eligible($0, running: running)
      }
      .map(\.id))
  }
  static func recommended(_ items: [Item], running: Set<String>) -> Set<String> {
    Set(
      items.filter { item in
        guard eligible(item, running: running), !item.app else { return false }
        switch item.group {
        case CleanRules.systemLog: return CleanRules.rotatedSystemLog(item.url)
        case Scan.sharedCache: return item.name == "dyld" && item.parent.path == Scan.simulator.path
        case "Codex Old Version": return Catalog.superseded(item.url)
        case "Application caches", CleanRules.assetCache, "Browser cache", CleanRules.update,
          CleanRules.oldLog, CleanRules.npmLog,
          CleanRules.slack, CleanRules.brew, CleanRules.codexTemp:
          return true
        case "AI caches":
          return [
            "cache", "code cache", "gpucache", "dawncache", "shadercache", "gpupersistentcache",
            "graphitedawncache", "dawnwebgpucache",
          ].contains(item.name.lowercased())
            && (item.id.contains("/Library/Application Support/")
              || item.id.contains("/Library/Caches/Codex/"))
        case "Developer caches":
          return item.id.contains("/Library/Caches/JetBrains/")
            && ["index", "caches"].contains(item.name)
        default: return false
        }
      }.map(\.id))
  }
}
enum CacheHolders {
  static func matches(_ item: Item, bundleID: String) -> Bool {
    !bundleID.isEmpty && !item.gradleLocked && item.held(by: [bundleID.lowercased()])
  }

  static func preview(_ names: [String]) -> String {
    names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and others" : "")
  }
}

struct CleanupReview: View {
  @SessionSetting("diskBannerDismissed") private var diskReminderDismissed = false
  @Environment(\.diskAccess) private var diskAccess
  @SessionSetting("eraseCaches") var eraseCaches = false
  @ObservedObject var store: Store
  private var expanded: Set<String> {
    get { store.reviewState.sections }
    nonmutating set { store.reviewState.sections = newValue }
  }
  @State var confirm = false
  @State var running = Set<String>()
  @SessionSetting("cleanupRevision") private var revision = 0
  @State private var copied = false
  @State private var quitting = [NSRunningApplication]()
  @State private var confirmQuit = false
  func holdingApps() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter { app in
      guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier != getpid(),
        let id = app.bundleIdentifier?.lowercased()
      else { return false }
      return store.rows.contains { CacheHolders.matches($0, bundleID: id) }
    }.sorted {
      ($0.localizedName ?? $0.bundleIdentifier ?? "").localizedStandardCompare(
        $1.localizedName ?? $1.bundleIdentifier ?? "") == .orderedAscending
    }
  }
  var groups: [(String, String)] {
    [
      (
        "App Caches & Logs",
        "App, browser and cloud caches plus old logs. Sign-ins and browsing history are kept"
      ),
      (
        "Communication",
        "Chat app caches. Some attachments may no longer be available for download."
      ),
      (
        "Developer Tools",
        "Caches of Xcode, SwiftPM, Node.js and other developer tools. The first build after cleaning takes a little longer"
      ),
      (
        "AI Tools",
        "AI app caches and old tool versions. Conversations, projects and local models are kept"
      ),
      (CleanRules.other, "Review individually. These folders may include offline content."),
      (
        "Installers",
        "Disk images and installation packages in Downloads. Keep anything you may need again."
      ),
      (
        "Uninstalled App Leftovers",
        "Files left by deleted apps. Some may hold settings or data you want, so pick what to remove"
      ),
      (
        "System Data",
        "System caches and old compressed logs. Backups on your backup disk are untouched"
      ),
      (OrphanService.group, "Review each inactive service file. Moving it to Trash affects all users."),
      (SystemTrash.group, "Move entire folders to Trash. Sound libraries may include your own loops or presets."),
      (SystemClean.group, "Review files individually. Deletion requires administrator approval and bypasses Trash."),
      (
        "Manage Separately",
        "Shown for size only. Lykos won’t clean these. Manage them in their app or System Settings"
      ),
    ]
  }
  var eligible: [Item] {
    store.rows.filter { CleanupSelection.eligible($0, running: running) }
  }
  var recommended: Set<String> { CleanupSelection.recommended(store.rows, running: running) }
  func refreshRunning() {
    running = Set(
      NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
    store.selection.formIntersection(Set(eligible.map(\.id)))
  }
  var bytes: Int64 { store.chosen.reduce(0) { $0 + $1.bytes } }
  private var cleanEstimate: String {
    let selected = bytes
    let label = cleanSize(selected) + " cleanable"
    guard selected > 0, let projected = StorageReading.read().projectedFree(reclaiming: selected)
    else { return label }
    return label + " · " + cleanSize(projected) + " free after"
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(localized("Ready to clean")).font(
          .system(size: 22, weight: .bold, design: .rounded)
        ).foregroundStyle(.white.opacity(0.93)).accessibilityAddTraits(.isHeader)
        Spacer()
        HStack(spacing: 17) {
          Button {
            let paste = NSPasteboard.general
            paste.clearContents()
            copied = paste.setString(
              ReviewReport.make(
                rows: store.rows, selected: store.selection, running: running,
                ai: false),
              forType: .string)
            Task {
              try? await Task.sleep(for: .seconds(2))
              copied = false
            }
          } label: {
            Image(systemName: copied ? "checkmark" : "square.on.square")
          }.accessibilityLabel(copied ? "Copied" : "Copy List for Agent").help(
            "Copy List for Agent")
          Button {
            store.scan("Clean", openReview: true)
          } label: {
            Image(systemName: "arrow.clockwise")
          }.accessibilityLabel("Scan again").help("Scan again")
          Button {
            store.review = false
          } label: {
            Image(systemName: "xmark.circle.fill").font(.system(size: 18))
          }.accessibilityLabel("Close").help("Close").keyboardShortcut(.cancelAction)
        }.foregroundStyle(.white.opacity(0.62))
      }
      HStack(spacing: 5) {
        Text(cleanEstimate).help("Estimated available space after emptying Trash, including reclaimable storage.")
        if store.rows.contains(where: { $0.partial })
          || diskAccess.suggestSettings
        {
          Text("·")
          Text("Some caches were skipped").padding(.trailing, 3)
          if diskAccess.suggestSettings && !diskReminderDismissed {
            Button("Enable Disk Access") { openDiskSettings() }.foregroundStyle(Color(rgb: 0x89b7df))
          }
        }
        let holders = holdingApps()
        let held = holders.count
        if held > 0 {
          let names = holders.compactMap { $0.localizedName ?? $0.bundleIdentifier }
          let preview = CacheHolders.preview(names)
          Text("·")
          ViewThatFits(in: .horizontal) {
            Text("\(preview): \(held) apps holding cache").fixedSize()
            Text("\(held) apps holding cache").fixedSize()
          }.help(names.joined(separator: "\n"))
            .accessibilityValue(names.formatted(.list(type: .and)))
          Text("·")
          Button(DryRun.title("Quit")) {
            quitting = holders
            confirmQuit = true
          }.foregroundStyle(Color(rgb: 0x89b7df))
            .alert("Quit apps holding caches?", isPresented: $confirmQuit) {
              Button("Cancel", role: .cancel) {}
              if !quitting.isEmpty {
                Button(DryRun.title("Quit apps")) {
                  if DryRun.preview("Quit apps", "Running applications using caches") { return }
                  let current = holdingApps()
                  for app in quitting where !app.isTerminated && current.contains(app) {
                    app.terminate()
                  }
                }
              }
            } message: {
              Text(
                quitting.isEmpty
                  ? "Only background services or Lykos are using these items."
                  : "Save your work first. Lykos will request a normal quit from "
                    + quitting.compactMap { $0.localizedName ?? $0.bundleIdentifier }.formatted(.list(type: .and))
                    + ". Choose Recommended again after the apps close.")
            }
        }
      }.font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
      ScrollView {
        LazyVStack(spacing: 7) {
          ForEach(groups.indices, id: \.self) { i in
            let group = groups[i]
            let items = store.rows.filter {
              $0.category == group.0
            }
            if !items.isEmpty { section(group.0, group.1, items) }
          }
          if store.rows.isEmpty { Text("No matching items found.").padding(50) }
        }.padding(.bottom, 18)
      }.mask(
        LinearGradient(stops: [.init(color: .white, location: 0.97), .init(color: .clear, location: 1)],
                       startPoint: .top, endPoint: .bottom)
      ).padding(.top, 17).padding(.bottom, 6)
      HStack {
        Text(localized("{value} selected", String(CleanCluster.reviewCount(store.chosen))))
        HStack(spacing: 5) {
          Button("All") {
            store.selection.formUnion(CleanupSelection.bulk(store.rows, running: running))
          }.help(
            "Select eligible items, including app leftovers and removable simulator runtimes. Review the selection before cleaning."
          )
          .accessibilityLabel(localized("Select all"))
          Text("·")
          Button("None") { store.selection = [] }.accessibilityLabel(localized("Clear selection"))
          Text("·")
          Button("Recommended") { store.selection = recommended }.disabled(
            store.selection == recommended
          ).accessibilityLabel(localized("Restore recommended"))
        }.foregroundStyle(Color(rgb: 0x89b7df))
        Spacer()
        if store.chosen.contains(where: { $0.systemCleanup || $0.runtime != nil })
          || (eraseCaches && store.chosen.contains(where: { $0.disposableCache() })) {
          Label(localized("Delete permanently"), systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.red).help(localized("Permanent deletion bypasses Trash and cannot be undone."))
        }
        Button(
          DryRun.title(store.selection.isEmpty
            ? "Nothing selected" : CacheRemoval.title(store.chosen, enabled: eraseCaches))
        ) {
          if !store.previewRemoval(CacheRemoval.permanentIDs(store.chosen, enabled: eraseCaches)) { confirm = true }
        }
        .buttonStyle(Pill(compact: true)).disabled(
          store.selection.isEmpty
        ).opacity(store.selection.isEmpty ? 0.5 : 1)
      }
    }.padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 16)
      .onAppear { refreshRunning() }.onChange(of: revision) { refreshRunning() }
      .onReceive(
        NSWorkspace.shared.notificationCenter.publisher(
          for: NSWorkspace.didLaunchApplicationNotification)
      ) { _ in refreshRunning() }
      .onReceive(
        NSWorkspace.shared.notificationCenter.publisher(
          for: NSWorkspace.didTerminateApplicationNotification)
      ) { _ in refreshRunning() }
      .sheet(isPresented: $confirm) {
        Confirmation(
          store: store, visible: $confirm,
          permanent: CacheRemoval.permanentIDs(store.chosen, enabled: eraseCaches))
      }
      .alert(
        "Lykos",
        isPresented: Binding(get: { !store.message.isEmpty }, set: { _ in store.message = "" })
      ) {
        Button("OK") { store.message = "" }
      } message: {
        Text(store.message)
      }
  }
  private var managedMarker: some View {
    RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.055))
      .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.24)))
      .overlay(Circle().fill(.white.opacity(0.5)).frame(width: 4, height: 4))
      .frame(width: 15, height: 15).frame(width: 21)
      .accessibilityLabel(localized("Managed separately"))
  }

  func section(_ title: String, _ subtitle: String, _ items: [Item]) -> some View {
    let manual =
      title == OrphanService.group || title == SystemTrash.group || title == SystemClean.group || title == CleanRules.other
      || items.contains { AIScan.manual($0.group) }
    let ids = Set(
      items.filter { CleanupSelection.eligible($0, running: running) }.map(\.id))
    let selected = store.selection.intersection(ids)
    let counted = items.filter {
      !["powerlog", "uuidtext"].contains($0.name) || $0.group != "System Data"
    }
    let amount = ReviewAmount(counted, selectedIDs: selected)
    let available = counted.filter { ids.contains($0.id) }
    let availableCount = CleanCluster.reviewCount(available)
    let selectedCount = CleanCluster.reviewCount(available.filter { selected.contains($0.id) })
    // Checkbox state counts rows. Dart's folder estimate also includes non-selectable files.
    let allSelected = !selected.isEmpty && selected == ids
    let amountLabel =
      allSelected && !counted.contains { $0.inventorySize != nil || $0.partial || $0.managedExternally }
      ? cleanSize(amount.total) : amount.label
    return VStack(spacing: 8) {
      HStack(spacing: 10) {
        Button {
          if manual {
            expanded.insert(title)
            return
          }
          if selected == ids {
            store.selection.subtract(ids)
          } else {
            store.selection.formUnion(ids)
          }
        } label: {
          if title == "Manage Separately" {
            managedMarker
          } else {
            Image(systemName: selected.isEmpty ? "square" :
              allSelected ? "checkmark.square.fill" : "minus.square.fill")
              .font(.system(size: 17)).foregroundStyle(
                selected.isEmpty ? Color.secondary : Color(rgb: 0x89b7df))
          }
        }.disabled(ids.isEmpty && !manual).help(
          manual ? "Review items individually" : "Toggle selection")
        Button {
          if !expanded.insert(title).inserted { expanded.remove(title) }
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Text(localized(title)).font(.system(size: 13, weight: .semibold)).offset(y: -1)
              Text(subtitle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.60))
                .lineLimit(1)
                .truncationMode(.tail)
            }
            Spacer()
            if title != "Manage Separately" {
              Text(amountLabel).fontWeight(.semibold)
                .help(
                  "Selected: " + cleanSize(amount.selected) + " · Total including locked items: "
                    + cleanSize(amount.total)
                )
                .foregroundStyle(Color(rgb: 0x93bfe7))
            }
            Image(systemName: expanded.contains(title) ? "chevron.up" : "chevron.down")
          }.contentShape(Rectangle())
        }.accessibilityLabel(title).accessibilityValue(
          title == "Manage Separately"
            ? subtitle : subtitle + ", \(selectedCount)/\(availableCount) selected, \(amountLabel)"
        ).help(expanded.contains(title) ? "Collapse" : "Expand")
      }.frame(minHeight: 35)
      if expanded.contains(title) {
        let supplemental = items.filter(\.supplementalMeasurement)
        let groups = CleanCluster.ordered(items.filter { !$0.supplementalMeasurement })
        let shown =
          store.reviewState.shownSections.contains(title) ? groups.count : min(40, groups.count)
        ForEach(groups.prefix(shown)) { group in
          let item = group.first
          if item.group == CleanRules.systemLog {
            systemLogs(group.items, ids)
          } else if group.items.count == 1 {
            detail(item, enabled: ids.contains(item.id))
          } else {
            cluster(item.logSource ?? item.group, group.id, group.items, ids)
          }
        }
        if shown < groups.count {
          Button {
            store.reviewState.shownSections.insert(title)
          } label: {
            Text("Show \(groups.count - shown) more").font(.system(size: 12, weight: .semibold))
              .foregroundStyle(Color(rgb: 0x93bfe7)).frame(maxWidth: .infinity, minHeight: 28)
              .contentShape(Rectangle())
          }
        }
        if !supplemental.isEmpty {
          DisclosureGroup(
            localized("Other measured items ({value})", String(supplemental.count)),
            isExpanded: Binding(
              get: { store.reviewState.measurements.contains(title) },
              set: { open in
                if open { store.reviewState.measurements.insert(title) }
                else { store.reviewState.measurements.remove(title) }
              })
          ) {
            ForEach(supplemental) { row in detail(row, enabled: false) }
          }.font(.system(size: 12, weight: .medium)).padding(.leading, 28)
        }
      }
    }.padding(.top, 12).padding(.bottom, expanded.contains(title) ? 18 : 12)
      .padding(.horizontal, 14).background(
      .white.opacity(0.036), in: RoundedRectangle(cornerRadius: 12))
  }

  private func systemLogs(_ files: [Item], _ eligible: Set<String>) -> some View {
    let ids = eligible.intersection(files.map(\.id))
    let chosen = ids.intersection(store.selection)
    let key = CleanRules.systemLog
    let open = expanded.contains(key)
    let amount = ReviewAmount(files, selectedIDs: chosen)
    return VStack(spacing: 6) {
      HStack(spacing: 12) {
        Button {
          if chosen == ids { store.selection.subtract(ids) } else { store.selection.formUnion(ids) }
        } label: {
          Image(
            systemName: chosen.isEmpty
              ? "square" : chosen == ids ? "checkmark.square.fill" : "minus.square.fill"
          )
          .font(.system(size: 16)).foregroundStyle(
            chosen.isEmpty ? Color.secondary : Color(rgb: 0x89b7df))
        }.disabled(ids.isEmpty).accessibilityLabel(localized("Toggle {value}", localized(key)))
        Button {
          if open { expanded.remove(key) } else { expanded.insert(key) }
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(localized(key)).fontWeight(.medium)
              Text("/private/var/log").font(.system(size: 11, design: .monospaced)).foregroundStyle(
                .secondary)
            }
            Spacer()
            Text(cleanSize(amount.total)).foregroundStyle(.secondary)
            Image(systemName: open ? "chevron.up" : "chevron.down")
          }.contentShape(Rectangle())
        }.accessibilityLabel(localized(key)).accessibilityValue(
          "\(chosen.count)/\(files.count) selected, " + amount.label
        )
        .help("Review compressed installer and Wi-Fi logs older than seven days")
        Button {
          NSWorkspace.shared.activateFileViewerSelecting(files.map(\.url))
        } label: {
          Image(systemName: "folder")
        }.accessibilityLabel(localized("Show in Finder") + " · " + localized(key))
      }.padding(.leading, 30).font(.system(size: 12)).frame(height: 33).offset(y: 2)
      if open {
        ForEach(files.sorted { $0.name < $1.name }) { file in
          detail(file, enabled: ids.contains(file.id)).padding(.leading, 25)
        }
      }
    }
  }

  func cluster(_ label: String, _ key: String, _ values: [Item], _ eligible: Set<String>)
    -> some View
  {
    let ids = eligible.intersection(values.map(\.id))
    let chosen = ids.intersection(store.selection)
    let amount = ReviewAmount(values, selectedIDs: chosen)
    let open = expanded.contains(key)
    let runtime = label == "Codex Runtime Install"
    return VStack(spacing: 6) {
      HStack(spacing: 12) {
        Button {
          if chosen == ids { store.selection.subtract(ids) } else { store.selection.formUnion(ids) }
        } label: {
          Image(
            systemName: chosen.isEmpty
              ? "square"
              : chosen == ids ? "checkmark.square.fill" : "minus.square.fill"
          )
          .font(.system(size: 16)).foregroundStyle(
            chosen.isEmpty ? Color.secondary : Color(rgb: 0x8ab9df))
        }.disabled(ids.isEmpty).accessibilityLabel(localized("Toggle {value}", localized(label)))
        Button {
          if runtime {
            AIReviewGroup.caches.toggleSelection(values, eligible: ids, selection: &store.selection)
          } else if open {
            expanded.remove(key)
          } else {
            expanded.insert(key)
          }
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 3) {
              Text(label).fontWeight(.medium)
              Text(
                values.first?.group == CleanRules.oldLog || values.first?.group == CleanRules.npmLog
                  ? "Old application logs"
                  : label == CleanRules.update
                    ? "Downloaded updater packages"
                    : localized("May hold app data or development files you still need")
              ).foregroundStyle(.secondary)
            }
            Spacer()
            if !runtime {
              Text("\(amount.count) items · " + amount.label)
              Image(systemName: open ? "chevron.up" : "chevron.down")
            }
          }.contentShape(Rectangle())
        }.accessibilityLabel(label)
          .accessibilityHint(runtime ? localized("May hold app data or development files you still need") : "")
          .accessibilityValue(
          "\(chosen.count)/\(ids.count) selected, \(amount.label)")
        if runtime {
          Button {
            if open { expanded.remove(key) } else { expanded.insert(key) }
          } label: {
            Text(cleanSize(amount.total))
          }.accessibilityLabel(localized(open ? "Collapse {value}" : "Expand {value}", localized("Runtime installers")))
            .help(localized("Review individually"))
          let excluded = values.allSatisfy { Exclusions.localPaths.contains($0.id) }
          Button {
            let paths = Set(values.map(\.id))
            Exclusions.localPaths = Array(ExclusionActions.setting(
              paths, excluded: !excluded, in: Set(Exclusions.localPaths)))
            revision += 1
          } label: {
            Image(systemName: excluded ? "shield.fill" : "shield")
          }
          .help(localized(excluded ? "Remove exclusion" : "Exclude from cleaning"))
          Button {
            NSWorkspace.shared.activateFileViewerSelecting(values.map(\.url))
          } label: {
            Image(systemName: "folder")
          }.help(localized("Show in Finder"))
        }
      }.padding(.leading, 30).font(.system(size: 12)).frame(height: 33).offset(y: 2)
      if open {
        ForEach(values) { item in detail(item, enabled: ids.contains(item.id)).padding(.leading, 25)
        }
      }
    }
  }
  private func runningCacheHelp(_ item: Item) -> String {
    let names = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
      guard let id = app.bundleIdentifier, CacheHolders.matches(item, bundleID: id) else { return nil }
      return app.localizedName ?? id
    }
    return Set(names).sorted().joined(separator: "\n")
  }

  func detail(_ item: Item, enabled: Bool) -> some View {
    let toggleSelection = {
      guard enabled else { return }
      if !store.selection.insert(item.id).inserted { store.selection.remove(item.id) }
    }
    return HStack(spacing: 12) {
      if enabled {
        Toggle(
          item.id,
          isOn: Binding(
            get: { store.selection.contains(item.id) },
            set: { on in
              if on { store.selection.insert(item.id) } else { store.selection.remove(item.id) }
            })
        ).toggleStyle(AppCheckStyle(accent: Color(rgb: 0x89b7df))).labelsHidden().help(item.id)
      } else {
        if item.group == CleanRules.inventory || item.group == "Manage Separately" || (item.group == "System Data" && ["powerlog", "uuidtext"].contains(item.name)) {
          managedMarker
        } else {
          RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.08))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.3)))
            .overlay(Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(.white.opacity(0.82)))
            .frame(width: 15, height: 15).frame(width: 21)
            .accessibilityLabel(localized("Locked"))
        }
      }
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            Text(item.group == CleanRules.systemLog ? item.name : item.reviewName).fontWeight(
              .regular
            )
            .lineLimit(1).truncationMode(.middle)
            if Exclusions.covers(item.id) {
              Text("Excluded").foregroundStyle(.secondary)
            } else if item.held(by: running) {
              Text(item.gradleLocked ? "Gradle is using this cache" : "In use")
                .foregroundStyle(.white.opacity(0.78))
                .help(item.gradleLocked ? "Gradle is using this cache" : runningCacheHelp(item))
            }
          }.font(.system(size: 12))
          Text(item.cleanupDescription).help(item.id).font(
            .system(size: 11, design: item.managedExternally ? .default : .monospaced)
          ).lineLimit(1).truncationMode(.middle).foregroundStyle(.white.opacity(0.74))
        }
        Spacer()
        if AIScan.manual(item.group) {
          Text(Date(timeIntervalSince1970: Double(item.stamp.seconds)), style: .date)
            .font(.caption).foregroundStyle(.secondary).help("Last modified")
        }
        Text((item.partial ? "≥ " : "") + cleanSize(max(1000, item.reviewBytes))).font(
          .system(size: 12, weight: .regular)
        ).foregroundStyle(.white.opacity(0.74))
      }.frame(maxWidth: .infinity).contentShape(Rectangle())
        .onTapGesture(perform: toggleSelection)
        .accessibilityActions {
          if enabled {
            Button(localized(store.selection.contains(item.id) ? "Deselect" : "Select"),
              action: toggleSelection)
          }
        }
      Button {
        Exclusions.localPaths = ExclusionActions.toggling(item.id, in: Exclusions.localPaths)
        revision += 1
      } label: {
        Image(systemName: Exclusions.localPaths.contains(item.id) ? "shield.fill" : "shield").font(.system(size: 13))
      }
      .accessibilityLabel(Exclusions.localPaths.contains(item.id) ? "Remove exclusion" : "Exclude from cleaning")
      .help(Exclusions.localPaths.contains(item.id) ? "Remove exclusion" : "Exclude from cleaning")
      if item.runtime == nil {
        Button {
          reveal(item)
        } label: {
          Image(systemName: "folder").font(.system(size: 13))
        }.accessibilityLabel("Show in Finder").help(localized("Show in Finder"))
      } else {
        // Reserve the Finder column for runtimes managed through simctl.
        Color.clear.frame(width: 15).accessibilityHidden(true)
      }
    }.font(.system(size: 12)).padding(.leading, 27).frame(height: 33).offset(y: 2).foregroundStyle(.white.opacity(0.8))

  }
}

enum CleanCluster {
  struct Group: Identifiable {
    let id: String
    let first: Item
    var items: [Item]
  }
  // Page visible groups, never the underlying records used for selection and totals.
  static func before(_ a: Item, _ b: Item) -> Bool {
    if a.reviewBytes != b.reviewBytes { return a.reviewBytes > b.reviewBytes }
    let order = a.reviewName.localizedStandardCompare(b.reviewName)
    return order == .orderedSame ? a.id < b.id : order == .orderedAscending
  }
  static func ordered(_ items: [Item]) -> [Group] {
    var indices = [String: Int]()
    var groups = [Group]()
    for item in items.filter(\.includedInCleanTotal) + items.filter({ !$0.includedInCleanTotal }) {
      let id = key(item)
      if let index = indices[id] {
        groups[index].items.append(item)
      } else {
        indices[id] = groups.count
        groups.append(Group(id: id, first: item, items: [item]))
      }
    }
    return groups
  }
  // The review counts the system log group once. Confirmation and removal still enumerate files.
  static func reviewCount(_ items: [Item]) -> Int {
    let archives = items.filter { $0.group == CleanRules.systemLog }.count
    return items.count - max(0, archives - 1)
  }
  static func key(_ item: Item) -> String {
    if item.group == CleanRules.npmLog { return CleanRules.npmLog }
    if item.group == CleanRules.systemLog { return CleanRules.systemLog }
    if let source = item.logSource { return "logs:" + source }
    if item.group == "Codex Runtime Install" { return item.group + ":" + item.parent.path }
    if item.group == CleanRules.update { return item.group + ":" + item.parent.path }
    return item.id
  }
}
