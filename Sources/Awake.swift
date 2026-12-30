import Foundation
import UserNotifications

enum AwakeMode: String, CaseIterable {
  case both = "Screen and tasks"
  case tasks = "Tasks only"
  case screen = "Screen only"
  static var current: Self { read(.standard) }
  static func read(_ prefs: UserDefaults) -> Self {
    return Self(rawValue: prefs.string(forKey: "awakeMode") ?? "")
      ?? (prefs.bool(forKey: "tasksOnly") ? .tasks : .both)
  }
  var explanation: String {
    switch self {
    case .both: "Keep the screen and running tasks awake"
    case .tasks: "Let the screen turn off while tasks continue"
    case .screen: "Keep the screen on and use system sleep settings"
    }
  }
  func arguments(hours: Int) -> [String] { arguments(seconds: hours * 3600) }
  func arguments(seconds: Int) -> [String] {
    var args = [self == .both ? "-di" : self == .tasks ? "-i" : "-d", "-w", String(getpid())]
    if seconds > 0 { args += ["-t", String(seconds)] }
    return args
  }
}

enum AwakeDuration {
  static let options = [900, 1800, 3600, 7200, 14400, 28800, 43200, 0]

  static func preferred(_ defaults: UserDefaults) -> Int {
    let seconds = defaults.integer(forKey: "awakeSeconds")
    return options.contains(seconds) ? seconds : 0
  }

  static func label(_ seconds: Int) -> String {
    switch seconds {
    case 0: return localized("Until Stopped")
    case 900, 1800: return localized("{value} min", String(seconds / 60))
    case 3600: return localized("1 hour")
    default: return localized("{value} hours", String(seconds / 3600))
    }
  }
}

// Tests use unlaunched Process instances and deliver exit callbacks explicitly.
struct AwakeRuntime {
  static let notificationID = "awake.lowBattery"
  var defaults = UserDefaults.standard
  var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  var launch: (Process, @escaping @MainActor (Process) -> Void) throws -> Void = { task, exit in
    task.terminationHandler = { process in
      Task { @MainActor in exit(process) }
    }
    try task.run()
  }
  var terminate: (Process) -> Void = { if $0.isRunning { $0.terminate() } }
  var lowBattery: () -> Bool = { InternalBattery.lowForAwake() }
  var notify: () -> Void = {
    // Enabling protection can stop an existing session while the permission
    // request is still open. Share that request without delaying termination.
    Task { @MainActor in
      guard (try? await AlertPermission.shared.check()) == true else { return }
      let content = UNMutableNotificationContent()
      content.title = localized("Keep Screen On")
      content.body = localized("Awake stopped because battery charge is below 15%.")
      try? await UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: AwakeRuntime.notificationID, content: content, trigger: nil))
    }
  }
}
