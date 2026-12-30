import CoreServices
import SwiftUI

// Only read an installed bundle's public metadata. Never enumerate Trash or read
// the contents of a trashed app. Require both identities to survive the rename.
struct RemnantApp {
  let source: URL
  let id: String
  let bundle: Stamp
  let manifest: Stamp

  init?(_ source: URL) {
    let info = source.appendingPathComponent("Contents/Info.plist")
    guard source.pathExtension == "app", Catalog.directory(source),
      Catalog.directory(info.deletingLastPathComponent()), CleanRules.regular(info),
      let app = Stamp(source), let file = Stamp(info),
      let bytes = try? info.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes < 2_097_152,
      let id = NSDictionary(contentsOf: info)?["CFBundleIdentifier"] as? String,
      Catalog.leftoverIdentifier(id), app == Stamp(source), file == Stamp(info)
    else { return nil }
    self.source = source
    self.id = id
    bundle = app
    manifest = file
  }

  func matches(_ moved: URL, root: URL, excluded: [String]) -> Bool {
    let trash = root.appendingPathComponent(".Trash")
    let info = moved.appendingPathComponent("Contents/Info.plist")
    var status = stat()
    guard moved.deletingLastPathComponent().path == trash.path,
      moved.pathExtension == "app", moved.standardizedFileURL.path == moved.path,
      !Exclusions.covers(source.path, in: excluded), !Exclusions.covers(moved.path, in: excluded),
      lstat(source.path, &status) == -1, errno == ENOENT,
      Catalog.directory(trash), Catalog.directory(moved), Stamp(moved) == bundle,
      Catalog.directory(info.deletingLastPathComponent()), Stamp(info) == manifest
    else { return false }
    return true
  }
}

// A top-level folder stamp does not change when a nested file is edited in place.
// Keep metadata only for this review. Fail closed on links, unreadable subtrees,
// other owners, mounted volumes and trees too large for a bounded comparison.
struct RemnantItem: Identifiable {
  private struct Entry: Equatable {
    let stamp: Stamp
    let size: Int64
    let changed: Int
    let nanos: Int
  }
  let item: Item
  private let tree: [String: Entry]
  var id: String { item.id }
  var amount: String { item.amount }
  init?(_ url: URL) {
    guard let stamp = Stamp(url), let entries = Self.snapshot(url, stamp),
      let item = Item(url, "Uninstalled App Leftovers"), !item.partial, item.stamp == stamp
    else { return nil }
    self.item = item
    tree = entries
  }
  private static func snapshot(_ root: URL, _ stamp: Stamp) -> [String: Entry]? {
    var result = [String: Entry]()
    var stack = [root]
    while let url = stack.popLast() {
      var s = stat()
      guard !Task.isCancelled, let current = Stamp(url), current.device == stamp.device,
        lstat(url.path, &s) == 0, s.st_ino == current.inode, s.st_uid == getuid(),
        current.directory || s.st_nlink == 1, result.count < 50000,
        result[url.path] == nil
      else { return nil }
      result[url.path] = Entry(
        stamp: current, size: s.st_size,
        changed: s.st_ctimespec.tv_sec, nanos: s.st_ctimespec.tv_nsec)
      if current.directory {
        guard Catalog.directory(url),
          let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil),
          children.count + stack.count + result.count <= 50000
        else { return nil }
        stack += children
      }
      guard Stamp(url) == current else { return nil }
    }
    return result
  }
  var unchanged: Bool { Self.snapshot(item.url, item.stamp) == tree }
}

struct RemnantReview {
  let app: RemnantApp
  let moved: URL
  let root: URL

  func candidates(installed: Set<String>, registered: Bool, excluded: [String], muted: Set<String>)
    -> [URL]
  {
    guard !muted.contains(app.id.lowercased()), !registered,
      app.matches(moved, root: root, excluded: excluded)
    else { return [] }
    return Catalog.leftovers(root, installed: installed, exact: app.id, registered: { _ in false })
      .map(\.0).filter { url in
        var s = stat()
        return !Exclusions.covers(url.path, in: excluded)
          && lstat(url.path, &s) == 0 && s.st_uid == getuid()
          && ((s.st_mode & S_IFMT) == S_IFDIR || s.st_nlink == 1)
      }
  }

