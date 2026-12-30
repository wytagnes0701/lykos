import SwiftUI

func reveal(_ item: Item) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
struct Results: View {
  @ObservedObject var store: Store
  @Binding var mode: String
  let banner: Bool
  @Binding var hasUpdateSelection: Bool
  @SessionSetting("ignoredAppUpdates") private var reminderData = Data()
  var reminders: UpdateReminders { UpdateReminders(reminderData) }
  @Binding var query: String
  @Binding var searching: Bool
  @SessionSetting("showMoleInApps") private var showMole = false
  @SessionSetting("appsSortColumn") var sort = "Last Used"
  @SessionSetting("appsSortDescending") var reverse = false
  @State var expanded = Set<String>()
  @State var confirm = false
  @State private var hovered: String?
  @State private var recovering = false
  @State private var vendorGuide = false
  var terms: [String] { query.split(whereSeparator: { $0.isWhitespace }).map(String.init) }
  var installedTools: [Item] {
    guard mode == "Uninstall" else { return [] }
    let words = terms
    return store.rows.filter { item in
      item.group == InstalledTools.group && words.allSatisfy { item.name.localizedCaseInsensitiveContains($0) }
    }
  }
  var chosenApps: [Item] {
    store.chosen.filter { $0.group == "Applications" || $0.group == InstalledTools.group }.sorted {
      $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
    }
  }
  func select(_ item: Item, _ on: Bool) {
    store.setUninstallSelection(item, selected: on)
    if !on { expanded.remove(item.id) }
  }
  var updates: UpdateSelection {
    get { store.updateSelection }
    nonmutating set { store.updateSelection = newValue }
  }
  func openStore(_ items: [Item]) {
    if DryRun.updates(items) { return }
    let page = items.count == 1 ? items.first?.updatePage : Release.storeUpdatesPage
    guard let page, NSWorkspace.shared.open(page) else {
      Operations.record("App Store could not open")
      store.message = "The App Store could not open."
      return
    }
    Operations.record("App Store opened for \(items.count) update(s), installation pending")
    store.pendingStoreUpdates.formUnion(items.map(\.id))
  }
  @State private var reviewUpdates = false
  @State private var attemptedUpgrade = false
  private func refreshAfterUpgrade() {
    guard attemptedUpgrade else { return }
    attemptedUpgrade = false
    // A failed command may have changed dependencies or partially replaced an app.
    store.scan("Updates")
  }
  @State private var singleUpdate: Item?
  var selectedUpdates: [Item] {
    store.rows.filter { $0.release != nil && updates.ids.contains($0.id) && !reminders.hides($0) }
  }
  @Binding var filter: String
  @Binding var appFilter: SettingsMenu?
  private func showFilters(extra: Bool) {
    let startup = mode == "Startup"
    let basic = startup
      ? ["All", "Enabled", "Manageable", "Running", "Error", "Settings"]
      : ["All", "Outdated", "Up to Date", "Homebrew", "External", "Unknown"]
    let advanced = startup
      ? ["Disabled", "Refresh macOS records…", "Manage Login Items ↗"]
      : ["Requires newer macOS", "App Store", "Direct", "Other matches", "Ignored"]
    let rows = (extra ? advanced : basic) + [extra ? "‹ Back" : "More filters ›"]
    appFilter = SettingsMenu(title: "Filter", rows: rows.map { localized($0) }, hints: [],
      selected: rows.firstIndex(of: filter) ?? -1, characters: [], metric: true,
      placement: startup ? .startup : .updates, minimumWidth: extra ? 215 : 180,
      disabledRows: store.busy && startup && extra ? [1] : []
    ) { index in
      switch rows[index] {
      case "‹ Back", "More filters ›": showFilters(extra: !extra)
      case "Refresh macOS records…":
        if !store.busy { store.scan("Startup", loadRecords: true) }
      case "Manage Login Items ↗": openLoginSettings()
      default: filter = rows[index]
      }
    }
  }
  private var filterButton: some View {
    Button {
      showFilters(extra: false)
    } label: {
      HStack(spacing: 4) {
        Text(localized(filter == "All" ? "Filter" : filter))
        Image(systemName: "line.3.horizontal.decrease").font(.system(size: 10))
      }.fixedSize().contentShape(Rectangle())
    }.accessibilityLabel("Filter").accessibilityValue(localized(filter))
      .anchorPreference(key: SettingsAnchor.self, value: .bounds) { appFilter == nil ? nil : $0 }
  }
  @FocusState var focus: Bool
  private func openLoginSettings() {
    if !NSWorkspace.shared.open(settings) {
      store.message = localized("System Settings → General → Login Items & Extensions")
    }
  }
  let settings = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
  var filtered: [Item] {
    ResultsFilter(mode: mode, filter: filter, words: terms, showMole: showMole,
      preferences: reminders, sort: sort, reverse: reverse).apply(to: store.rows)
  }
  func ignore(_ item: Item, _ flag: Bool) {
    updates.set([item], selected: false)
    expanded.remove(item.id)
    reminderData = reminders.setting(item, ignored: flag)
    if filter == "Ignored" && reminders.ignored.isEmpty { filter = "All" }
  }
  static func emptyMessage(mode: String, query: String, filter: String, scanned: Bool) -> String {
    guard scanned else { return localized("Scan stopped. Use refresh to start again.") }
    let startup = mode == "Startup"
    if !query.isEmpty {
      return localized(startup ? "No startup items match “{value}”" : "No apps match “{value}”", query)
    }
    if filter != "All" {
      return localized(
        startup ? "No startup items under the {value} filter" : "No apps under the {value} filter",
        localized(filter))
    }
    return localized(startup ? "No startup items found" : "No matching apps in scanned locations")
  }
  private var searchTitle: String {
    localized(
      mode == "Startup"
        ? "Search startup items" : mode == "Updates" ? "Search updates" : "Search apps")
  }
  private func closeSearch() {
    focus = false
    searching = false
    query = ""
  }
  private var searchControl: some View {
    HStack(spacing: 6) {
      Button {
        if searching { focus = true } else { searching = true }
      } label: {
        Image(systemName: "magnifyingglass")
      }.keyboardShortcut("f", modifiers: .command).accessibilityHidden(searching)
        .accessibilityLabel(searchTitle).help(
        searchTitle + " (⌘F)")
      if searching {
        TextField(searchTitle, text: $query).textFieldStyle(.plain).focused($focus)
          .accessibilityLabel(searchTitle)
          .task {
            try? await Task.sleep(for: .milliseconds(45))
            if !Task.isCancelled && searching { focus = true }
          }
          .onExitCommand { closeSearch() }
        if !query.isEmpty {
          Button {
            closeSearch()
          } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
          }.accessibilityLabel(localized("Clear")).keyboardShortcut(.cancelAction)
        }
      }
    }.padding(.horizontal, searching ? 12 : 2).frame(width: searching ? 220 : 18, height: 28)
      .background(.white.opacity(searching ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 12))
  }
  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 16) {
        HStack(spacing: 0) {
          ForEach(["Uninstall", "Updates", "Startup"], id: \.self) { new in
            Button {
              if mode != new {
                mode = new
                expanded = []
                hasUpdateSelection = false
              }
            } label: {
              Text(localized(new)).padding(.horizontal, 11).frame(height: 24).background(
                mode == new ? Color(rgb: 0x6a4743) : .clear, in: Capsule())
            }.accessibilityAddTraits(mode == new ? .isSelected : [])
          }
        }.padding(3).background(.white.opacity(0.07), in: Capsule())
        Button {
          updates = UpdateSelection()
          if store.busy {
            store.stop()
          } else {
            expanded = []
            store.scan(mode)
          }
        } label: {
          Image(systemName: store.busy ? "stop.circle" : "arrow.clockwise").rotationEffect(
            .degrees(store.busy ? 0 : 45)
          ).fontWeight(.regular)
            .opacity(0.76)
        }.accessibilityLabel(store.busy ? "Cancel" : "Refresh").help(
          store.busy ? "Cancel" : mode == "Startup" && store.recordsDate != nil
            ? "macOS startup records checked "
              + (store.recordsDate?.formatted(date: .abbreviated, time: .shortened) ?? "")
              + ". Changed apps require Refresh macOS records. Right-click for options."
            : store.completedAt.map { "Checked " + $0.formatted(date: .omitted, time: .shortened) }
              ?? "Refresh"
        )
        .contextMenu {
          if mode != "Startup" {
            Toggle("Show Mole in Apps", isOn: $showMole)
              .disabled(!store.selection.isEmpty || !updates.ids.isEmpty)
          }
          if mode == "Startup" {
            Button(localized("Refresh macOS records…")) { store.scan("Startup", loadRecords: true) }.disabled(
              store.busy)
            Button(localized("Manage Login Items ↗")) { openLoginSettings() }
          }
        }
        if store.busy {
          ProgressView().controlSize(.small)
          Text(store.progress).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        }
        Spacer()
        if mode != "Uninstall" {
          filterButton
        }
        if mode != "Startup" {
          ForEach(["Name", "App Size", "Last Used", "Installed"], id: \.self) { key in
            Button(localized(key) + (key == sort ? (reverse ? " ↓" : " ↑") : "")) {
              reverse = AppOrder.descending(key, previous: sort, descending: reverse)
              sort = key
            }.padding(.horizontal, 4).opacity(key == sort ? 1 : 0.7)
              .accessibilityLabel(localized(key))
              .accessibilityValue(key == sort ? (reverse ? "Descending" : "Ascending") : "")
          }
        }
        searchControl
      }.font(.system(size: 12, weight: .semibold)).padding(.trailing, 14)
      let ordered = filtered
      let list =
        mode == "Updates" && filter != "Ignored"
        ? ordered.filter { $0.release != nil && !$0.externalUpdate }
          + ordered.filter { $0.externalUpdate } : ordered
      let installed =
        mode == "Updates" && filter != "Ignored" ? ordered.filter { $0.release == nil } : []
      let tools =
        mode == "Updates"
        ? PackageUpdate.filtered(store.packages, filter: filter, query: query) : []
      let firstService = mode == "Startup" ? list.first(where: { !$0.app })?.id : nil
      ScrollView {
        LazyVStack(spacing: 0) {
          if (mode != "Uninstall" || !list.isEmpty)
            && (mode != "Startup" || list.contains(where: \.app)
              || (store.recordsDate == nil && filter == "All"))
            && (mode != "Updates" || !list.isEmpty || (installed.isEmpty && tools.isEmpty))
          {
            HStack {
              Text(
                localized(
                  mode == "Uninstall"
                    ? "Installed Apps"
                    : mode == "Startup"
                      ? "Allow in the background"
                      : filter == "Ignored" ? "Ignored" : "Updates Available"
                )
              ).fontWeight(.semibold)
              Text("\(mode == "Startup" ? list.filter(\.app).count : list.count)").foregroundStyle(
                .secondary)
              Spacer()
              if mode == "Uninstall" { Text(size(list.reduce(0) { $0 + $1.bytes })) }
              if mode == "Updates" && filter != "Ignored" {
                let all = !list.isEmpty && list.allSatisfy { updates.ids.contains($0.id) }
                Button(localized(all ? "Deselect All" : "Select All")) {
                  updates.set(list, selected: !all)
                }
                .disabled(store.busy || list.isEmpty).keyboardShortcut("a", modifiers: .command)
                let storeItems = list.filter(\.fromStore)
                if !storeItems.isEmpty {
                  Button(DryRun.title("Update in App Store")) { openStore(storeItems) }
                    .disabled(store.busy).foregroundStyle(Color(rgb: 0xe9a18d))
                }
                Button(DryRun.title("Update All")) {
                  updates = UpdateSelection()
                  updates.set(list, selected: true)
                  if !DryRun.updates(selectedUpdates) { reviewUpdates = true }
                }.disabled(store.busy || list.isEmpty).foregroundStyle(Color(rgb: 0xe9a18d)).help(
                  "Review updates for every visible app")
              }
              if mode == "Startup", store.recordsDate == nil {
                Button(localized("Load macOS records…")) { store.scan("Startup", loadRecords: true) }
                  .disabled(store.busy).help(localized("macOS may request administrator approval."))
              }
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.8)).padding(
              .horizontal, 16
            ).padding(.top, 10).padding(.bottom, 6)
          }
          if mode == "Updates" && !store.packageWarning.isEmpty {
            Text(store.packageWarning).foregroundStyle(.secondary).padding(10)
          }
          ForEach(list + installed) { item in
            if item.id == installed.first?.id {
              if !tools.isEmpty { PackageRows(store: store, packages: tools) }
              HStack {
                Text(localized(filter == "Other matches" ? "Other matches" : "Installed Apps"))
                  .fontWeight(.semibold)
                Text(String(installed.count)).foregroundStyle(.secondary)
                if filter == "Other matches" {
                  Text("Verify the app edition or App Store listing before updating.")
                    .foregroundStyle(.secondary)
                } else if filter == "All" {
                  let count = installed.filter { $0.suggestion != nil }.count
                  if count > 0 {
                    Button(localized("Other matches") + " (\(count))") { filter = "Other matches" }
                      .foregroundStyle(Color(rgb: 0xe9a18d))
                  }
                }
                Spacer()
              }.font(.system(size: 12)).padding(.horizontal, 16).padding(
                .top, list.isEmpty && tools.isEmpty ? 10 : 18)
            }
            if item.id == firstService {
              HStack {
                Text("Background services").fontWeight(.semibold)
                Text(String(list.filter { !$0.app }.count)).foregroundStyle(.secondary)
                Spacer()
              }.font(.system(size: 12)).padding(.horizontal, 16).padding(
                .top, list.first?.id == firstService ? 8 : 18
              ).padding(.bottom, 8)
            }
            VStack(alignment: .leading, spacing: mode == "Updates" ? 4 : 8) {
              row(item)
                .onHover { inside in
                  if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
                }
              if expanded.contains(item.id) {
                if mode == "Uninstall" {
                  AppDataReview(item: item, store: store, extra: store.related[item.id])
                } else if let notes = item.release?.notes, !notes.isEmpty {
                  Text(notes).font(.system(size: 12)).lineSpacing(3).foregroundStyle(
                    .white.opacity(0.82)
                  )
                  .textSelection(
                    .enabled
                  )
                  .fixedSize(horizontal: false, vertical: true).padding(.leading, 48).padding(
                    .bottom, 5)
                }
              }
            }.padding(.horizontal, 16).background(
              (store.selection.contains(item.id)
                || (mode == "Uninstall" && expanded.contains(item.id))
                ? Color(rgb: 0xc67e70).opacity(mode == "Uninstall" ? 0.065 : 0.10) : Color.white.opacity(hovered == item.id ? 0.035 : 0)),
              in: RoundedRectangle(cornerRadius: 12)
            )
            .padding(.bottom, 8)

          }
          if !installedTools.isEmpty {
            InstalledToolRows(store: store, items: installedTools, searching: !query.isEmpty)
          }
          if installed.isEmpty && !tools.isEmpty { PackageRows(store: store, packages: tools) }
          if !store.busy && ordered.isEmpty && tools.isEmpty && installedTools.isEmpty {
            VStack(spacing: 12) {
              Text(Self.emptyMessage(mode: mode, query: query, filter: filter, scanned: store.scanned))
                .lineLimit(2).truncationMode(.middle)
              if store.scanned && !query.isEmpty {
                Button(localized("Clear search")) { query = ""; focus = true }
              } else if store.scanned && filter != "All" {
                Button(localized("Clear filter")) { filter = "All" }
              }
            }.padding(50)
          }
        }.padding(.bottom, banner && store.selection.isEmpty && selectedUpdates.isEmpty ? 55 : 0)
      }
      if mode == "Updates" && !selectedUpdates.isEmpty {
        HStack {
          Text("\(selectedUpdates.count) selected")
          Button("Clear selection") { updates = UpdateSelection() }.foregroundStyle(.secondary)
          Spacer()
          Button(DryRun.title("Review updates")) { if !DryRun.updates(selectedUpdates) { reviewUpdates = true } }.buttonStyle(Pill())
        }
      }
      if mode == "Uninstall" && !store.removing && RemovalJournal.live.pending {
        Button("Review interrupted uninstall…") { recovering = true }
          .disabled(store.busy)
          .sheet(isPresented: $recovering) {
            RecoveryReview(journal: .live) {
              recovering = false
              store.scan("Uninstall")
            }
          }
      }
      if mode == "Uninstall" && !store.uninstallReport.isEmpty {
        HStack {
          ScrollView {
            Text(store.uninstallReport).textSelection(.enabled).frame(
              maxWidth: .infinity, alignment: .leading)
          }.frame(maxHeight: 72)
          Button("Dismiss") { store.uninstallReport = "" }
        }
      }
      if mode == "Uninstall" && !store.selection.isEmpty {
        HStack(spacing: 12) {
          let apps = chosenApps
          HStack(spacing: 3) {
            ForEach(apps.prefix(4)) { app in
              Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)).resizable().frame(
                width: 24, height: 24)
            }
          }
          Text(
            AppOrder.selectionLabel(apps.map(\.displayName)) + " · "
              + (store.sizingSelection ? localized("Sizing") : size(store.chosen.reduce(0) { $0 + $1.bytes }))
          )
          .lineLimit(1).truncationMode(.middle)
          Button("Clear selection") {
            store.cancelRelatedScans()
            store.selection = []
            expanded = []
          }.foregroundStyle(Color(rgb: 0xe9a18d)).keyboardShortcut(searching ? nil : .cancelAction)
          Spacer()
          Button(DryRun.title("Uninstall \(chosenApps.count)")) { if !store.previewRemoval() { confirm = true } }.font(
            .system(size: 14, weight: .semibold)
          ).foregroundStyle(.black)
            .frame(minWidth: 188, minHeight: 40).background(.white, in: Capsule()).disabled(
              store.busy || store.sizingSelection || store.hasProtectedSelection || RemovalJournal.live.pending)
        }
      }
    }.padding(.horizontal, 24).padding(.bottom, 16)
      .onAppear {
        hasUpdateSelection = !updates.ids.isEmpty
        if mode == "Updates" { store.reconcileStoreUpdates() }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        if mode == "Updates" { store.reconcileStoreUpdates() }
      }
      .onChange(of: updates.ids) { hasUpdateSelection = !updates.ids.isEmpty }
      .onDisappear { hasUpdateSelection = false; appFilter = nil }
      .onChange(of: store.busy) {
        if store.busy {
          expanded = []
          updates = UpdateSelection()
        }
      }
      .alert("Uninstall TeamViewer", isPresented: $vendorGuide) {
        Button("Uninstall instructions") {
          NSWorkspace.shared.open(
            URL(
              string:
                "https://www.teamviewer.com/en-us/global/support/knowledge-base/teamviewer-remote/download-and-installation/uninstall-teamviewer-remote-on-windows/"
            )!)
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Use TeamViewer’s official uninstaller to remove the app and its background services.")
      }
      .sheet(item: $singleUpdate, onDismiss: refreshAfterUpgrade) { item in
        UpdateReview(attemptedUpgrade: $attemptedUpgrade, items: [item], openStore: openStore)
      }
      .sheet(isPresented: $reviewUpdates, onDismiss: refreshAfterUpgrade) {
        UpdateReview(attemptedUpgrade: $attemptedUpgrade, items: selectedUpdates, openStore: openStore)
      }
      .sheet(isPresented: $confirm) { Confirmation(store: store, visible: $confirm) }
      .alert(
        "Lykos",
        isPresented: Binding(get: { !store.message.isEmpty }, set: { _ in store.message = "" })
      ) {
        Button("OK") { store.message = "" }
      } message: {
        Text(store.message)
      }
  }
  private func toggleExpansion(_ item: Item) {
    if expanded.contains(item.id) {
      expanded.remove(item.id)
    } else {
      expanded.insert(item.id)
    }
  }

  @ViewBuilder private func modeRow(_ primary: ResultRowButton) -> some View {
    let item = primary.item
    if mode == "Uninstall" {
      UninstallResultRow(primary: primary, selection: store.selection, related: store.related[item.id],
        selected: Binding(get: { store.selection.contains(item.id) }, set: { select(item, $0) }),
        toggleExpansion: { toggleExpansion(item) }, showGuide: { vendorGuide = true })
    } else if mode == "Startup" {
      StartupResultRow(primary: primary, store: store, hovered: hovered == item.id,
        openLoginSettings: openLoginSettings)
    } else {
      UpdatesResultRow(primary: primary, hovered: hovered == item.id, hasSelection: !updates.ids.isEmpty,
        selected: Binding(get: { updates.ids.contains(item.id) }, set: { updates.set([item], selected: $0) }),
        ignore: { ignore(item, $0) }, openStore: { openStore([item]) },
        openFailed: { store.message = "Could not open this app. Refresh Updates and try again." },
        review: { singleUpdate = item })
    }
  }

  func row(_ item: Item) -> some View {
    let active = NSWorkspace.shared.runningApplications.contains { app in
      AppActivity.running(
        item.url, id: item.bundleID, bundle: app.bundleURL, identifier: app.bundleIdentifier)
    }
    let primary = ResultRowButton(item: item, mode: mode, filter: filter, active: active,
      expanded: expanded.contains(item.id), pending: store.pendingStoreUpdates.contains(item.id),
      selected: store.selection.contains(item.id)) {
        if mode == "Uninstall" {
          if item.vendorUninstall {
            vendorGuide = true
          } else {
            select(item, !store.selection.contains(item.id))
          }
        } else if mode == "Updates", let notes = item.release?.notes, !notes.isEmpty {
          toggleExpansion(item)
        } else if mode == "Updates" && item.release != nil && filter != "Ignored" {
          updates.set([item], selected: !updates.ids.contains(item.id))
        } else {
          reveal(item)
        }
      }
    return modeRow(primary).frame(height: store.pendingStoreUpdates.contains(item.id) ? 78 : 60)
      .contextMenu {
        if mode == "Startup", let service = item.service {
          Button("Copy service identifier") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(service.label, forType: .string)
          }
          Button("Manage Login Items ↗") { openLoginSettings() }
        }
        if mode == "Updates" {
          Button(filter == "Ignored" ? "Resume Updates" : "Ignore Updates") {
            ignore(item, filter != "Ignored")
          }
        }
        Button("Show in Finder") { reveal(item) }
        if item.app { Button("Open") { NSWorkspace.shared.open(item.url) } }
      }
  }
}
struct Check: View {
  let item: Item
  @ObservedObject var store: Store
  var body: some View {
    Toggle(
      "",
      isOn: Binding(
        get: { store.selection.contains(item.id) },
        set: { on in
          if on {
            if !store.rows.contains(where: { $0.id == item.id }) { store.rows.append(item) }
            store.selection.insert(item.id)
          } else {
            store.selection.remove(item.id)
          }
        })
    ).toggleStyle(.checkbox).labelsHidden().disabled(item.partial).help(
      item.partial ? "Incomplete scan. This item is unavailable." : item.id)
  }
}
