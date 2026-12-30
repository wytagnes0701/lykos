import SwiftUI

enum AIReviewGroup: String, CaseIterable, Identifiable {
  case caches = "Caches and temporary files"
  case versions = "Old versions"
  case codex = "Codex chats"
  case cursor = "Cursor saved transcripts"
  case claude = "Claude chats"
  case pi = "Pi chats"
  case worktrees = "Codex worktrees"
  case additional = "Additional caches"
  var id: String { rawValue }
  var title: String {
    let label = localized(rawValue)
    return self == .claude ? label.replacingOccurrences(of: "Claude", with: "Claude Code") : label
  }
  var primary: Bool { self == .caches || self == .versions }
  var personal: Bool { !primary && self != .additional }
  var ages: [Int] { self == .worktrees ? [30, 90, 120] : [15, 30, 90, 120] }
  static func classify(_ item: Item) -> Self {
    switch item.group {
    case AIScan.codex, AIScan.archived: return .codex
    case AIScan.cursor: return .cursor
    case AIScan.claude: return .claude
    case AIScan.pi: return .pi
    case AIScan.worktree: return .worktrees
    case "Codex Old Version": return .versions
    case CleanRules.codexTemp, "Codex Runtime Install": return .caches
    default: return item.id.contains("/Library/Caches/Codex/") ? .caches : .additional
    }
  }
  static func summary(_ rows: [Item]) -> String {
    ScanSummary.AISources(rows).label
  }
  struct Entry: Identifiable {
    let id: String
    let files: [Item]
    var bytes: Int64 { AIReviewGroup.inventoryBytes(files) }
    var paths: Set<String> { Set(files.map(\.id)) }
  }
  func entries(_ items: [Item]) -> [Entry] {
    guard personal else { return items.map { Entry(id: $0.id, files: [$0]) } }
    return Dictionary(grouping: items, by: AIScan.threadID).map { id, files in
      Entry(id: id, files: files.sorted { $0.id < $1.id })
    }.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
  }
  func toggleSelection(_ items: [Item], eligible: Set<String>, selection: inout Set<String>) {
    let paths = Set(entries(items).filter { $0.paths.isSubset(of: eligible) }.flatMap { $0.paths })
    if paths.isSubset(of: selection) {
      selection.subtract(paths)
    } else {
      selection.formUnion(paths)
    }
  }
  func displayCount(_ rows: [Item]) -> Int {
    return count(rows)
  }
  func count(_ rows: [Item]) -> Int {
    self == .codex ? Set(rows.map(AIScan.threadID)).count : rows.count
  }
  var ageMenuWidth: CGFloat {
    self == .worktrees && ["fr", "es", "pt-BR"].contains(Language.current) ? 226 : 186
  }
  static func ageTitle(_ days: Int) -> String {
    days == 0 ? localized("Don't list") : localized("Older than {value} days", String(days))
  }
  func countTitle(_ n: Int) -> String {
    if self == .worktrees {
      if n == 0 { return localized("No worktrees") }
      return n == 1 ? localized("1 worktree") : localized("{value} worktrees", String(n))
    }
    if n == 0 { return localized("No chats") }
    return n == 1 ? localized("1 chat") : localized("{value} chats", String(n))
  }
  func ageSummary(_ rows: [Item]) -> String {
    let title = countTitle(count(rows))
    return rows.isEmpty ? title : title + " · " + Self.size(rows)
  }
  func emptyAgeDescription(_ days: Int) -> String {
    localized(
      self == .worktrees ? "No worktrees older than {value} days"
        : "No chats last updated more than {value} days ago", String(days))
  }
  func listed(_ rows: [Item], age: Int, now: Date = Date()) -> [Item] {
    guard personal else { return rows }
    guard ages.contains(age) else { return [] }
    let cutoff = AIScan.Cutoff(days: age, now: now)
    if self == .codex {
      return Dictionary(grouping: rows, by: AIScan.threadID).values
        .filter { files in files.allSatisfy { cutoff.includes($0.stamp) } }
        .sorted {
          let a = $0.map { $0.stamp.seconds }.max() ?? 0
          let b = $1.map { $0.stamp.seconds }.max() ?? 0
          return a == b ? AIScan.threadID($0[0]) < AIScan.threadID($1[0]) : a < b
        }
        .flatMap { $0.sorted { $0.id < $1.id } }
    }
    return rows.filter { cutoff.includes($0.stamp) }.sorted {
      $0.stamp.seconds == $1.stamp.seconds ? $0.id < $1.id : $0.stamp.seconds < $1.stamp.seconds
    }
  }
  static func inventoryBytes(_ rows: [Item]) -> Int64 {
    var counted = Set<String>()
    return rows.reduce(Int64(0)) { total, row in
      guard let storage = row.chatStorage else { return total + row.bytes }
      return total + storage.logical
        + (counted.insert(storage.thread).inserted ? storage.indexed : 0)
    }
  }
  static func size(_ rows: [Item], filesOnly: Bool = false) -> String {
    let bytes = filesOnly ? rows.reduce(Int64(0)) { $0 + $1.bytes } : inventoryBytes(rows)
    if bytes == 0 { return "0 bytes" }
    if bytes >= 1_000_000 && bytes < 1_000_000_000 {
      return (Double(bytes) / 1e6).formatted(.number.precision(.fractionLength(0...1))) + " MB"
    }
    return cleanSize(bytes)
  }
}

