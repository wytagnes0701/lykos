import CryptoKit
import SwiftUI

private final class SecureTransfer: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(Installer.validSource(request.url) ? request : nil)
  }
}

struct Installer: Equatable {
  static func validSource(_ url: URL?) -> Bool {
    guard let url, url.scheme == "https", let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
    return true
  }
  static func fetch(_ url: URL) async throws -> (URL, URLResponse) {
    try DryRun.requireLive()
    let session = URLSession(configuration: .ephemeral, delegate: SecureTransfer(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    return try await session.download(from: url)
  }

  let url: URL
  let digest: String
  init?(_ cask: [String: Any]) {
    guard let raw = cask["url"] as? String, let url = URL(string: raw), Self.validSource(url),
      let hash = cask["sha256"] as? String, hash.count == 64, hash.allSatisfy({ $0.isHexDigit })
    else { return nil }
    self.url = url
    digest = hash.lowercased()
  }
  func verify(_ file: URL) throws {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hash = SHA256()
    while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
      try Task.checkCancellation()
      hash.update(data: chunk)
    }
    guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest else {
      throw CocoaError(.fileReadCorruptFile)
    }
  }
  func download(name: String, to directory: URL,
    fetch: (URL) async throws -> (URL, URLResponse) = Installer.fetch
  ) async throws -> URL {
    try DryRun.requireLive()
    try Task.checkCancellation()
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
      !name.contains(where: { $0.isNewline }), Catalog.directory(directory),
      let folder = Stamp(directory) else { throw CocoaError(.fileWriteInvalidFileName) }
    let (temp, response) = try await fetch(url)
    defer { try? fm.removeItem(at: temp) }
    guard (response as? HTTPURLResponse)?.statusCode == 200, Self.validSource(response.url) else {
      throw URLError(.badServerResponse)
    }
    try verify(temp)
    let ext = ((response.suggestedFilename ?? url.lastPathComponent) as NSString).pathExtension
      .lowercased()
    guard ["dmg", "pkg", "zip", "xip", "gz", "bz2"].contains(ext) else {
      throw URLError(.cannotDecodeContentData)
    }
    let target = directory.appendingPathComponent(
      name + "-" + UUID().uuidString.prefix(6) + "." + ext)
    try Task.checkCancellation()
    guard Catalog.directory(directory), let current = Stamp(directory),
      current.device == folder.device, current.inode == folder.inode
    else { throw CocoaError(.fileWriteNoPermission) }
    try fm.moveItem(at: temp, to: target)
    return target
  }
}
extension Item {
  var updatePage: URL? {
    guard fromStore else { return release?.homepage }
    return release?.storeProductPage ?? Release.storeUpdatesPage
  }
  var installer: Installer? { fromStore || inAppUpdate ? nil : release?.installer }
}
extension Release {
  static let storeUpdatesPage = URL(string: "macappstore://showUpdatesPage")!
  var storeProductPage: URL? {
    guard homepage.scheme == "https",
      ["apps.apple.com", "itunes.apple.com"].contains(homepage.host ?? ""),
      homepage.user == nil, homepage.password == nil, homepage.port == nil,
      homepage.lastPathComponent.range(of: #"^id[0-9]+$"#, options: .regularExpression) != nil
    else { return nil }
    return URL(string: "macappstore://apps.apple.com/app/" + homepage.lastPathComponent)
  }
}
struct UpdateSelection {
  var ids = Set<String>()
  mutating func set(_ visible: [Item], selected: Bool) {
    let selectable = Set(visible.filter { $0.release != nil }.map(\.id))
    if selected { ids.formUnion(selectable) } else { ids.subtract(selectable) }
  }
}
struct ManagedUpgrade {
  let prefix: URL
  let token: String
  static func match(_ item: Item, prefix: URL) -> Self? {
    guard !item.fromStore, item.app, let name = item.release?.cask,
      name.range(of: #"^[a-z0-9][a-z0-9+._-]*\z"#, options: .regularExpression) != nil,
      item.stamp == Stamp(item.url), item.url.resolvingSymlinksInPath().path == item.id
    else { return nil }
    let folder = prefix.appendingPathComponent("Caskroom/" + name)
    guard folder.resolvingSymlinksInPath().path == folder.path else { return nil }
    for version in children(folder)
    where !version.lastPathComponent.hasPrefix(".") && Catalog.directory(version) {
      let link = version.appendingPathComponent(item.name)
      if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil,
        link.resolvingSymlinksInPath().path == item.id
      {
        return Self(prefix: prefix, token: name)
      }
    }
    return nil
  }
  static func installed(_ item: Item) -> Self? {
    for path in ["/opt/homebrew", "/usr/local"]
    where fm.isExecutableFile(atPath: path + "/bin/brew") {
      if let upgrade = match(item, prefix: URL(fileURLWithPath: path)) { return upgrade }
    }
    return nil
  }
  func run(_ item: Item, execute: (String, [String]) -> (Bool, String) = command) -> (Bool, String) {
    guard !DryRun.active else { return (false, DryRun.banner) }
    guard Self.match(item, prefix: prefix)?.token == token,
      !NSWorkspace.shared.runningApplications.contains(where: {
        $0.bundleURL?.path == item.id || $0.bundleURL?.path.hasPrefix(item.id + "/") == true
      })
    else { return (false, "Quit the app and refresh first.") }
    let original = NSDictionary(contentsOf: item.url.appendingPathComponent("Contents/Info.plist"))
    guard let identifier = original?["CFBundleIdentifier"] as? String, !identifier.isEmpty,
      identifier == item.bundleID, Item.readVersion(item.url) == item.installedVersion
    else { return (false, "The installed app changed. Refresh first.") }
    let result = execute(
      prefix.appendingPathComponent("bin/brew").path, ["upgrade", "--cask", token])
    guard result.0 else {
      let detail = result.1.trimmingCharacters(in: .whitespacesAndNewlines)
      return (false, detail.isEmpty ? "Homebrew failed. Refresh before retrying." : String(detail.suffix(320)))
    }
    guard
      let meta = NSDictionary(contentsOf: item.url.appendingPathComponent("Contents/Info.plist")),
      Catalog.directory(item.url), meta["CFBundleIdentifier"] as? String == identifier,
      let version = meta["CFBundleShortVersionString"] as? String,
      let actual = Item.comparableVersion(version, cask: token),
      let requested = item.release?.version, let expected = Item.versionNumber(requested),
      actual.compare(expected, options: .numeric) != .orderedAscending
    else { return (false, "Homebrew finished. Refresh to confirm the version.") }
    return (true, "Updated to " + version)
  }
}
// Each result must be verified before starting another app. Leave queued
// entries untouched when the user stops or the package manager reports failure.
@MainActor enum ManagedBatch {
  static func run(_ pending: [Item], plans: [String: ManagedUpgrade],
    started: (Item) -> Void, finished: (Item, Bool, String) -> Void,
    perform: (ManagedUpgrade, Item) async -> (Bool, String) = { plan, item in
      await Task.detached { plan.protectedRun(item) }.value
    }
  ) async {
    for item in pending {
      if DryRun.active { return }
      guard !Task.isCancelled, let plan = plans[item.id] else { break }
      started(item)
      let result = await perform(plan, item)
      finished(item, result.0, result.1)
      guard result.0 else { break }
    }
  }
}

struct UpdateReview: View {
  @ObservedObject private var simulation = DryRun.shared
  @Binding var attemptedUpgrade: Bool
  let items: [Item]
  let openStore: ([Item]) -> Void
  @Environment(\.dismiss) var dismiss
  @State private var managed = [String: ManagedUpgrade]()
  @State private var pendingInstall: Item?
  @State private var confirmUpgrade = false
  @State private var installing = false
  @State private var stopping = false
  @State private var installed = Set<String>()
  @State private var needsRefresh = false
  var eligible: [Item] {
    needsRefresh ? [] : items.filter { managed[$0.id] != nil && !installed.contains($0.id) }
  }
  @State private var work: Task<Void, Never>?
  @State private var messages = [String: String]()
  @State private var files = [String: URL]()
  var downloadable: [Item] {
    items.filter { $0.installer != nil && files[$0.id] == nil && !installed.contains($0.id) }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Review \(items.count) updates").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(work != nil)
      }
      Text(
        "Download installers with published checksums together. Open the App Store or developer site for other apps. Review compatibility before installing."
      ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      let storeItems = items.filter(\.fromStore)
      if storeItems.count > 1 {
        Button(DryRun.title("Update in App Store")) { openStore(storeItems) }
          .help("Open the Updates page for App Store apps")
      }
      ScrollView {
        LazyVStack(spacing: 12) {
          ForEach(items) { item in
            HStack {
              Image(nsImage: NSWorkspace.shared.icon(forFile: item.id)).resizable().frame(
                width: 32, height: 32)
              VStack(alignment: .leading) {
                Text(item.displayName).fontWeight(.medium)
                Text(item.version + " → " + (item.release?.version ?? "—")).foregroundStyle(
                  .secondary)
              }
              Spacer()
              if managed[item.id] != nil {
                Text("Homebrew").font(.caption).foregroundStyle(.secondary)
              }
              if let result = messages[item.id] {
                Text(result).font(.caption).frame(maxWidth: 190, alignment: .trailing)
              }
              if let file = files[item.id] {
                if ["zip", "dmg"].contains(file.pathExtension), managed[item.id] == nil,
                  !item.managedCask, !installed.contains(item.id), !needsRefresh {
                  Button(DryRun.title("Install…")) { if !DryRun.updates([item]) { pendingInstall = item } }.disabled(work != nil)
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
              } else if item.inAppUpdate {
                Button(DryRun.title("Open app ↗")) { if !DryRun.updates([item]) { NSWorkspace.shared.open(item.url) } }.help(
                  "Check for updates inside the app")
              } else if let page = item.updatePage {
                Button(DryRun.title(item.fromStore ? "Open in App Store" : "Developer ↗")) {
                  if DryRun.updates([item]) { return }
                  if item.fromStore { openStore([item]) } else { NSWorkspace.shared.open(page) }
                }.help(page.absoluteString)
              }
            }
          }
        }
      }
      HStack {
        if needsRefresh {
          Text("Choose Done to refresh before retrying.").foregroundStyle(.secondary)
        } else {
          Text("\(downloadable.count) available for verified download").foregroundStyle(.secondary)
        }
        Spacer()
        if work != nil {
          ProgressView().controlSize(.small)
          if installing {
            Button(stopping ? "Stopping…" : "Stop after this app") {
              stopping = true
              work?.cancel()
            }.disabled(stopping)
          } else { Button("Cancel downloads") { work?.cancel() } }
        } else {
          if !eligible.isEmpty {
            Button(DryRun.title("Upgrade \(eligible.count) with Homebrew…")) { if !DryRun.updates(eligible) { confirmUpgrade = true } }
          }
          if !needsRefresh {
            Button(DryRun.title("Download installers…")) { begin() }.disabled(downloadable.isEmpty).buttonStyle(
              .borderedProminent)
          }
        }
      }
    }.task {
      let apps = items
      managed = await Task.detached {
        var result = [String: ManagedUpgrade]()
        for item in apps { result[item.id] = ManagedUpgrade.installed(item) }
        return result
      }.value
    }.alert("Install verified update?", isPresented: Binding(
      get: { pendingInstall != nil }, set: { if !$0 { pendingInstall = nil } }),
      presenting: pendingInstall) { item in
        Button("Cancel", role: .cancel) {}
        Button("Install") { install(item) }
      } message: { item in
        Text("Quit \(item.displayName) before installing \(item.release?.version ?? ""). Lykos will verify the downloaded file and publisher, then restore the old app if verification fails.\n\(item.installer?.url.host ?? "")")
    }.alert("Install Homebrew updates?", isPresented: $confirmUpgrade) {
      Button("Cancel", role: .cancel) {}
      Button("Upgrade") { upgrade() }
    } message: {
      Text(
        "Homebrew may update dependencies. Rollback covers the app only. Quit these apps first.\n"
          + eligible.map(\.displayName).joined(separator: ", "))
    }.padding(24).frame(width: 750, height: 490).interactiveDismissDisabled(work != nil).onDisappear
    { work?.cancel() }
  }
  func install(_ item: Item) {
    if DryRun.updates([item]) { return }
    guard work == nil, !needsRefresh, let file = files[item.id] else { return }
    guard let operation = ActiveOperations.beginPackageChange() else {
      messages[item.id] = "Another update is running. Try again when it finishes."
      return
    }
    attemptedUpgrade = true
    installing = true
    messages[item.id] = "Verifying…"
    work = Task {
      defer {
        ActiveOperations.finish(operation)
        work = nil
        installing = false
        stopping = false
      }
      do {
        try await Task.detached(priority: .userInitiated) { try AppInstall.install(item, from: file) }.value
        installed.insert(item.id)
        messages[item.id] = "Installed and verified"
        Operations.record("Verified app installation")
      } catch {
        needsRefresh = true
        messages[item.id] = error.localizedDescription
        Operations.record("App installation failed")
      }
    }
  }
  func upgrade() {
    if DryRun.updates(eligible) { return }
    let pending = eligible
    guard !pending.isEmpty, work == nil else { return }
    guard let operation = ActiveOperations.beginPackageChange() else {
      for item in pending { messages[item.id] = localized("Another update is running. Try again when it finishes.") }
      return
    }
    installing = true
    work = Task {
      defer {
        ActiveOperations.finish(operation)
        installing = false
        stopping = false
        work = nil
      }
      await ManagedBatch.run(pending, plans: managed, started: { item in
        attemptedUpgrade = true
        messages[item.id] = "Upgrading…"
      }, finished: { item, verified, message in
        // A failed command can still replace an app or its dependencies.
        // Dismissing the review triggers a new inventory before another batch.
        if verified { installed.insert(item.id) } else { needsRefresh = true }
        // Retain the result across the required rescan, without command output or paths.
        Operations.record("Homebrew \(verified ? "verified" : "failed") · \(managed[item.id]?.token ?? "cask")")
        messages[item.id] = message
      })
    }
  }
  func begin() {
    if DryRun.updates(downloadable) { return }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = "Download here"
    guard panel.runModal() == .OK, let directory = panel.url else { return }
    let pending = downloadable
    let operation = ActiveOperations.begin()
    work = Task {
      defer { ActiveOperations.finish(operation); work = nil }
      for item in pending {
        guard !Task.isCancelled, let installer = item.installer else { break }
        messages[item.id] = "Downloading…"
        do {
          files[item.id] = try await installer.download(
            name: item.url.deletingPathExtension().lastPathComponent, to: directory)
          messages[item.id] = "Verified"
          Operations.record("Installer download verified")
        } catch {
          messages[item.id] = Task.isCancelled ? "Cancelled" : error.localizedDescription
          Operations.record(Task.isCancelled ? "Installer download cancelled" : "Installer download failed")
        }
      }
    }
  }
}
