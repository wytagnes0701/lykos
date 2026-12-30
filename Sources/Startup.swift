import SwiftUI
import Security

struct LaunchAgent {
  let label: String
  let disabled: Bool
  static var domain: String { "gui/\(getuid())" }
  static func overrides(_ output: String) -> [String: Bool] {
    var map = [String: Bool]()
    for line in output.components(separatedBy: .newlines) {
      let parts = line.components(separatedBy: " => ")
      guard parts.count == 2 else { continue }
      let key = parts[0].trimmingCharacters(in: .whitespaces)
      let value = parts[1].trimmingCharacters(in: .whitespaces)
      guard key.hasPrefix("\""), key.hasSuffix("\""), ["enabled", "disabled"].contains(value) else {
        continue
      }
      map[String(key.dropFirst().dropLast())] = value == "disabled"
    }
    return map
  }
  static func settings(system: Bool = false) -> [String: Bool]? {
    let (ok, text) = command("/bin/launchctl", ["print-disabled", system ? "system" : domain])
    guard ok, text.contains("disabled services") else { return nil }
    return overrides(text)
  }
  static func read(_ url: URL, overrides: [String: Bool], root: URL = home) -> Self? {
    guard
      url.deletingLastPathComponent().path
        == root.appendingPathComponent("Library/LaunchAgents").path,
      url.pathExtension == "plist", url.resolvingSymlinksInPath().path == url.path,
      let attributes = try? fm.attributesOfItem(atPath: url.path),
      attributes[.ownerAccountID] as? UInt32 == getuid(),
      (attributes[.size] as? Int ?? Int.max) < 1_048_576,
      let data = try? Data(contentsOf: url),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let label = plist["Label"] as? String, !label.hasPrefix("com.apple."),
      label.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9._-]+\z"#, options: .regularExpression) != nil,
      label + ".plist" == url.lastPathComponent
    else { return nil }
    return Self(label: label, disabled: overrides[label] ?? (plist["Disabled"] as? Bool ?? false))
  }
  static func validLabel(_ label: String) -> Bool {
    !label.lowercased().hasPrefix("com.apple.") && !label.lowercased().hasPrefix("com.teamviewer.")
      && label.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9._-]{1,254}\z"#, options: .regularExpression)
        != nil
  }
  static func systemCommand(_ label: String, enabled: Bool) -> String? {
    guard validLabel(label) else { return nil }
    return "/bin/launchctl " + (enabled ? "enable" : "disable") + " system/" + label
  }
  static func change(_ item: Item) -> String? {
    guard !DryRun.active else { return DryRun.banner }
    return apply(item, root: home, readOverrides: settings(system:)) { system, label, enabled in
      if system {
        guard let script = systemCommand(label, enabled: enabled) else {
          return (false, "Invalid service identifier.")
        }
        return SessionMode.authorize(script)
      }
      return command("/bin/launchctl", [enabled ? "enable" : "disable", domain + "/" + label])
    }
  }
  static func apply(
    _ item: Item, root: URL, readOverrides: (Bool) -> [String: Bool]?,
    request: (Bool, String, Bool) -> (Bool, String)
  ) -> String? {
    guard !DryRun.active else { return DryRun.banner }
    let system = item.service?.system == true
    guard item.startupEditable, let map = readOverrides(system), Stamp(item.url) == item.stamp
    else {
      return "Refresh Startup first."
    }
    let label: String
    if let helper = item.loginLabel {
      guard item.service == nil, loginHelper(item.url, overrides: map) == helper,
        map[helper] == !item.allowed
      else {
        return "The helper changed. Refresh Startup first."
      }
      label = helper
    } else {
      guard let service = item.service,
        let current = ServiceInfo.inspect(item.url, system: system, overrides: map, root: root),
        current.editable, current.label == service.label, current.allowed == item.allowed,
        Stamp(item.url) == item.stamp
      else {
        return "The agent changed. Refresh Startup first."
      }
      label = current.label
    }
    guard validLabel(label) else { return "Invalid service identifier." }
    let (ok, detail) = request(system, label, !item.allowed)
    guard ok else { return detail.isEmpty ? "macOS declined this change." : detail }
    return readOverrides(system)?[label] == item.allowed && Stamp(item.url) == item.stamp
      ? nil : "Could not confirm the new setting. Refresh Startup."
  }
}
struct StartupSwitch: View {
  @ObservedObject private var simulation = DryRun.shared
  let item: Item
  @ObservedObject var store: Store
  @State var confirm = false
  @State var saving = false
  var body: some View {
    if DryRun.active {
      Button(DryRun.title(item.allowed ? "Disable" : "Enable")) {
        _ = DryRun.preview(PreviewReport("Startup", [.init(item.service?.system == true ? "System" : "Login",
          item.allowed ? "Disable" : "Enable", item.service?.label ?? item.loginLabel ?? item.id)]))
      }
    } else {
    Toggle(item.displayName, isOn: Binding(get: { item.allowed }, set: { _ in confirm = true }))
      .toggleStyle(StartupToggleStyle()).labelsHidden().disabled(saving || store.busy)
      .alert(
        (item.allowed ? "Disable " : "Enable ") + item.displayName
          + (item.service?.system == true ? " at system startup?" : " at login?"),
        isPresented: $confirm
      ) {
        Button("Cancel", role: .cancel) {}
        Button(item.allowed ? "Disable" : "Enable") {
          saving = true
          let operation = ActiveOperations.begin()
          Task {
            defer { ActiveOperations.finish(operation) }
            let result = await Task.detached { LaunchAgent.change(item) }.value
            saving = false
            if let result {
              store.message = result
            } else if let index = store.rows.firstIndex(where: {
              $0.id == item.id && $0.stamp == item.stamp && $0.service?.label == item.service?.label
            }) {
              store.rows[index].allowed = !item.allowed
              store.rows[index].service?.known = true
              store.rows[index].service?.evidence = .override
              store.rows[index].service?.allowed = !item.allowed
            }
          }
        }
      } message: {
        Text(
          item.service?.system == true
            ? "This changes startup for all users and requires administrator approval. It does not stop a running service. The change may take effect after restart.\n\n"
              + (item.service?.label ?? "")
            : "This changes the launch setting for your account. Running processes are unaffected. Changes may take effect at next login."
        )
      }
    }
  }
}

