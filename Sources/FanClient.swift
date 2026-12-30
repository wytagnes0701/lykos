import Foundation
import ServiceManagement

struct FanClient {
  enum Action: String, CaseIterable {
    case install = "Install"
    case status = "Check fan"
    case boost = "Max for 10 min"
    case restore = "Restore automatic"
    case repair = "Repair"
    case remove = "Uninstall"
    var warning: String {
      switch self {
      case .install:
        "Install a background service for signed fan control. macOS requires administrator approval."
      case .boost:
        "Run the single fan at its reported maximum for up to ten minutes. Do not use another fan controller during the session."
      case .restore: "Return the helper’s active fan session to automatic control."
      case .repair:
        "Restore automatic fan control and reinstall the background service. macOS may require administrator approval."
      case .remove: "Restore any helper session and remove the background service."
      case .status: "Read the current fan mode."
      }
    }
  }
  enum Registration: String {
    case unsupported = "Requires a notarized Developer ID build in Applications."
    case missing = "Service definition unavailable"
    case absent = "Not installed"
    case pending = "Awaiting approval in Login Items & Extensions"
    case enabled = "Installed"
    func permits(_ action: Action) -> Bool {
      switch self {
      case .enabled: action != .install
      case .absent: action == .install
      default: false
      }
    }
  }
  let state: () -> Registration
  let request: (FanOperation) async -> FanReply
  let install: () throws -> Void
  let remove: () async throws -> Void
  func perform(_ action: Action) async throws -> String {
    try DryRun.requireLive()
    let initial = state()
    guard initial.permits(action) else { throw DeviceFailure(initial.rawValue) }
    switch action {
    case .status: return await request(.status).message
    case .boost: throw DeviceFailure("Start a supervised fan session first.")
    case .restore: return await request(.restore).message
    case .remove, .repair:
      let preparation = await request(.prepareRemoval)
      let current = state()
      guard current == .enabled else {
        if current == .pending { throw DeviceFailure(current.rawValue) }
        throw DeviceFailure(
          "Fan service status changed during restoration. Check the service before retrying.")
      }
      if preparation == .interrupted {
        throw DeviceFailure("No removal confirmation. The helper may be waiting for removal. Retry Uninstall or Repair.")
      }
      guard preparation == .prepared else {
        throw DeviceFailure(
          "Removal blocked. Restore the helper’s session and check its connection.")
      }
      do { try await remove() } catch {
        switch state() {
        case .pending: throw DeviceFailure(Registration.pending.rawValue)
        case .absent:
          throw DeviceFailure("Unregister interrupted. Service no longer registered. Use Install to reinstall.")
        case .enabled:
          throw DeviceFailure("Unregister failed. Boost remains blocked. Retry removal or repair.")
        case .missing, .unsupported:
          throw DeviceFailure("Removal unconfirmed. Check the fan service status.")
        }
      }
      let removed = state()
      guard removed == .absent else {
        if removed == .pending { throw DeviceFailure(removed.rawValue) }
        throw DeviceFailure("Removal unconfirmed. Check the fan service status.")
      }
      if action == .remove { return "Unregistered." }
      fallthrough
    case .install:
      guard state() == .absent else { throw DeviceFailure("Fan service status changed. Refresh first.") }
      do { try install() } catch {
        let current = state()
        if current == .pending { return current.rawValue }
        if action == .repair && current == .absent {
          throw DeviceFailure(
            "The old service was removed. Fan service installation failed. Use Install to retry.")
        }
        throw error
      }
      let result = state()
      guard result == .enabled || result == .pending else {
        throw DeviceFailure("Fan service installation unconfirmed. Check status.")
      }
      return result.rawValue
    }
  }
  static let live: Self = {
    let service = SMAppService.daemon(plistName: HelperIdentity.label + ".plist")
    let peer =
      Bundle.main.bundleURL.path == "/Applications/Lykos.app"
      ? HelperIdentity.peer(HelperIdentity.host, HelperIdentity.label) : nil
    return Self(
      state: {
        guard peer != nil else { return .unsupported }
        switch service.status {
        case .enabled: return .enabled
        case .notRegistered: return .absent
        case .requiresApproval: return .pending
        default: return .missing
        }
      },
      request: { op in
        guard let peer else { return .denied }
        let channel = NSXPCConnection(machServiceName: HelperIdentity.label, options: .privileged)
        channel.setCodeSigningRequirement(peer)
        return await op.send(on: channel)
      }, install: { try service.register() }, remove: { try await service.unregister() })
  }()
}

// Keep a single authenticated connection for the full manual session. A newer
// client never sends the old one-shot boost opcode, even to an older daemon.
struct FanChannel {
  let send: @MainActor (FanOperation) async -> FanReply
  let close: @MainActor () -> Void

  static func connect() -> FanChannel? {
    guard !DryRun.active else { return nil }
    guard FanClient.live.state() == .enabled,
      let peer = HelperIdentity.peer(HelperIdentity.host, HelperIdentity.label) else { return nil }
    let channel = NSXPCConnection(machServiceName: HelperIdentity.label, options: .privileged)
    channel.setCodeSigningRequirement(peer)
    channel.remoteObjectInterface = NSXPCInterface(with: FanProtocol.self)
    channel.interruptionHandler = { [weak channel] in channel?.invalidate() }
    channel.resume()
    return FanChannel(send: { await $0.send(on: channel, persistent: true) },
      close: { channel.invalidate() })
  }
}