  var registered: Bool {
    let workspace = NSWorkspace.shared
    return workspace.urlsForApplications(withBundleIdentifier: app.id)
      .contains { $0.path != moved.path && fm.fileExists(atPath: $0.path) }
      || workspace.runningApplications.contains {
        $0.bundleIdentifier?.lowercased() == app.id.lowercased()
      }
  }

  static func installedIDs() -> Set<String> {
    Set(Scan.apps().compactMap { RemnantApp($0.0)?.id ?? Bundle(url: $0.0)?.bundleIdentifier })
  }
  func current(muted: Set<String>) -> [URL] {
    let ids = Self.installedIDs()
    return candidates(
      installed: ids, registered: registered, excluded: Exclusions.paths, muted: muted)
  }

  func validated(_ row: RemnantItem, allowed: [URL]) throws {
    let item = row.item
    guard item.group == "Uninstalled App Leftovers",
      allowed.contains(where: { $0.path == item.id }),
      !Exclusions.covers(item.id), !item.partial, item.stamp == Stamp(item.url),
      let fresh = Item(item.url, item.group), !fresh.partial, fresh.bytes == item.bytes,
      CleanRules.idle(item.url), row.unchanged
    else { throw CocoaError(.fileWriteNoPermission) }
    try item.validateMove()
  }
}

// One immutable association per row. Never use another app's allowlist when
// checking a selected path, even when several apps share a vendor.
struct RemnantBatch {
  struct Group: Identifiable {
    let review: RemnantReview
    let items: [RemnantItem]
    var id: String { review.app.id.lowercased() }
    var name: String { review.app.source.deletingPathExtension().lastPathComponent }
  }
  struct Choice: Identifiable {
    let review: RemnantReview
    let row: RemnantItem
    var id: String { row.id }
  }
  private(set) var groups: [Group]
  var selected = Set<String>()
  private(set) var confirmation = [Choice]()
  var title: String {
    if groups.count == 1, let name = groups.first?.name {
      return localized("Leftovers from {value}", name)
    }
    return localized("Leftovers from {value} apps", String(groups.count))
  }

  init(
    _ reviews: [RemnantReview], installed: Set<String>, excluded: [String], muted: Set<String>,
    registered: (RemnantReview) -> Bool
  ) {
    let copies = Dictionary(grouping: reviews, by: { $0.app.id.lowercased() })
    var seen = Set<String>()
    groups = reviews.compactMap { review in
      let id = review.app.id.lowercased()
      guard !Task.isCancelled, seen.insert(id).inserted,
        copies[id]?.allSatisfy({
          $0.app.bundle == review.app.bundle && $0.moved.path == review.moved.path
        }) == true
      else { return nil }
      let rows = review.candidates(
        installed: installed, registered: registered(review),
        excluded: excluded, muted: muted
      ).compactMap(RemnantItem.init)
      return rows.isEmpty ? nil : Group(review: review, items: rows)
    }
  }

  mutating func remove(_ id: String) {
    confirmation.removeAll()
    groups.removeAll { $0.id == id.lowercased() }
    selected.formIntersection(groups.flatMap { $0.items.map(\.id) })
  }
  mutating func prepare() {
    confirmation = groups.flatMap { group in
      group.items.filter { selected.contains($0.id) }.map { Choice(review: group.review, row: $0) }
    }
  }
  mutating func cancel() { confirmation.removeAll() }
}

struct RemnantEvent {
  static func destination(_ path: String, flags: UInt32, trash: URL) -> URL? {
    let incoming = UInt32(kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemCreated)
    guard flags & incoming != 0, flags & UInt32(kFSEventStreamEventFlagItemIsDir) != 0,
      flags & UInt32(kFSEventStreamEventFlagItemIsSymlink) == 0,
      path.hasPrefix(trash.path + "/"), path.hasSuffix(".app"),
      !path.dropFirst(trash.path.count + 1).contains("/")
    else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
  }
}