private struct AgeAnchor: PreferenceKey {
  static let defaultValue: Anchor<CGRect>? = nil
  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = nextValue() ?? value
  }
}

struct AIReview: View {
  @ObservedObject var store: Store
  private var ages: [AIReviewGroup: Int] {
    get { store.reviewState.ages }
    nonmutating set { store.reviewState.ages = newValue }
  }
  private var expanded: Set<AIReviewGroup> {
    get { store.reviewState.groups }
    nonmutating set { store.reviewState.groups = newValue }
  }
  private var runtimeOpen: Bool {
    get { store.reviewState.runtimeOpen }
    nonmutating set { store.reviewState.runtimeOpen = newValue }
  }
  private var extra: Bool {
    get { store.reviewState.extra }
    nonmutating set { store.reviewState.extra = newValue }
  }
  @State private var projectSummary = ""
  private var listedThreads: Set<String> {
    guard let age = ages[.codex] else { return [] }
    return Set(AIReviewGroup.codex.listed(groups[.codex] ?? [], age: age).map(AIScan.threadID))
  }
  @State private var agePicker: AIReviewGroup?
  @State private var confirm = false
  @State private var copied = false
  @State private var databases = false
  @State private var running = Set<String>()
  @SessionSetting("cleanupRevision") private var revision = 0
  private let accent = Color(rgb: 0x86b8df)
  private var groups: [AIReviewGroup: [Item]] {
    Dictionary(grouping: store.rows, by: AIReviewGroup.classify)
  }
  private var shown: [Item] {
    groups.flatMap { key, rows -> [Item] in
      if key == .additional && !extra { return [] }
      return key.listed(rows, age: ages[key] ?? 0)
    }
  }
  private var selectedGroups: [AIReviewGroup] {
    let keys = Set(store.chosen.map(AIReviewGroup.classify))
    return AIReviewGroup.allCases.reversed().filter(keys.contains)
  }
  private var reviewSummary: String {
    let selected = !store.selection.isEmpty
    let rows =
      selected
      ? store.chosen
      : shown.filter {
        $0.aiRetention?.locked != true && CleanupSelection.eligible($0, running: running)
      }
    let keys = Set(rows.map(AIReviewGroup.classify))
    let names = AIReviewGroup.allCases.filter(keys.contains).map {
      $0.title
    }
    return AIReviewGroup.size(rows, filesOnly: selected) + (selected ? " to clean" : " found")
      + (names.isEmpty ? "" : " · " + names.joined(separator: ", "))
  }
  private func refresh() {
    running = Set(
      NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
    store.selection.formIntersection(
      shown.filter { $0.aiRetention?.locked != true && CleanupSelection.eligible($0, running: running) }.map(\.id))
  }
  private func copyList() {
    let board = NSPasteboard.general
    board.clearContents()
    copied = board.setString(
      ReviewReport.make(rows: shown, selected: store.selection, running: running, ai: true),
      forType: .string)
    Task {
      try? await Task.sleep(for: .seconds(2))
      copied = false
    }
  }
  @ViewBuilder private var options: some View {
    Button("Scan again") { store.scan("AI") }
    if let others = groups[.additional] {
      Button(extra ? "Hide additional caches" : "Show additional caches") {
        extra.toggle()
        if !extra { store.selection.subtract(others.map(\.id)) }
      }
    }
    Button("Database maintenance…") { databases = true }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 17) {
        Text(localized("AI Tool Cleanup & Care")).foregroundStyle(.white).font(
          .system(size: 22, weight: .bold)
        )
        .accessibilityAddTraits(.isHeader)
        .help("Right-click for more AI options")
        .contextMenu { options }
        .accessibilityActions { options }
        Spacer()
        Button(action: copyList) {
          Image(systemName: copied ? "checkmark" : "square.on.square").font(.system(size: 13))
        }
        .accessibilityLabel(copied ? "Copied" : "Copy List for Agent").help("Copy List for Agent")
        Button {
          store.review = false
        } label: {
          Image(systemName: "xmark.circle.fill").font(.system(size: 18))
        }
        .accessibilityLabel("Close").help("Close")
        .keyboardShortcut(agePicker == nil ? .cancelAction : nil)
      }.foregroundStyle(.white.opacity(0.62))
      if store.rows.contains(where: { $0.aiRetention?.locked == true }) {
        Label(localized("Active or unverified data is protected."), systemImage: "lock")
          .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
      }
      Text(reviewSummary)
        .font(.system(size: 12)).lineLimit(1).foregroundStyle(.white.opacity(0.76)).padding(.top, 3)
      ScrollView {
        VStack(alignment: .leading, spacing: 19) {
          let categories = AIReviewGroup.allCases.filter { groups[$0] != nil }
          let primary = categories.filter { $0.primary || ($0 == .additional && extra) }
          let personal = categories.filter(\.personal)
          if !primary.isEmpty {
            block(
              "Caches and old versions",
              "Caches can be rebuilt and old versions are no longer used", primary)
          }
          if !personal.isEmpty {
            block(
              "Chats and worktrees", "Review chats, archived copies and worktrees one by one",
              personal)
          }
          if primary.isEmpty && personal.isEmpty {
            Text(
              groups[.additional] == nil
                ? "Nothing to clean"
                : "Right-click the title to review additional caches."
            )
            .foregroundStyle(.secondary).padding()
          }
        }.padding(.top, 33).padding(.bottom, 14)
      }
      if !store.selection.isEmpty {
        HStack {
          Text(localized("{value} selected", String(selectedGroups.count))).font(
            .system(size: 13, weight: .medium))
          if store.chosen.contains(where: { ($0.chatStorage?.indexed ?? 0) > 0 }) {
            Text("Related history stays on this Mac").font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Button {
            if !store.previewRemoval() { confirm = true }
          } label: {
            Text(
              DryRun.title(localized("Move {value} to Trash", AIReviewGroup.size(store.chosen, filesOnly: true)))
            )
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(.black)
            .padding(.horizontal, 20).frame(minWidth: 200, minHeight: 40)
            .background(.white, in: Capsule())
          }
          .buttonStyle(.plain).disabled(store.selection.isEmpty).opacity(
            store.selection.isEmpty ? 0.5 : 1)
        }.padding(.top, 10)
      }
    }.padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 16)
      .accessibilityElement(children: agePicker == nil ? .contain : .ignore)
      .allowsHitTesting(agePicker == nil)
      .accessibilityHidden(agePicker != nil)
      .overlayPreferenceValue(AgeAnchor.self) { anchor in
        if let key = agePicker, let anchor {
          GeometryReader { proxy in
            let rect = proxy[anchor]
            let height = CGFloat(key.ages.count * 40 + 39)
            let y =
              rect.maxY + 4 + height <= proxy.size.height - 8
              ? rect.maxY + 4 : rect.minY - height - 4
            Color.black.opacity(0.001).ignoresSafeArea().onTapGesture { agePicker = nil }
              .accessibilityHidden(true)
            AgeChoices(group: key, rows: groups[key] ?? [], selected: ages[key] ?? 0) {
              days in
              let rows = groups[key] ?? []
              store.reviewState.applyAge(days, to: key, rows: rows, selection: &store.selection)
              agePicker = nil
            } dismiss: {
              agePicker = nil
            }
            .offset(
              x: min(rect.minX, proxy.size.width - key.ageMenuWidth - 8),
              y: max(8, min(y, proxy.size.height - height - 8)))
          }
        }
      }
      .task(id: listedThreads) {
        projectSummary = ""
        let ids = listedThreads
        guard !ids.isEmpty else { return }
        let work = Task.detached(priority: .utility) { AIScan.projectSummary(home, threads: ids) }
        let result = await withTaskCancellationHandler {
          await work.value
        } onCancel: {
          work.cancel()
        }
        if !Task.isCancelled { projectSummary = result }
      }
      .onAppear { refresh() }.onChange(of: revision) { refresh() }
      .onReceive(
        NSWorkspace.shared.notificationCenter.publisher(
          for: NSWorkspace.didLaunchApplicationNotification)
      ) { _ in refresh() }
      .onReceive(
        NSWorkspace.shared.notificationCenter.publisher(
          for: NSWorkspace.didTerminateApplicationNotification)
      ) { _ in refresh() }
      .sheet(isPresented: $confirm) { Confirmation(store: store, visible: $confirm) }
      .sheet(isPresented: $databases) { DatabaseReview() }
      .alert(
        appWindowName,
        isPresented: Binding(
          get: { !store.message.isEmpty }, set: { if !$0 { store.message = "" } })
      ) {
        Button("OK") { store.message = "" }
      } message: {
        Text(store.message)
      }
  }
  private func block(_ title: String, _ hint: String, _ keys: [AIReviewGroup]) -> some View {
    let rows = keys.flatMap { $0.listed(groups[$0] ?? [], age: ages[$0] ?? 0) }
    return VStack(spacing: 12) {
      HStack {
        Text(localized(title)).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(
          .isHeader)
        Text(rows.isEmpty ? "Zero KB" : AIReviewGroup.size(rows)).foregroundStyle(.secondary)
        Spacer()
        Text(hint).foregroundStyle(.secondary).lineLimit(1).padding(.trailing, 12)
      }.font(.system(size: 12))
      VStack(spacing: 0) {
        ForEach(keys) { key in
          if key != keys.first { Divider().padding(.horizontal, 16).opacity(0.38) }
          group(key, groups[key] ?? [])
        }
      }.background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }
  }
  private func description(_ key: AIReviewGroup, _ rows: [Item], _ listed: [Item]) -> String {
    switch key {
    case .caches:
      let names: String
      switch ScanSummary.AISources(rows) {
      case .both: names = "Codex and Codex Runtime Install"
      case .installers: names = "Codex Runtime Install"
      default: names = "Codex"
      }
      return "Caches from " + names + ", rebuilt when needed"
    case .versions: return "Earlier builds of Codex, a newer version is in use"
    case .additional: return "Review other tool caches individually before removal"
    default:
      if let age = ages[key] {
        if listed.isEmpty { return key.emptyAgeDescription(age) }
        if key == .cursor { return localized("Chats in Cursor are not affected") }
        let count = key.countTitle(key.count(listed))
        if Language.current == "en" {
          let summary = count + " not updated for over " + String(age) + " days"
          return key == .codex
            ? summary + projectSummary + ". Codex can no longer resume them"
            : summary + " · Review individually"
        }
        let filter = AIReviewGroup.ageTitle(age)
        if key == .codex {
          return count + " · " + filter + projectSummary + " · "
            + localized("Codex can no longer resume removed chats")
        }
        return count + " · " + filter + " · " + localized("Review individually")
      }
      if Language.current == "en" {
        return key.countTitle(key.count(rows)) + ", " + AIReviewGroup.size(rows)
          + " in total, listed only after you pick an age"
      }
      return key.ageSummary(rows) + " · " + localized("Pick an age to list items")
    }
  }
  private func group(_ key: AIReviewGroup, _ rows: [Item]) -> some View {
    let items = key.listed(rows, age: ages[key] ?? 0)
    let selected = items.filter { store.selection.contains($0.id) }
    let eligible = items.filter { $0.aiRetention?.locked != true && CleanupSelection.eligible($0, running: running) }
    let ids = Set(eligible.map(\.id))
    let open = expanded.contains(key)
    let total = AIReviewGroup.size(items)
    return VStack(spacing: 0) {
      HStack(spacing: 12) {
        if items.isEmpty {
          Image(systemName: "square.fill").font(.system(size: 16)).foregroundStyle(
            .white.opacity(0.06)
          )
          .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.18)))
          .overlay(Circle().fill(.white.opacity(0.32)).frame(width: 4, height: 4))
          .accessibilityHidden(true)
        } else {
          Button {
            if key.primary || key == .codex || key == .cursor {
              key.toggleSelection(items, eligible: ids, selection: &store.selection)
            } else {
              toggle(key)
            }
          } label: {
            Image(
              systemName: items.isEmpty
                ? "square.dotted"
                : selected.isEmpty
                  ? "square"
                  : selected.count == eligible.count ? "checkmark.square.fill" : "minus.square.fill"
            )
            .font(.system(size: 17)).foregroundStyle(selected.isEmpty ? Color.secondary : accent)
          }.disabled(eligible.isEmpty).accessibilityLabel(
            (key.primary || key == .codex || key == .cursor)
              ? localized("Toggle {value}", key.title) : localized("Review individually"))
        }
        let details = VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(key.title).font(.system(size: 13, weight: .semibold))
            if !key.personal || ages[key] != nil {
              Text(localized("{value} selected", "\(key.displayCount(selected))/\(key.displayCount(eligible))")).font(
                .system(size: 11, weight: .medium)
              ).foregroundStyle(.secondary)
            }
          }
          Text(description(key, rows, items)).font(.system(size: 11.5)).foregroundStyle(
            .secondary
          ).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        if items.isEmpty {
          details.accessibilityElement(children: .combine)
        } else {
          Button {
            toggle(key)
          } label: {
            details
          }
          .accessibilityLabel(key.title).accessibilityValue(
            description(key, rows, items) + ", " + total)
        }
        if key.personal { ageMenu(key) }
        Text(
          (!selected.isEmpty && selected.count != items.count
            ? AIReviewGroup.size(selected) + " / " : "") + total
        )
        .font(.system(size: 12, weight: .semibold)).foregroundStyle(
          .white.opacity(items.isEmpty ? 0.4 : 0.8)
        )
        .frame(minWidth: 67, alignment: .trailing)
        .contentShape(Rectangle())
        .onTapGesture { if !items.isEmpty { toggle(key) } }
        .help(
          key == .codex
            ? "Includes indexed history. Only transcript files can move to Trash." : total)
        if !items.isEmpty {
          Button {
            toggle(key)
          } label: {
            Image(systemName: open ? "chevron.up" : "chevron.down")
          }
          .accessibilityLabel(localized(open ? "Collapse {value}" : "Expand {value}", key.title))
        } else {
          Color.clear.frame(width: 14, height: 12)
        }
      }.frame(height: 56).padding(.leading, 13).padding(.trailing, 16)
      if open {
        let installs = items.filter { $0.group == "Codex Runtime Install" }
        if !installs.isEmpty {
          installerGroup(installs, eligible: ids).padding(.top, 9)
        }
        LazyVStack(spacing: 4) {
          ForEach(key.entries(items.filter { runtimeOpen || $0.group != "Codex Runtime Install" }))
          { entry in
            if entry.files.count > 1 {
              AIChatRow(entry: entry, store: store, eligible: ids, running: running)
            } else if let item = entry.files.first {
              AIReviewRow(
                item: item, store: store, enabled: ids.contains(item.id),
                active: item.held(by: running), chatTotal: item.chatStorage != nil)
            }
          }
        }.padding(.bottom, 13)
      }
    }
  }
  private func installerGroup(_ installs: [Item], eligible: Set<String>) -> some View {
    let available = eligible.intersection(installs.map(\.id))
    let chosen = available.intersection(store.selection)
    let active = installs.contains { $0.held(by: running) }
    let group = "Codex " + localized("Runtime installers")
    let description = localized("{value} items", String(installs.count)) + " · ~/.cache/codex-runtimes"
    let disclosure = InterfaceNavigation.runtimeAction(open: runtimeOpen)
    return HStack(spacing: 12) {
      HStack(spacing: 12) {
        Button {
          AIReviewGroup.caches.toggleSelection(
            installs, eligible: available, selection: &store.selection)
        } label: {
          Image(
            systemName: chosen.isEmpty
              ? "square"
              : chosen.count == available.count ? "checkmark.square.fill" : "minus.square.fill"
          )
          .font(.system(size: 17)).foregroundStyle(chosen.isEmpty ? Color.secondary : accent)
        }.disabled(available.isEmpty).accessibilityLabel(localized("Toggle {value}", group))
          .accessibilityValue(localized("{value} selected", String(chosen.count)))
        Button {
          AIReviewGroup.caches.toggleSelection(
            installs, eligible: available, selection: &store.selection)
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 5) {
                Text(group)
                if active { Text(localized("In use")).foregroundStyle(.secondary) }
              }
              Text(description).font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text(AIReviewGroup.size(installs)).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.accessibilityLabel(group)
          .accessibilityValue(
            description + ", " + AIReviewGroup.size(installs) + (active ? ", " + localized("In use") : "")
          )
          .disabled(available.isEmpty)
      }
      .buttonStyle(.plain)
      .contextMenu {
        Button(disclosure) {
          runtimeOpen.toggle()
        }
      }
      .accessibilityAction(
        named: Text(disclosure)
      ) { runtimeOpen.toggle() }
      .help("Right-click to review individual installers")
      Button {
        NSWorkspace.shared.activateFileViewerSelecting(installs.map(\.url))
      } label: {
        Image(systemName: "folder")
      }.accessibilityLabel("Show in Finder").help("Show in Finder")
    }.font(.system(size: 12)).frame(height: 38).padding(.leading, 44).padding(.trailing, 15)
  }
  private func toggle(_ key: AIReviewGroup) {
    if !expanded.insert(key).inserted { expanded.remove(key) }
  }
  private func ageMenu(_ key: AIReviewGroup) -> some View {
    Button {
      agePicker = key
    } label: {
      HStack(spacing: 4) {
        Text(AIReviewGroup.ageTitle(ages[key] ?? 0))
          .lineLimit(1).minimumScaleFactor(0.85).frame(maxWidth: .infinity)
        Image(systemName: "chevron.down").font(.caption2)
      }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 9)
        .frame(width: 148, height: 21).background(.white.opacity(0.08), in: Capsule())
        .contentShape(Capsule())
    }.accessibilityLabel(localized("{value} age", key.title))
      .accessibilityValue(AIReviewGroup.ageTitle(ages[key] ?? 0))
      .help(
        key == .worktrees
          ? localized("List worktrees by last modification date")
          : localized("Only chats inactive for this long are listed. Select chats to remove them.")
      )
      .anchorPreference(key: AgeAnchor.self, value: .bounds) { agePicker == key ? $0 : nil }
  }
}

