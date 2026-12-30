import Cocoa

struct BackgroundApp {
  static func iconPath(_ url: URL) -> String {
    let components = url.pathComponents
    guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }),
      components.dropFirst(index + 1).first == "Contents"
    else { return url.path }
    return NSString.path(withComponents: Array(components.prefix(index + 1)))
  }

  static func bundled(_ apps: [URL]) -> [URL] {
    apps.filter { app in
      ["LoginItems", "LaunchAgents", "LaunchDaemons"].contains { name in
        let dir = app.appendingPathComponent("Contents/Library/" + name)
        return Catalog.directory(dir)
          && children(dir).contains {
            $0.pathExtension == "app" || $0.pathExtension == "plist"
          }
      }
    }
  }
  let url: URL, allowed: Bool?
  static func parse(_ output: String, uid: uid_t = getuid()) -> [BackgroundApp] {
    var active = false
    var kind = false
    var allowed: Bool?
    var result = [String: BackgroundApp]()
    for line in output.components(separatedBy: .newlines) {
      let text = line.trimmingCharacters(in: .whitespaces)
      if text.hasPrefix("Records for UID ") {
        active = text.hasPrefix("Records for UID \(uid) :")
        kind = false
      }
      guard active else { continue }
      if text.hasPrefix("Type:") {
        kind = text.hasPrefix("Type: app (")
        allowed = nil
      }
      if text.hasPrefix("Disposition:") { allowed = text.contains(", allowed,") }
      if kind, let allowed, text.hasPrefix("URL: "), let url = URL(string: String(text.dropFirst(5))),
        url.isFileURL, url.pathExtension == "app"
      {
        result[url.path] = BackgroundApp(url: url, allowed: allowed)
      }
    }
    return result.values.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
  }
}
// A catalog target alone identifies a filename, which multiple editions can share.
// Keep unverified suggestions out of bulk actions and expose their vendor page separately.
enum CatalogIdentity {
  static let bundles = [
    "arc": "company.thebrowser.Browser", "brave-browser": "com.brave.Browser",
    "domzilla-caffeine": "net.domzilla.caffeine", "charles": "com.xk72.Charles",
    "chatgpt": "com.openai.codex", "eclipse-ide": "org.eclipse.platform.ide",
    "ghostty": "com.mitchellh.ghostty", "google-chrome": "com.google.Chrome",
    "jetbrains-toolbox": "com.jetbrains.toolbox", "macdroid": "us.electronic.macdroid",
    "microsoft-edge": "com.microsoft.edgemac", "slack": "com.tinyspeck.slackmacgap",
    "sourcetree": "com.torusknot.SourceTreeNotMAS", "stats": "eu.exelban.Stats",
    "sublime-text": "com.sublimetext.4", "t3-code": "com.t3tools.t3code",
    "utm": "com.utmapp.UTM", "visual-studio-code": "com.microsoft.VSCode",
    "wechat": "com.tencent.xinWeChat", "wireshark-app": "org.wireshark.Wireshark",
  ]
}
struct Release {
  let version: String, homepage: URL
  var installer: Installer?
  var cask: String?
  var minimumOS: String?
  var requiredBundleID: String?
  var notes: String?
  var build: String?
  func compatible(
    with system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
  ) -> Bool {
    guard let minimumOS else { return true }
    let parts = minimumOS.split(separator: ".").compactMap { Int($0) }
    let current = [system.majorVersion, system.minorVersion, system.patchVersion]
    for (available, required) in zip(current, parts) where available != required {
      return available > required
    }
    return true
  }
  static func catalog(_ data: Data) throws -> [String: Release] {
    try inventory(data).releases
  }
  typealias Inventory = (releases: [String: Release], discontinued: [String: String])
  static func inventory(_ data: Data) throws -> Inventory {
    guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      throw CocoaError(.fileReadCorruptFile)
    }
    var result = [String: Release]()
    var discontinued = [String: String]()
    for cask in rows {
      // Retired entries are metadata only. Never construct an installer or a CLI release.
      if cask["disabled"] as? Bool == true, cask["disable_reason"] as? String == "discontinued",
        let token = cask["token"] as? String, let id = CatalogIdentity.bundles[token],
        let version = (cask["version"] as? String)?.split(separator: ",").first,
        version.first?.isNumber == true
      {
        discontinued[id] = String(version)
      }
      guard let token = cask["token"] as? String, !token.contains("@"),
        cask["disabled"] as? Bool != true,
        let version = (cask["version"] as? String)?.split(separator: ",").first,
        version.first?.isNumber == true,
        let page = cask["homepage"] as? String, let url = URL(string: page), url.scheme == "https",
        url.host != nil,
        let artifacts = cask["artifacts"] as? [[String: Any]]
      else { continue }
      if token == "codex" && artifacts.contains(where: { $0["binary"] != nil }) {
        result["cli:codex"] = Release(version: String(version), homepage: url)
      }
      let dependencies = cask["depends_on"] as? [String: Any]
      let systems = dependencies?["macos"] as? [String: [String]]
      let minimum = systems?[">="]?.first
      // A package does not have a cask app target. The older product needs a
      // vendor-guided migration. Do not present it as an in-place installation.
      if token == "bluestacks", artifacts.contains(where: { $0["pkg"] != nil }) {
        result["/Applications/BlueStacks.app"] = Release(
          version: String(version), homepage: url, minimumOS: minimum,
          requiredBundleID: "com.bluestacks.BlueStacks")
      }
      for a in artifacts {
        guard let target = a["target"] as? String, target.hasPrefix("/Applications/"),
          target.hasSuffix(".app"), a["app"] != nil
        else { continue }
        let identity = CatalogIdentity.bundles[token]
        if identity == nil && result[target]?.requiredBundleID != nil { continue }
        let fields = (cask["version"] as? String)?.split(separator: ",") ?? []
        result[target] = Release(
          version: String(version), homepage: url, installer: Installer(cask), cask: token,
          minimumOS: minimum, requiredBundleID: identity,
          build: fields.count == 2 ? String(fields[1]) : nil)
      }
    }
    return (result, discontinued)
  }
  static func fetch() async throws -> Inventory {
    let url = URL(string: "https://formulae.brew.sh/api/cask.json")!
    let (data, response) = try await (DryRun.active ? DryRun.lookup : URLSession.shared).data(from: url)
    guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }
    return try inventory(data)
  }
}
extension Item {
  static func readVersion(_ url: URL) -> String? {
    guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { return nil }
    return info["CFBundleShortVersionString"] as? String
  }
  var version: String {
    installedVersion ?? Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString")
      as? String ?? "—"
  }
  var displayName: String {
    if group == InstalledTools.group { return name }
    if let service { return service.name }
    if app
      && (url.deletingLastPathComponent().path == "/Applications"
        || url.deletingLastPathComponent().path == home.appendingPathComponent("Applications").path)
    {
      return url.deletingPathExtension().lastPathComponent
    }
    if bundleID == "com.microsoft.VSCode" { return "Visual Studio Code" }
    if app,
      let localized = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDisplayName")
        as? String, !localized.isEmpty
    {
      return localized
    }
    return url.deletingPathExtension().lastPathComponent
  }
  static func storefrontMetadata(_ url: URL) -> Bool {
    // Only check attribute presence. No receipt or attribute values are read.
    ["com.apple.appstore.storefront", "com.apple.appstore.metadata"].contains {
      (attribute: String) in
      getxattr(url.path, attribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }
  }
  var fromStore: Bool { Self.hasReceipt(url) }
  static func hasReceipt(_ url: URL) -> Bool {
    fm.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)
  }
}

