import SwiftUI
import UserNotifications

// This is evidence of access to one protected location, not a system-wide
// authorization token. In particular, Safari may never have created History.db.
enum DiskAccess: Equatable {
  case readable, denied, unknown

  static func probe() -> Self {
    let path = home.appendingPathComponent("Library/Safari/History.db").path
    return classify(access(path, R_OK) == 0 ? 0 : errno)
  }
  static func classify(_ result: Int32) -> Self {
    switch result {
    case 0: return .readable
    case EACCES, EPERM: return .denied
    default: return .unknown
    }
  }
  var suggestSettings: Bool { self == .denied }
  var restrictScan: Bool { self != .readable }
}

private enum DiskAccessKey: EnvironmentKey {
  static let defaultValue = DiskAccess.unknown
}
extension EnvironmentValues {
  var diskAccess: DiskAccess {
    get { self[DiskAccessKey.self] }
    set { self[DiskAccessKey.self] = newValue }
  }
}

// All alert preferences share one system grant. Never save an authorization
// decision in defaults. A later change in System Settings takes precedence.
@MainActor final class AlertPermission {
  static let shared = AlertPermission()
  private var pending: Task<Bool, Error>?

  func check() async throws -> Bool {
    guard !DryRun.active else { return false }
    let center = UNUserNotificationCenter.current()
    return try await resolve(status: { await center.notificationSettings().authorizationStatus },
      request: { guard !DryRun.active else { return false }; return try await center.requestAuthorization(options: [.alert]) })
  }

  func resolve(status: @escaping @MainActor () async -> UNAuthorizationStatus,
    request: @escaping @MainActor () async throws -> Bool) async throws -> Bool {
    if let pending { return try await pending.value }
    let task = Task { @MainActor in
      switch await status() {
      case .authorized, .provisional: return true
      case .notDetermined: return try await request()
      default: return false
      }
    }
    pending = task
    defer { pending = nil }
    return try await task.value
  }
}