// nil requests a new installed-app index, never a rescan of Trash.
@MainActor final class RemnantStream {
  private final class Context {
    let trash: URL
    let handler: @MainActor (URL?) -> Void
    var active = true
    init(_ trash: URL, _ handler: @escaping @MainActor (URL?) -> Void) {
      self.trash = trash
      self.handler = handler
    }
  }
  private var stream: FSEventStreamRef?
  private let context: Context
  init?(roots: [String], trash: URL, handler: @escaping @MainActor (URL?) -> Void) {
    context = Context(trash, handler)
    var info = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(context).toOpaque(),
      retain: { ptr in
        _ = Unmanaged<Context>.fromOpaque(ptr!).retain()
        return ptr
      }, release: { ptr in Unmanaged<Context>.fromOpaque(ptr!).release() }, copyDescription: nil)
    let options = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf
    guard
      let watcher = FSEventStreamCreate(
        nil,
        { _, info, count, raw, flags, _ in
          guard let info else { return }
          let paths = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
          MainActor.assumeIsolated {
            let target = Unmanaged<Context>.fromOpaque(info).takeUnretainedValue()
            guard target.active else { return }
            let dropped = UInt32(
              kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped)
            if (0..<count).contains(where: { flags[$0] & dropped != 0 }) {
              target.handler(nil)
              return
            }
            var refresh = false
            for i in 0..<count {
              // FSEvents reports /private/var even when Foundation supplied /var.
              // Preserve the watched spelling for subsequent exact scope checks.
              var path = String(cString: paths[i])
              if target.trash.path.hasPrefix("/var/") && path.hasPrefix("/private/var/") {
                path.removeFirst("/private".count)
              }
              guard path.hasSuffix(".app") else { continue }
              if let url = RemnantEvent.destination(path, flags: flags[i], trash: target.trash) {
                target.handler(url)
              } else if !path.hasPrefix(target.trash.path + "/") {
                refresh = true
              }
            }
            if refresh { target.handler(nil) }
          }
        }, &info, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.35,
        FSEventStreamCreateFlags(options))
    else { return nil }
    FSEventStreamSetDispatchQueue(watcher, .main)
    guard FSEventStreamStart(watcher) else {
      FSEventStreamInvalidate(watcher)
      FSEventStreamRelease(watcher)
      return nil
    }
    stream = watcher
  }
  func stop() {
    context.active = false
    if let stream {
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      self.stream = nil
    }
  }
}