// App Store receipts are only used to identify eligible apps. Their contents stay local.
extension Release {
  static func appleCatalog(_ data: Data, id: String, product: URL? = nil) throws -> Release? {
    struct Response: Decodable {
      struct Entry: Decodable {
        let bundleId: String, version: String, trackViewUrl: URL
        var trackId: Int64?
        var minimumOsVersion: String?
        var releaseNotes: String?
      }
      // One incomplete catalog entry must not hide unrelated valid products.
      struct Candidate: Decodable {
        let record: Entry?
        init(from decoder: Decoder) throws { record = try? Entry(from: decoder) }
      }
      let results: [Candidate]
    }
    let records = try JSONDecoder().decode(Response.self, from: data).results.compactMap(\.record)
    guard
      let found = records.first(where: { entry in
        let page = entry.trackViewUrl
        // The same bundle can appear more than once in a batched response.
        if let product, page.lastPathComponent != product.lastPathComponent { return false }
        return entry.bundleId == id && page.scheme == "https"
          && ["apps.apple.com", "itunes.apple.com"].contains(page.host ?? "")
          && page.user == nil && page.password == nil && page.port == nil
          && (entry.trackId.map { $0 > 0 && page.lastPathComponent == "id" + String($0) } ?? true)
      })
    else { return nil }
    return Release(
      version: found.version, homepage: found.trackViewUrl, minimumOS: found.minimumOsVersion,
      notes: found.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines))
  }
  static func newerAppleRecords(_ data: Data, originals: [String: Release]) -> [String: Release] {
    var updates = [String: Release]()
    for (bundle, original) in originals {
      guard let page = original.storeProductPage,
        let fresh = try? appleCatalog(data, id: bundle, product: page),
        fresh.storeProductPage == page, let version = Item.versionNumber(fresh.version),
        let previous = Item.versionNumber(original.version),
        version.compare(previous, options: .numeric) == .orderedDescending
      else { continue }
      updates[bundle] = fresh
    }
    return updates
  }
  // Apple's bundle and product indexes can refresh at different times.
  static func checkAppleProducts(_ originals: [String: Release]) async -> [String: Release] {
    let ids = Set(
      originals.values.compactMap { $0.storeProductPage?.lastPathComponent.dropFirst(2) })
    var updates = [String: Release]()
    for batch in productBatches(ids.map(String.init)) {
      guard !Task.isCancelled else { return [:] }
      let fresh = await checkProductBatch(batch, originals: originals)
      updates.merge(fresh) { _, newer in newer }
    }
    return updates
  }
  static func productBatches(_ ids: [String]) -> [[String]] {
    let ordered = Set(ids).sorted()
    return stride(from: 0, to: ordered.count, by: 50).map {
      Array(ordered[$0..<min($0 + 50, ordered.count)])
    }
  }
  private static func checkProductBatch(_ ids: [String], originals: [String: Release]) async -> [String: Release] {
    var endpoint = URLComponents(string: "https://itunes.apple.com/lookup")!
    endpoint.queryItems = [
      URLQueryItem(name: "id", value: ids.sorted().joined(separator: ",")),
      URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US"),
      URLQueryItem(name: "entity", value: "macSoftware"),
    ]
    var request = URLRequest(
      url: endpoint.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
    request.httpShouldHandleCookies = false
    guard let (data, response) = try? await (DryRun.active ? DryRun.lookup : URLSession.shared).data(for: request),
      (response as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled
    else { return [:] }
    return newerAppleRecords(data, originals: originals)
  }
  static func lookupApple(_ id: String) async throws -> Release? {
    var endpoint = URLComponents(string: "https://itunes.apple.com/lookup")!
    endpoint.queryItems = [
      URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US"),
      URLQueryItem(name: "bundleId", value: id), URLQueryItem(name: "entity", value: "macSoftware"),
    ]
    var request = URLRequest(url: endpoint.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    request.httpShouldHandleCookies = false
    let (data, response) = try await (DryRun.active ? DryRun.lookup : URLSession.shared).data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }
    return try appleCatalog(data, id: id)
  }
}

extension Item {
  var inAppUpdate: Bool { release?.cask == "sublime-text" && !managedCask }
  var externalUpdate: Bool {
    guard let release, !managedCask, !fromStore else { return false }
    return release.cask == nil || release.cask == "eclipse-ide" || inAppUpdate
  }
  mutating func resolveStoreLookup(_ record: Release?) {
    resolveUpdate(record)
    guard !storefrontIdentified else { return }
    suggestion = release
    release = nil
    catalogued = false
    blockedOS = nil
  }
  mutating func resolveUpdate(_ record: Release?, discontinued: [String: String] = [:]) {
    suggestion = nil
    applyCatalog(record)
    if record == nil, !fromStore, let id = bundleID {
      retiredVersion = discontinued[id]
    }
    guard let record, let token = record.cask, !managedCask else { return }
    // A packaging revision alone cannot establish that the installed build is older.
    let buildOnly =
      (token == "utm" || token == "wechat")
      && ["-", "."].contains { separator in
        let prefix = version + separator
        let suffix = record.version.dropFirst(prefix.count)
        return record.version.hasPrefix(prefix) && !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
      } && version.split(separator: ".").count == 3
    if buildOnly, record.requiredBundleID != nil, record.requiredBundleID == bundleID,
      let build = record.build, !build.isEmpty,
      build == Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    {
      release = nil
      return
    }
    guard record.requiredBundleID == nil || buildOnly else {
      return
    }
    suggestion = release
    release = nil
    // UTM publishes vX.Y.Z-N packages under the same X.Y.Z marketing version.
    // Keep the revision visible in Other matches without offering it for installation.
    catalogued =
      buildOnly && token == "utm" && record.version.hasPrefix(version + "-")
      && record.requiredBundleID == CatalogIdentity.bundles["utm"] && record.build == nil
      && suggestion != nil
  }
  static func updateInventory(_ rows: [Item]) -> [Item] {
    let updating = Set(rows.compactMap { $0.release == nil ? nil : $0.bundleID })
    return rows.filter { row in
      guard row.release == nil, row.suggestion == nil, !row.catalogued, row.blockedOS == nil,
        let identifier = row.bundleID
      else { return true }
      return !updating.contains(identifier)
    }
  }
  var updateSize: Int64 { measuredAppSize ?? bytes }
  // Group by availability on this Mac. Keep the reason visible on the row.
  var updateFilter: String {
    if release != nil { return "Outdated" }
    return catalogued || retiredVersion != nil ? "Up to Date" : "Unknown"
  }
  var updateStatus: String {
    if retiredVersion != nil { return "Discontinued" }
    if let required = blockedOS { return "Requires macOS " + required }
    return release != nil ? "Outdated" : catalogued ? "Up to Date" : "Unknown"
  }
  static func comparableVersion(_ value: String, cask: String?) -> String? {
    guard let number = versionNumber(value) else { return nil }
    let components = number.split(separator: ".")
    if cask == "brave-browser", components.count == 4, let engine = Int(components[0]), engine > 50,
      components[1] == "1"
    {
      return components.dropFirst().joined(separator: ".")
    }
    return number
  }
  static func versionNumber(_ version: String) -> String? {
    let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
    let prefix =
      trimmed.lowercased().hasPrefix("build ") ? 6 : trimmed.lowercased().hasPrefix("v") ? 1 : 0
    let result = String(trimmed.dropFirst(prefix))
    return result.first?.isNumber == true ? result : nil
  }
  mutating func applyCatalog(_ record: Release?) {
    blockedOS = nil
    retiredVersion = nil
    if let required = record?.requiredBundleID, required != bundleID {
      release = nil
      catalogued = false
      managedCask = false
      return
    }
    release = record
    managedCask = ManagedUpgrade.installed(self) != nil
    guard let record, let installed = Self.comparableVersion(version, cask: record.cask),
      let latest = Self.versionNumber(record.version)
    else {
      release = nil
      catalogued = false
      return
    }
    catalogued = true
    if latest.compare(installed, options: .numeric) != .orderedDescending {
      release = nil
    } else if !record.compatible() {
      blockedOS = record.minimumOS
      release = nil
    }
  }
}
