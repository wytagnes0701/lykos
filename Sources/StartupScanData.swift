import Foundation

// Historical entries can supplement the list, never its permission timestamp.
struct StartupScanData {
  let registrations: [BackgroundApp]
  let checked: Date?
  let needsHistory: Bool
  private let seen: Set<String>

  init(snapshot: StartupSnapshot?, registrations: [BackgroundApp]) {
    self.registrations = registrations
    checked = registrations.isEmpty ? nil : snapshot?.checked
    let seen = Set(registrations.map { $0.url.path })
    self.seen = seen
    needsHistory = snapshot == nil || seen.count < (snapshot?.permissions.count ?? 0)
  }

  func supplemented(by history: [BackgroundApp]) -> [BackgroundApp] {
    registrations + history.filter { !seen.contains($0.url.path) }
  }

  static func snapshot(checked: Date, entries: [(BackgroundApp, StartupIdentity?)]) -> StartupSnapshot {
    StartupSnapshot(
      checked: checked,
      permissions: Dictionary(uniqueKeysWithValues: entries.compactMap { entry, _ in
        entry.allowed.map { (entry.url.path, $0) }
      }),
      identities: Dictionary(uniqueKeysWithValues: entries.compactMap { entry, identity in
        identity.map { (entry.url.path, $0) }
      }))
  }

  static func refreshWarning(hasSnapshot: Bool) -> String {
    hasSnapshot
      ? "Refresh failed. Showing the last saved macOS startup list."
      : "No macOS startup records were available. Showing bundled login helpers."
  }

  static func targets(_ registrations: [BackgroundApp], bundled: [URL]) -> [(URL, String)] {
    registrations.isEmpty
      ? bundled.map { ($0, "Login helper") }
      : registrations.map { ($0.url, "Allow in the background") }
  }

  static func serviceTargets(_ services: [String: ServiceInfo]) -> [(URL, String)] {
    services.map { path, service in
      (URL(fileURLWithPath: path), service.editable ? "Launch Agents" : "Background services")
    }
  }

  static func project(_ item: Item, service: ServiceInfo?, registrations: [BackgroundApp]) -> Item {
    var row = item
    row.service = service
    let record = registrations.first { $0.url.path == row.id }
    row.allowed = service?.allowed ?? record?.allowed ?? false
    row.registrationNeedsRefresh = row.group == "Allow in the background" && record?.allowed == nil
    return row
  }
}