struct ServiceInfo {
  let label: String, name: String, detail: String
  var allowed: Bool
  let editable: Bool
  var system = false
  var vendorManaged: Bool { label.lowercased().hasPrefix("com.teamviewer.") }
  var known = true
  var running = false
  var lastExit: Int?
  var missing = false
  var iconPath: String?
  // Search metadata only. Never retain launch arguments or use this to authorize a change.
  var executablePath: String?
  var registrationPath: String?
  var searchFields: [String] {
    [label, ServicePresentation.product(label) ?? "", registrationPath ?? "", executablePath ?? ""]
  }
  static func embeddedProgram(_ value: String?) -> String? {
    guard let value, value.hasPrefix("Contents/"), !value.contains(where: { $0.isNewline }),
      value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
        !$0.isEmpty && $0 != "." && $0 != ".."
      }) else { return nil }
    return value
  }
  // Empty legacy registrations sometimes outlive their definition. Use only a
  // locally installed, matching agent as a search hint, never as a launch target.
  static func legacyAgent(_ label: String, root: URL) -> String? {
    guard label == "com.google.keystone.agent" || label == "com.google.keystone.xpcservice"
    else { return nil }
    let app = root.appendingPathComponent(
      "Library/Google/GoogleSoftwareUpdate/GoogleSoftwareUpdate.bundle/Contents/Resources/GoogleSoftwareUpdateAgent.app")
    let executable = app.appendingPathComponent("Contents/MacOS/GoogleSoftwareUpdateAgent")
    guard Catalog.directory(app), app.resolvingSymlinksInPath().path == app.path,
      Bundle(url: app)?.bundleIdentifier == "com.google.Keystone.Agent",
      CleanRules.regular(executable), executable.resolvingSymlinksInPath().path == executable.path,
      fm.isExecutableFile(atPath: executable.path) else { return nil }
    return executable.path
  }
  var indirect = false
  var evidence: Evidence = .unknown
  var runtimeKnown = false
  var order: Int {
    if vendorManaged { return 2 }
    return indirect || missing || !known ? 1 : 0
  }
  // Equal product names can represent distinct agents and daemons.
  // Order by registration location before falling back to service label.
  func precedes(_ other: Self) -> Bool {
    if order != other.order { return order < other.order }
    let comparison = name.localizedStandardCompare(other.name)
    if comparison != .orderedSame { return comparison == .orderedAscending }
    let path = registrationPath ?? ""
    let otherPath = other.registrationPath ?? ""
    return path == otherPath ? label < other.label : path < otherPath
  }
  var issue: Bool { lastExit != nil }
  var warning: String? { issue ? "Error" : missing ? "Missing program" : nil }
  var hint: String {
    if let lastExit { return "Last exit code: " + String(lastExit) + " · " + label }
    if missing { return "The program this startup item launches is missing. · " + label }
    return label
  }
  static func executable(_ path: String?, system: Bool) -> Bool {
    guard let path, path.hasPrefix("/") else { return false }
    if !system { return fm.isExecutableFile(atPath: path) }
    // launchd starts daemons as a system account. A root-only executable may
    // correctly lack execute access for the user looking at Startup.
    var info = stat()
    return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
      && info.st_uid == 0 && info.st_mode & 0o100 != 0 && info.st_mode & 0o022 == 0
  }
  static func inspect(_ url: URL, system: Bool, overrides: [String: Bool]?, root: URL = home, embedded: Bool = false,
    probe: (String, Bool) -> (runtime: Bool?, exit: Int?) = ServiceInfo.status)
    -> Self?
  {
    guard url.pathExtension == "plist", CleanRules.regular(url),
      let stamp = try? fm.attributesOfItem(atPath: url.path),
      (stamp[.size] as? Int ?? Int.max) < 1_048_576,
      let data = try? Data(contentsOf: url),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let label = plist["Label"] as? String, !label.isEmpty, !label.hasPrefix("com.apple.")
    else { return nil }
    let path = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first
    let relative = embedded ? embeddedProgram(plist["BundleProgram"] as? String) : nil
    let file = (path ?? relative).map { URL(fileURLWithPath: $0).lastPathComponent }
    let name =
      file.flatMap {
        ["sh", "bash", "zsh", "env", "python", "python3", "open", ""].contains($0) ? nil : $0
      } ?? label
    // An unavailable domain cannot establish whether the plist default applies.
    let flag = plist["Disabled"]
    let validDefault = flag.map { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() } ?? true
    let allowed: Bool? = overrides.flatMap { map in
      if let disabled = map[label] { return !disabled }
      return validDefault && (path != nil || relative != nil) ? !(flag as? Bool ?? false) : nil
    }
    let kind = system ? "System background service" : "User background service"
    var missing = false
    if let path, path.hasPrefix("/"), !fm.fileExists(atPath: path), !path.hasPrefix("/System/") {
      missing = true
    }
    let observed = probe(label, system)
    let directory = url.deletingLastPathComponent().path
    let personal = !system && directory == root.appendingPathComponent("Library/LaunchAgents").path
    let shared = directory == (system ? "/Library/LaunchDaemons" : "/Library/LaunchAgents")
    let owner = stamp[.ownerAccountID] as? UInt32
    let secure = ((stamp[.posixPermissions] as? Int ?? 0o777) & 0o022) == 0
    let direct = (shared && owner == 0) || (personal && (owner == getuid() || owner == 0))
    let matches =
      url.lastPathComponent == label + ".plist"
      || (personal && label == "org.virtualbox.vboxwebsvc"
        && url.lastPathComponent == "org.virtualbox.vboxwebsrv.plist")
    let editable =
      validDefault && allowed != nil && direct && secure && matches && LaunchAgent.validLabel(label)
      && !missing && executable(path, system: system)
    return Self(
      label: label, name: ServicePresentation.name(label, fallback: name),
      detail: ServicePresentation.detail(label, kind: kind), allowed: allowed == true,
      editable: editable, system: system, known: allowed != nil,
      running: observed.runtime == true, lastExit: observed.exit, missing: missing,
      iconPath: ServicePresentation.appPath(path),
      executablePath: path.flatMap { value in
        guard value.hasPrefix("/"), !value.contains(where: { $0.isNewline }),
          URL(fileURLWithPath: value).standardizedFileURL.path == value else { return nil }
        return value
      } ?? relative, registrationPath: embedded ? nil : url.path, indirect: embedded || path == nil,
      evidence: !validDefault || (path == nil && relative == nil) ? .incomplete :
        overrides?[label] == nil ? .definition : .override, runtimeKnown: observed.runtime != nil)
  }
  static func inventory(apps: [URL]) -> [String: Self] {
    var results = [String: Self]()
    let user = LaunchAgent.settings()
    let system = LaunchAgent.settings(system: true)
    for folder in [
      home.appendingPathComponent("Library/LaunchAgents"),
      URL(fileURLWithPath: "/Library/LaunchAgents"), URL(fileURLWithPath: "/Library/LaunchDaemons"),
    ] where Catalog.directory(folder) {
      let global = folder.lastPathComponent == "LaunchDaemons"
      for file in children(folder) where file.pathExtension == "plist" {
        let target = file.resolvingSymlinksInPath()
        guard
          target.path == file.path
            || (folder.path.hasPrefix("/Library/") && target.path.hasPrefix("/Library/")
              && target.lastPathComponent == file.lastPathComponent),
          let stamp = Stamp(target), !stamp.directory
        else { continue }
        let map = global ? system : user
        if var entry = inspect(target, system: global, overrides: map) {
          entry.indirect = entry.indirect || target.path != file.path
          entry.registrationPath = file.path
          results[target.path] = entry
        } else {
          let label = file.deletingPathExtension().lastPathComponent
          guard !label.hasPrefix("com.apple.") else { continue }
          let observed = status(label, system: global)
          var entry = restricted(label: label, system: global, overrides: map,
            readable: fm.isReadableFile(atPath: target.path), runtime: observed.runtime,
            exit: observed.exit, path: file.path)
          if folder.path == home.appendingPathComponent("Library/LaunchAgents").path {
            entry.executablePath = legacyAgent(label, root: home)
          }
          results[target.path] = entry
        }
      }
    }
    var labels = Set(results.values.map(\.label))
    for app in apps {
      let folder = app.appendingPathComponent("Contents/Library/LaunchAgents")
      guard Catalog.directory(folder) else { continue }
      for file in children(folder) {
        guard let entry = inspect(file, system: false, overrides: user, embedded: true), user?[entry.label] != nil,
          labels.insert(entry.label).inserted
        else { continue }
        var nested = entry
        nested.indirect = true
        nested.iconPath = app.path
        results[file.path] = nested
      }
    }
    return results
  }
}