private struct AgeChoices: View {
  let group: AIReviewGroup
  let rows: [Item]
  let selected: Int
  let choose: (Int) -> Void
  let dismiss: () -> Void
  @FocusState private var focused: Bool
  @State private var highlighted: Int?
  private var choices: [Int] { group.ages + [0] }
  private func move(_ step: Int) {
    let current = choices.firstIndex(of: highlighted ?? selected) ?? 0
    highlighted = choices[(current + step + choices.count) % choices.count]
  }
  var body: some View {
    VStack(spacing: 0) {
      ForEach(choices, id: \.self) { days in
        let list = group.listed(rows, age: days)
        Button {
          choose(days)
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(AIReviewGroup.ageTitle(days))
                .font(.system(size: 13, weight: .semibold))
              if days > 0 {
                Text(group.ageSummary(list)).font(.system(size: 11)).foregroundStyle(
                  .white.opacity(0.74))
              }
            }
            .lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            if selected == days { Image(systemName: "checkmark").font(.system(size: 12)) }
          }.padding(.horizontal, 8).frame(height: days == 0 ? 29 : 40)
            .background(
              .white.opacity(highlighted == days ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 9)
            )
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
          .accessibilityAddTraits(selected == days ? .isSelected : [])
          .onHover { over in
            if over { highlighted = days } else if highlighted == days { highlighted = nil }
          }
      }
    }.frame(width: group.ageMenuWidth - 10).padding(5)
      .background(
        LinearGradient(
          colors: [Color(rgb: 0x293b3f), Color(rgb: 0x1e2b32)], startPoint: .top, endPoint: .bottom),
        in: RoundedRectangle(cornerRadius: 15)
      )
      .overlay(RoundedRectangle(cornerRadius: 15).stroke(.white.opacity(0.04)))
      .shadow(color: .black.opacity(0.25), radius: 18, y: 10)
      .accessibilityElement(children: .contain)
      .accessibilityAddTraits(.isModal)
      .focusable().focusEffectDisabled().focused($focused).onAppear { focused = true }
      .onExitCommand(perform: dismiss)
      .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
        guard InterfaceNavigation.plain(press.modifiers) else { return .ignored }
        move(press.key == .upArrow ? -1 : 1)
        return .handled
      }
      .onKeyPress(keys: [.return, .space], phases: .down) { press in
        guard InterfaceNavigation.plain(press.modifiers) else { return .ignored }
        let days = highlighted ?? selected
        choose(days)
        return .handled
      }
  }
}

