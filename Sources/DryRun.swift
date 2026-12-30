import SwiftUI
import UniformTypeIdentifiers

struct PreviewReport: Codable, Equatable {
  struct Entry: Codable, Equatable {
    let category, action, target: String
    let bytes: Int64
    let protection: String?
    let activePIDs: [Int32]
    init(_ category: String, _ action: String, _ target: String, bytes: Int64 = 0,
         protection: String? = nil, activePIDs: [Int32] = []) {
      self.category = category
      self.action = action
      self.target = target
      self.bytes = protection == nil ? max(0, bytes) : 0
      self.protection = protection
      self.activePIDs = activePIDs
    }
  }

  let operation: String
  let created: Date
  let entries: [Entry]
  let estimatedBytes: Int64
  let protectedItems: Int
  let activeProcesses: Int

  init(_ operation: String, _ entries: [Entry]) {
    self.operation = operation
    created = Date()
    self.entries = entries
    estimatedBytes = entries.reduce(Int64(0)) { $0 + min(Int64.max - $0, $1.bytes) }
    protectedItems = entries.filter { $0.protection != nil }.count
    activeProcesses = Set(entries.flatMap(\.activePIDs)).count
  }

  func export(to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(self).write(to: url, options: .atomic)
  }

  @MainActor static func removal(_ operation: String, chosen: [Item], inventory: [Item],
    permanent: Set<String>) -> Self {
    let selected = Set(chosen.map(\.id))
    let apps = NSWorkspace.shared.runningApplications
    let running = Set(apps.compactMap { $0.bundleIdentifier?.lowercased() })
    let exclusions = Exclusions.paths
    var seen = Set<String>()
    var details = [Entry]()
    for row in chosen + inventory where seen.insert(row.id).inserted {
      let held = row.held(by: running)
      let locked = row.partial || row.reviewOnly || row.vendorUninstall || row.aiRetention?.locked == true
        || row.gradleLocked || (row.managedExternally && !row.selectableRuntime)
        || Exclusions.covers(row.id, in: exclusions)
        || ["/private/var/db/diagnostics", "/private/var/db/uuidtext", "/var/db/diagnostics", "/var/db/uuidtext"]
          .contains { row.id == $0 || row.id.hasPrefix($0 + "/") }
      guard selected.contains(row.id) || locked || held else { continue }
      let pids = apps.compactMap { app -> Int32? in
        if app.bundleURL?.path == row.id { return app.processIdentifier }
        guard held, !row.gradleLocked, let id = app.bundleIdentifier?.lowercased(),
          row.held(by: [id]) else { return nil }
        return app.processIdentifier
      }
      let reason: String?
      if locked { reason = "Protected, incomplete or managed separately" }
      else if held || !pids.isEmpty { reason = "In use" }
      else if row.cleanTicket == nil && !row.matchesScan { reason = "Changed since scan" }
      else { reason = nil }
      let action = row.group == InstalledTools.group ? "Homebrew uninstall" :
        row.runtime != nil ? "Remove runtime" : row.cleanTicket != nil ? "Clean helper deletion" : row.systemCleanup ? "Administrator deletion" :
        permanent.contains(row.id) ? "Permanent deletion" : "Move to Trash"
      details.append(Entry(row.group, action, row.id, bytes: row.bytes, protection: reason, activePIDs: pids))
    }
    return Self(operation, details)
  }
}

// The switch is process-wide, including detached tasks. No simulation flag or report is persisted.
final class DryRun: ObservableObject {
  static let shared = DryRun()
  static let lookup = URLSession(configuration: .ephemeral)
  static let banner = "Dry-Run — No changes will be made"
  private let lock = NSLock()
  private var flag: Bool
  @Published private(set) var enabled: Bool
  @Published private(set) var report: PreviewReport?
  @Published var scratch = [String: Any]()
  @MainActor private var panel: NSPanel?

  static func requested(_ env: [String: String], _ arguments: [String]) -> Bool {
    env["LYKOS_SIMULATE"] == "1" || env["BURROW_SIMULATE"] == "1" || arguments.contains("--simulate")
  }
  private init() {
    let value = Self.requested(ProcessInfo.processInfo.environment, CommandLine.arguments)
    flag = value
    enabled = value
  }
  static var active: Bool { shared.lock.withLock { shared.flag } }
  static func requireLive() throws {
    if active { throw DeviceFailure(banner) }
  }
  static func title(_ action: String) -> String {
    active ? "◉ " + localized("Simulation preview") + " · " + action : action
  }

  @MainActor @discardableResult func set(_ value: Bool) -> Bool {
    guard value != enabled else { return true }
    guard !ActiveOperations.isBusy, ControlSession.fan.mode == nil,
      ControlSession.wifi.mode == nil, !SpeedCheck.shared.running else { return false }
    lock.withLock { flag = value }
    scratch.removeAll()
    panel?.close()
    panel = nil
    report = nil
    enabled = value
    return true
  }

  @MainActor static func preview(_ operation: String, _ target: String) -> Bool {
    preview(PreviewReport(operation, [.init(operation, "Preview", target)]))
  }
  @MainActor static func preview(_ report: @autoclosure () -> PreviewReport) -> Bool {
    guard active else { return false }
    let value = report()
    shared.report = value
    #if !TESTING
    let panel = shared.panel ?? NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .resizable],
      backing: .buffered, defer: false)
    panel.title = banner
    panel.isReleasedWhenClosed = false
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.contentViewController = NSHostingController(rootView: ReportView(report: value))
    panel.setContentSize(NSSize(width: 720, height: 490))
    panel.center()
    shared.panel = panel
    panel.makeKeyAndOrderFront(nil)
    #endif
    return true
  }
  @MainActor static func updates(_ items: [Item]) -> Bool {
    preview(PreviewReport("Updates", items.map { item in
      let pids = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == item.id }.map(\.processIdentifier)
      let source = item.fromStore ? "App Store" : item.inAppUpdate ? "In-app" : item.managedCask ? "Homebrew" : "Installer"
      return .init(source, (item.installedVersion ?? "?") + " → " + (item.release?.version ?? "?"),
        item.id, protection: item.blockedOS, activePIDs: pids)
    }))
  }
}