// Public signing metadata is a display hint, never authorization for a change.
struct StartupIdentity: Codable, Equatable {
  let identifier: String
  let team: String

  static func metadata(_ url: URL) -> (identity: Self?, publisher: String?) {
    var code: SecStaticCode?
    var info: CFDictionary?
    guard url.pathExtension == "app", Catalog.directory(url),
      SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        == errSecSuccess, let values = info as? [String: Any],
      let identifier = values[kSecCodeInfoIdentifier as String] as? String, !identifier.isEmpty,
      let plist = values[kSecCodeInfoPList as String] as? [String: Any],
      plist["CFBundleIdentifier"] as? String == identifier,
      let team = values[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
      let certificates = values[kSecCodeInfoCertificates as String] as? [SecCertificate],
      let leaf = certificates.first
    else { return (nil, nil) }
    let name = SecCertificateCopySubjectSummary(leaf) as String?
    return (Self(identifier: identifier, team: team), name)
  }
}

// Never use cached permissions to authorize a change to a launch service.
struct StartupSnapshot: Codable {
  let checked: Date
  let permissions: [String: Bool]
  var identities: [String: StartupIdentity]?
  static var location: URL {
    let id = Bundle.main.bundleIdentifier ?? "local.burrow.Cleaner.Next"
    return home.appendingPathComponent("Library/Caches/" + id + "/background.plist")
  }
  var apps: [BackgroundApp] { registrations { StartupIdentity.metadata($0).identity } }
  func registrations(identity: (URL) -> StartupIdentity?) -> [BackgroundApp] {
    permissions.compactMap { path, allowed in
      let url = URL(fileURLWithPath: path)
      guard path.hasPrefix("/"), url.standardizedFileURL.path == path,
        url.pathExtension == "app", Catalog.directory(url),
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey])
          .contentModificationDate
      else { return nil }
      if let saved = identities?[path] {
        guard identity(url) == saved else { return nil }
      } else if modified > checked {
        return nil
      }
      return BackgroundApp(url: url, allowed: modified > checked ? nil : allowed)
    }
  }
  // The permission snapshot expires after a week. An older list can still
  // identify previously seen paths, never permissions or editable helpers.
  static func historicalApps(from file: URL = location, installed: Set<String>,
    identity: (URL) -> StartupIdentity? = { StartupIdentity.metadata($0).identity }
  ) -> [BackgroundApp] {
    guard let prior = decode(file, maximumAge: 30 * 86400) else { return [] }
    return prior.permissions.keys.compactMap { path in
      guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
      let url = URL(fileURLWithPath: path)
      guard url.pathExtension == "app", url.standardizedFileURL.path == path,
        installed.contains(BackgroundApp.iconPath(url)), Catalog.directory(url),
        url.resolvingSymlinksInPath().path == path,
        let current = identity(url)
      else { return nil }
      if let previous = prior.identities?[path], current != previous { return nil }
      return BackgroundApp(url: url, allowed: nil)
    }
  }
  static func read(from file: URL = location) -> Self? {
    decode(file, maximumAge: 7 * 86400)
  }
  private static func decode(_ file: URL, maximumAge: TimeInterval) -> Self? {
    guard CleanRules.regular(file), let attrs = try? fm.attributesOfItem(atPath: file.path),
      attrs[.ownerAccountID] as? UInt32 == getuid(), (attrs[.size] as? Int ?? Int.max) < 1_048_576,
      let data = try? Data(contentsOf: file),
      let value = try? PropertyListDecoder().decode(Self.self, from: data),
      (0...maximumAge).contains(-value.checked.timeIntervalSinceNow)
    else { return nil }
    return value
  }
  func save(to file: URL = location) throws {
    try DryRun.requireLive()
    let parent = file.deletingLastPathComponent()
    try fm.createDirectory(
      at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard Catalog.directory(parent) else { throw CocoaError(.fileWriteNoPermission) }
    try PropertyListEncoder().encode(self).write(to: file, options: .atomic)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }
}