private struct AIChatRow: View {
  let entry: AIReviewGroup.Entry
  @ObservedObject var store: Store
  let eligible: Set<String>
  let running: Set<String>
  @State private var open = false
  var body: some View {
    let paths = entry.paths
    let selected = paths.intersection(store.selection)
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Button {
          AIReviewGroup.codex.toggleSelection(
            entry.files, eligible: eligible, selection: &store.selection)
        } label: {
          Image(
            systemName: selected.isEmpty
              ? "square" : selected == paths ? "checkmark.square.fill" : "minus.square.fill"
          )
          .font(.system(size: 16))
        }.accessibilityLabel(localized(selected == paths ? "Deselect chat and related files" : "Select chat and related files"))
          .accessibilityValue(localized("{value} selected", String(selected.count)))
          .accessibilityAddTraits(!selected.isEmpty && selected == paths ? .isSelected : []).disabled(
          !paths.isSubset(of: eligible))
        Button {
          open.toggle()
        } label: {
          HStack {
            Text(entry.id).lineLimit(1).truncationMode(.middle)
            Text("\(entry.files.count) files").foregroundStyle(.secondary)
            Spacer()
            Text(AIReviewGroup.size(entry.files))
            Image(systemName: open ? "chevron.up" : "chevron.down")
          }.contentShape(Rectangle())
        }
        Button {
          NSWorkspace.shared.activateFileViewerSelecting(entry.files.map(\.url))
        } label: {
          Image(systemName: "folder")
        }.help("Show in Finder")
      }.font(.system(size: 12)).frame(height: 38).padding(.leading, 46).padding(.trailing, 15)
      if open {
        ForEach(entry.files) { item in
          AIReviewRow(
            item: item, store: store, enabled: eligible.contains(item.id),
            active: item.held(by: running)
          ).padding(.leading, 26)
        }
      }
    }
  }
}