private enum SimulationBusyKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
  var dryRunBusy: Bool {
    get { self[SimulationBusyKey.self] }
    set { self[SimulationBusyKey.self] = newValue }
  }
}

// Reserve the window's top row even when the preview banner is hidden.
struct DryRunHeader: View {
  let enabled: Bool
  let busy: Bool

  var body: some View {
    HStack {
      Spacer(minLength: 80)
      HStack(spacing: 10) {
        if enabled {
          Label(DryRun.banner, systemImage: "eye.fill")
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
            .lineLimit(1).minimumScaleFactor(0.8)
          DryRunSwitch(busy: busy).labelsHidden().tint(.black)
        } else {
          DryRunSwitch(busy: busy).foregroundStyle(.white)
        }
      }
      .padding(.horizontal, 10).frame(height: 28)
      .background(enabled ? Color.orange : Color.black.opacity(0.2), in: Capsule())
    }
    .padding(.trailing, 16).frame(height: 40)
  }
}

struct DryRunSwitch: View {
  @Environment(\.dryRunBusy) private var inheritedBusy
  @ObservedObject private var mode = DryRun.shared
  var busy = false
  @State private var blocked = false
  var body: some View {
    Toggle("Dry-Run", isOn: Binding(get: { mode.enabled }, set: { value in
      if inheritedBusy || busy || !mode.set(value) { blocked = true }
    })).toggleStyle(.switch).controlSize(.small)
      .help("Preview operations without applying changes")
      .alert("Finish active tasks before changing Dry-Run mode.", isPresented: $blocked) {
        Button("OK") {}
      }
  }
}

private struct ReportView: View {
  let report: PreviewReport
  @State private var failure = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Label(report.operation, systemImage: "eye.fill").font(.title2.bold())
      HStack(spacing: 24) {
        Text("Estimated: \(size(report.estimatedBytes))")
        Text("Protected: \(report.protectedItems)")
        Text("Active processes: \(report.activeProcesses)")
      }.font(.headline)
      Text("Estimates exclude protected items. Only detected processes are counted. Actual operations recheck eligibility. Trash does not free space immediately.")
        .font(.caption).foregroundStyle(.secondary)
      List {
        ForEach(Array(Set(report.entries.map(\.category))).sorted(), id: \.self) { category in
          Section(category) {
            ForEach(report.entries.indices.filter { report.entries[$0].category == category }, id: \.self) { index in
              let row = report.entries[index]
              VStack(alignment: .leading) {
                HStack {
                  Text(row.action)
                  Spacer()
                  if let reason = row.protection { Label(reason, systemImage: "lock").foregroundStyle(.orange) }
                  else if row.bytes > 0 { Text(size(row.bytes)) }
                }
                Text(verbatim: row.target).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
              }
            }
          }
        }
      }
      HStack {
        Text(failure).foregroundStyle(.red)
        Spacer()
        Button("Export Report") {
          let panel = NSSavePanel()
          panel.allowedContentTypes = [.json]
          panel.nameFieldStringValue = "Lykos-Preview.json"
          if panel.runModal() == .OK, let url = panel.url {
            do { try report.export(to: url); failure = "" } catch { failure = error.localizedDescription }
          }
        }
      }
    }.padding(20).frame(minWidth: 600, minHeight: 360)
  }
}

extension Store {
  func previewRemoval(_ permanent: Set<String> = []) -> Bool {
    guard DryRun.active else { return false }
    let name = chosen.contains { $0.group == "Applications" || $0.group == InstalledTools.group }
      ? "Uninstall" : previewCategory
    return DryRun.preview(.removal(name, chosen: chosen, inventory: rows, permanent: permanent))
  }
}

// The disk store uses its existing calculation and read paths. Suppress
// snapshots, baselines and resume flags while running a simulated review.
final class PreviewDefaults: UserDefaults {
  static let shared = PreviewDefaults()
  override func set(_ value: Any?, forKey key: String) {}
  override func set(_ value: Bool, forKey key: String) {}
  override func set(_ value: Int, forKey key: String) {}
  override func removeObject(forKey key: String) {}
}

@propertyWrapper struct SessionSetting<Value>: DynamicProperty {
  @ObservedObject private var mode = DryRun.shared
  private var live: AppStorage<Value>
  private let key: String
  var wrappedValue: Value {
    get { mode.enabled ? (mode.scratch[key] as? Value ?? live.wrappedValue) : live.wrappedValue }
    nonmutating set {
      if mode.enabled { mode.scratch[key] = newValue }
      else { live.wrappedValue = newValue }
    }
  }
  var projectedValue: Binding<Value> {
    Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
  }
  init(wrappedValue: Value, _ key: String) where Value == Bool {
    self.key = key
    live = AppStorage(wrappedValue: wrappedValue, key)
  }
  init(wrappedValue: Value, _ key: String) where Value == String {
    self.key = key
    live = AppStorage(wrappedValue: wrappedValue, key)
  }
  init(wrappedValue: Value, _ key: String) where Value == Int {
    self.key = key
    live = AppStorage(wrappedValue: wrappedValue, key)
  }
  init(wrappedValue: Value, _ key: String) where Value == Data {
    self.key = key
    live = AppStorage(wrappedValue: wrappedValue, key)
  }
}