extension LaunchAgent {
  static func loginHelper(_ app: URL, overrides: [String: Bool]) -> String? {
    guard app.pathExtension == "app", Catalog.directory(app) else { return nil }
    let folder = app.appendingPathComponent("Contents/Library/LoginItems")
    guard Catalog.directory(folder) else { return nil }
    let labels = children(folder).compactMap { url -> String? in
      guard url.pathExtension == "app", Catalog.directory(url),
        let label = Bundle(url: url)?.bundleIdentifier,
        !label.hasPrefix("com.apple."), overrides[label] != nil,
        label.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9._-]+\z"#, options: .regularExpression) != nil
      else { return nil }
      return label
    }
    return labels.count == 1 ? labels[0] : nil
  }
}

struct StartupIndicator: View {
  let enabled: Bool
  var body: some View {
    Capsule().fill(enabled ? Color(rgb: 0x36b597) : Color.white.opacity(0.22))
      .frame(width: 24, height: 14)
      .overlay(alignment: enabled ? .trailing : .leading) {
        Circle().fill(.white).frame(width: 10, height: 10).padding(2)
      }.frame(width: 32, height: 30, alignment: .trailing).contentShape(Rectangle())
  }
}
struct StartupToggleStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      StartupIndicator(enabled: configuration.isOn)
    }
    .buttonStyle(.plain).accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }
    }
  }
}