@MainActor final class RemnantAlerts: ObservableObject {
  static let shared = RemnantAlerts()
  @Published private(set) var enabled = false
  @Published private(set) var warning = ""
  @Published private(set) var muted: Set<String>
  private let defaults: UserDefaults
  private var stream: RemnantStream?
  private var index = [RemnantApp]()
  private var pending = [RemnantReview]()
  private var panel: NSPanel?
  private var generation = UUID()
  private var grouping: Task<Void, Never>?
  private var busy = false
  private var refresh: Task<Void, Never>?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    muted = Set(defaults.stringArray(forKey: "mutedRemnants") ?? [])
  }
  func mute(_ id: String) {
    guard !DryRun.active else { return }
    guard Catalog.leftoverIdentifier(id) else { return }
    muted.insert(id.lowercased())
    defaults.set(muted.sorted(), forKey: "mutedRemnants")
  }
  func unmute(_ id: String) {
    guard !DryRun.active else { return }
    muted.remove(id.lowercased())
    defaults.set(muted.sorted(), forKey: "mutedRemnants")
  }
  func startIfEnabled() {
    if defaults.bool(forKey: "remnantAlerts") { configure(true) }
  }
  func configure(_ on: Bool) {
    guard !DryRun.active else { return }
    generation = UUID()
    stream?.stop()
    stream = nil
    refresh?.cancel()
    grouping?.cancel()
    grouping = nil
    panel?.orderOut(nil)
    panel = nil
    busy = false
    index.removeAll()
    pending.removeAll()
    warning = ""
    enabled = false
    defaults.set(false, forKey: "remnantAlerts")
    guard on else { return }
    let trash = home.appendingPathComponent(".Trash")
    let roots = [trash.path, "/Applications", home.appendingPathComponent("Applications").path]
    warning = "Trash events are unavailable. Alerts remain off."
    guard Catalog.directory(trash),
      let watcher = RemnantStream(
        roots: roots, trash: trash,
        handler: { [weak self] url in
          guard let self, self.enabled else { return }
          if let url { self.receive(url) } else { self.reloadIndex() }
        })
    else { return }
    stream = watcher
    enabled = true
    warning = ""
    defaults.set(true, forKey: "remnantAlerts")
    reloadIndex(delay: 0)
  }
  private func reloadIndex(delay: UInt64 = 1_500_000_000) {
    refresh?.cancel()
    refresh = Task {
      try? await Task.sleep(nanoseconds: delay)
      guard !Task.isCancelled else { return }
      let apps = await Task.detached(priority: .utility) {
        Scan.apps().compactMap { RemnantApp($0.0) }
      }.value
      if !Task.isCancelled { index = apps }
    }
  }
  private func receive(_ url: URL) {
    guard let stamp = Stamp(url), let app = index.first(where: { $0.bundle == stamp }),
      app.matches(url, root: home, excluded: Exclusions.paths),
      !muted.contains(app.id.lowercased())
    else { return }
    index.removeAll { $0.bundle == stamp }
    pending.append(RemnantReview(app: app, moved: url, root: home))
    // Finder may deliver one multi-selection in several file-event callbacks.
    grouping?.cancel()
    grouping = Task {
      do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
      guard !Task.isCancelled else { return }
      grouping = nil
      showNext()
    }
  }
  private func showNext() {
    guard enabled, grouping == nil, !busy, !pending.isEmpty else { return }
    busy = true
    let reviews = pending
    pending.removeAll()
    let token = generation
    let ignored = muted
    Task {
      var batch = await Task.detached(priority: .utility) {
        RemnantBatch(
          reviews, installed: RemnantReview.installedIDs(), excluded: Exclusions.paths,
          muted: ignored, registered: { $0.registered })
      }.value
      guard token == generation else { return }
      for id in muted.subtracting(ignored) { batch.remove(id) }
      if batch.groups.isEmpty {
        busy = false
        showNext()
        return
      }
      let view = RemnantPanel(batch: batch, token: token) {
        guard self.generation == token else { return }
        self.panel?.orderOut(nil)
        self.panel = nil
        self.busy = false
        self.showNext()
      }
      let window = NSPanel(
        contentRect: .zero, styleMask: [.titled, .nonactivatingPanel],
        backing: .buffered, defer: false)
      window.title = appWindowName
      window.contentView = NSHostingView(rootView: view.focusEffectDisabled().environment(\.locale, Language.locale))
      window.setContentSize(NSSize(width: 560, height: batch.groups.count > 1 ? 480 : 340))
      window.center()
      window.level = .floating
      window.hidesOnDeactivate = false
      panel = window
      window.orderFrontRegardless()
    }
  }

  func move(_ row: RemnantItem, review: RemnantReview, token: UUID) async throws {
    try DryRun.requireLive()
    let item = row.item
    let ignored = muted
    try await Task.detached(priority: .userInitiated) {
      // lsof and metadata comparisons can take time. Refresh the installed app
      // inventory after those checks, keeping both passes off the main actor.
      try review.validated(row, allowed: review.current(muted: ignored))
      guard review.current(muted: ignored).contains(where: { $0.path == item.id }),
        row.unchanged
      else { throw CocoaError(.fileWriteNoPermission) }
    }.value
    guard enabled, token == generation,
      review.candidates(
        installed: [], registered: review.registered, excluded: Exclusions.paths, muted: muted
      ).contains(where: { $0.path == item.id })
    else { throw CocoaError(.fileWriteNoPermission) }
    try item.trash()
    CleanupHistory.record(item, cleanup: true)
  }
}

private struct RemnantPanel: View {
  @ObservedObject private var simulation = DryRun.shared
  @State var batch: RemnantBatch
  let token: UUID
  let close: () -> Void
  @State private var reviewing = false
  @State private var confirming = false
  @State private var result = ""
  @State private var running = false