private struct AIReviewRow: View {
  let item: Item
  @ObservedObject var store: Store
  let enabled: Bool
  let active: Bool
  var chatTotal = false
  @State private var hover = false
  @SessionSetting("cleanupRevision") private var revision = 0
  var body: some View {
    HStack(spacing: 12) {
      if enabled {
        Check(item: item, store: store).colorMultiply(Color(rgb: 0x90bcde))
      } else {
        Image(systemName: "lock.square").frame(width: 16).foregroundStyle(.secondary)
      }
      Button {
        if enabled {
          if !store.selection.insert(item.id).inserted { store.selection.remove(item.id) }
        }
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          HStack {
            Text(item.reviewName).lineLimit(1).truncationMode(.middle)
            if let policy = item.aiRetention, policy.days > 0 {
              Text(localized("Keep for at least {value} days", String(policy.days))).foregroundStyle(.secondary)
            }
            if active { Text("In use").foregroundStyle(.secondary) }
            if Exclusions.covers(item.id) { Text("Excluded").foregroundStyle(.secondary) }
          }
          Text((item.id as NSString).abbreviatingWithTildeInPath).font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }.disabled(!enabled)
      if AIScan.manual(item.group) {
        Text(Date(timeIntervalSince1970: Double(item.stamp.seconds)), style: .date).foregroundStyle(
          .secondary)
      }
      Text(chatTotal ? AIReviewGroup.size([item]) : item.amount)
      if hover || Exclusions.localPaths.contains(item.id) {
        Button {
          Exclusions.localPaths = ExclusionActions.toggling(item.id, in: Exclusions.localPaths)
          revision += 1
        } label: {
          Image(systemName: Exclusions.localPaths.contains(item.id) ? "shield.fill" : "shield")
        }.help("Toggle exclusion")
      }
      Button {
        reveal(item)
      } label: {
        Image(systemName: "folder")
      }.help("Show in Finder")
    }.font(.system(size: 12)).frame(height: 38).padding(.leading, 46).padding(.trailing, 15)
      .contentShape(Rectangle()).onHover { hover = $0 }
  }
}