// These names describe the product associated with a launch label. They never
// establish trust or make a service editable.
enum ServicePresentation {
  static let names: [String: String] = [
    "com.microsoft.Powerpoint.WindowDocumentResolverBroker": "WindowDocumentResolverBroker",
    "com.jetbrains.toolbox": "JetBrains Toolbox",
    "com.logitech.manager.daemon": "Logi Options Daemon",
    "com.microsoft.update.agent": "Microsoft AutoUpdate",
    "com.microsoft.teams.TeamsUpdaterDaemon": "Microsoft Teams classic",
    "org.virtualbox.vboxwebsvc": "VirtualBox", "com.oracle.java.Java-Updater": "Java Updater",
    "com.google.keystone.agent": "GoogleSoftwareUpdateAgent",
    "com.google.keystone.xpcservice": "GoogleSoftwareUpdateAgent",
    "com.teamviewer.desktop": "TeamViewer", "com.teamviewer.teamviewer": "TeamViewer",
    "com.teamviewer.service": "TeamViewer",
    "com.teamviewer.UninstallerWatcher": "TeamViewer Uninstaller",
  ]
  static let products: [String: String] = [
    "com.action1.agent": "Action1 Corporation", "org.wireshark.ChmodBPF": "Wireshark",
    "com.docker.socket": "Docker Inc", "com.microsoft.autoupdate.helper": "Microsoft AutoUpdate",
    "com.microsoft.office.licensingV2.helper": "Microsoft Office Licensing",
    "com.microsoft.office.licensingV3.helper": "Microsoft Corporation",
    "com.xk72.charles.ProxyHelper": "Charles",
    "com.microsoft.EdgeUpdater.wake.system": "Microsoft Corporation",
    "com.google.GoogleUpdater.wake": "Google LLC", "com.jetbrains.toolbox": "JetBrains s.r.o.",
    "com.logitech.manager.daemon": "Logitech Options",
    "com.oracle.oss.mysql.mysqld": "Oracle America, Inc.",
    "com.microsoft.SyncReporter": "Microsoft OneDrive",
    "com.microsoft.OneDriveMigrationLauncher": "Microsoft Corporation",
    "com.google.keystone.agent": "Google Updater",
    "com.google.keystone.xpcservice": "Google Updater",
    "com.oracle.java.Java-Updater": "Oracle Java",
    "com.microsoft.teams.TeamsUpdaterDaemon": "Microsoft Teams",
    "io.netbird.client": "NetBird GmbH", "netbird": "NetBird GmbH",
  ]
  static func appPath(_ path: String?) -> String? {
    guard let path, path.hasPrefix("/"), let separator = path.range(of: ".app/") else { return nil }
    let candidate = String(path[..<separator.lowerBound]) + ".app"
    let url = URL(fileURLWithPath: candidate)
    guard candidate == url.standardizedFileURL.path,
      ["/Applications/", "/Library/", home.path + "/Library/", home.path + "/Applications/"]
        .contains(where: { candidate.hasPrefix($0) }),
      Catalog.directory(url)
    else { return nil }
    return candidate
  }
  static func name(_ label: String, fallback: String) -> String {
    if ["com.teamviewer.teamviewer_service", "com.teamviewer.teamviewer_desktop"].contains(label) {
      return "TeamViewer"
    }
    if label == "org.virtualbox.vboxwebsrv" { return "VirtualBox" }
    if label.hasPrefix("com.microsoft.OneDrive") || label == "com.microsoft.SyncReporter" {
      return "OneDrive"
    }
    if label.hasPrefix("us.zoom.updater") { return "zoom.us" }
    return names[label] ?? fallback
  }
  static func product(_ label: String) -> String? {
    var product = products[label]
    if label.hasPrefix("com.microsoft.OneDrive"), product == nil { product = "Microsoft OneDrive" }
    if label.hasPrefix("us.zoom.") { product = "Zoom Video Communications, Inc." }
    return product
  }
  static func detail(_ label: String, kind: String) -> String {
    let product = label.hasPrefix("com.teamviewer.") ? "Vendor or security service" : product(label)
    return kind + (product.map { " · " + $0 } ?? "")
  }
  static func failure(_ output: String) -> Int? {
    for line in output.split(separator: "\n") {
      let text = line.trimmingCharacters(in: .whitespaces)
      // launchctl reports signal termination separately from normal exit.
      let signal = "last terminating signal = "
      if text.hasPrefix(signal), let token = text.dropFirst(signal.count).split(separator: ":").last,
        let number = Int(token.trimmingCharacters(in: .whitespaces)), (1..<Int(NSIG)).contains(number)
      {
        return -number
      }
      let prefix = "last exit code = "
      if text.hasPrefix(prefix), let value = Int(text.dropFirst(prefix.count)), value != 0 {
        return value
      }
    }
    return nil
  }
}