  private func mute(_ group: RemnantBatch.Group) {
    RemnantAlerts.shared.mute(group.review.app.id)
    batch.remove(group.id)
    if batch.groups.isEmpty { close() }
  }

  @ViewBuilder private func section(_ group: RemnantBatch.Group) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      if batch.groups.count > 1 {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text(group.name).font(.headline)
            Text(group.review.app.id).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Button(localized("Mute this app")) { mute(group) }
            .accessibilityHint(group.review.app.id)
        }
      }
      if reviewing {
        ForEach(group.items) { item in
          Toggle(
            isOn: Binding(
              get: { batch.selected.contains(item.id) },
              set: { on in
                if on { batch.selected.insert(item.id) } else { batch.selected.remove(item.id) }
              })
          ) {
            Text((item.id as NSString).abbreviatingWithTildeInPath + " · " + item.amount)
              .font(.caption).fixedSize(horizontal: false, vertical: true).help(item.id)
          }
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(batch.title).font(.title2.bold()).lineLimit(2)
      if batch.groups.count == 1, let group = batch.groups.first {
        Text(group.review.app.id).font(.caption).foregroundStyle(.secondary)
      }
      if !result.isEmpty {
        Text(result)
        Spacer()
        Button(localized("Close"), action: close)
      } else {
        Text(
          localized(
            "These files can contain settings or personal data. Keep anything you may need after reinstalling."
          )
        )
        .fixedSize(horizontal: false, vertical: true)
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(batch.groups) { group in
              if group.id != batch.groups.first?.id { Divider() }
              section(group)
            }
          }.padding(3)
        }
        HStack {
          Button(localized("Skip"), action: close).keyboardShortcut(.cancelAction)
          if batch.groups.count == 1, let group = batch.groups.first {
            Button(localized("Mute this app")) { mute(group) }
          }
          Spacer()
          if reviewing {
            Button(DryRun.title(localized("Move to Trash…"))) {
              batch.prepare()
              if simulation.enabled { submit(batch.confirmation) }
              else { confirming = !batch.confirmation.isEmpty }
            }.disabled(batch.selected.isEmpty)
          } else {
            Button(localized("Review")) { reviewing = true }
          }
        }
      }
    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .disabled(running)
      .sheet(isPresented: $confirming, onDismiss: { batch.cancel() }) {
        VStack(alignment: .leading, spacing: 16) {
          Text(localized("Move selected leftovers to Trash?")).font(.headline)
          ScrollView {
            VStack(alignment: .leading, spacing: 10) {
              ForEach(batch.confirmation) { choice in
                VStack(alignment: .leading, spacing: 3) {
                  Text(choice.review.app.id).font(.caption.bold())
                  Text(choice.id).fixedSize(horizontal: false, vertical: true)
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }
          HStack {
            Spacer()
            Button(localized("Cancel")) { confirming = false }.keyboardShortcut(.cancelAction)
            Button(DryRun.title(localized("Move to Trash")), role: .destructive) {
              submit(batch.confirmation)
            }.disabled(batch.confirmation.isEmpty || running)
          }
        }.padding(24).frame(width: 470, height: 280)
      }
  }
  private func submit(_ chosen: [RemnantBatch.Choice]) {
    if DryRun.preview(.removal("Leftovers", chosen: chosen.map { $0.row.item }, inventory: [], permanent: [])) {
      confirming = false
      batch.cancel()
      return
    }
    guard !running, !chosen.isEmpty else { return }
    running = true
    confirming = false
    let operation = ActiveOperations.begin()
    Task {
      defer { ActiveOperations.finish(operation) }
      var count = 0
      for choice in chosen {
        do {
          try await RemnantAlerts.shared.move(choice.row, review: choice.review, token: token)
          count += 1
        } catch { break }
      }
      result = localized("Moved {value} to Trash.", "\(count)/\(chosen.count)")
      if count < chosen.count {
        result += " " + localized("Stopped because an item changed or was unavailable.")
      }
      running = false
    }
  }
}
