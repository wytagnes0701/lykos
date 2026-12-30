import ServiceManagement
import SwiftUI

enum CleanClient {
  static let service = SMAppService.daemon(plistName: CleanTicket.label + ".plist")
  static let peer = Bundle.main.bundleURL.path == "/Applications/Lykos.app"
    ? HelperIdentity.peer(HelperIdentity.host, CleanTicket.label) : nil
  enum State: String {
    case unavailable = "Requires a Developer ID build in Applications."
    case missing = "Service definition unavailable."
    case off = "Approve once to review protected caches and stale macOS installer data."
    case pending = "Waiting for approval in Login Items & Extensions."
    case enabled = "Approved for reviewed caches and stale installer data. Other operations may still prompt."
  }
  static var state: State {
    guard peer != nil else { return .unavailable }
    switch service.status {
    case .enabled: return .enabled
    case .requiresApproval: return .pending
    case .notRegistered: return .off
    default: return .missing
    }
  }
  static func connection() -> NSXPCConnection? {
    guard state == .enabled, let peer else { return nil }
    let channel = NSXPCConnection(machServiceName: CleanTicket.label, options: .privileged)
    channel.setCodeSigningRequirement(peer)
    return channel
  }
  static func scan() async -> [Item] {
    guard let channel = connection(), !Task.isCancelled,
      let data: Data = await CleanIPC.call(channel, request: { $0.inventory(withReply: $1) }),
      !Task.isCancelled, let tickets = try? JSONDecoder().decode([CleanTicket].self, from: data),
      tickets.count <= 8192 else { return [] }
    return tickets.compactMap { Item(ticket: $0) }
  }
  static func remove(_ row: Item) async -> Bool {
    guard !DryRun.active else { return false }
    guard let ticket = row.cleanTicket, ticket.allowed, ticket.path == row.id,
      row.systemCleanup, !row.partial, !Exclusions.covers(row.id), !Task.isCancelled,
      let channel = connection() else { return false }
    return await CleanIPC.call(channel) { $0.remove(ticket.token.uuidString, withReply: $1) } == true
  }
}

struct CleanServiceControl: View {
  @ObservedObject private var simulation = DryRun.shared
  @State private var state = CleanClient.state
  @State private var installing = false
  @State private var busy = false
  @State private var failure: String?
  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: 4) {
        Text("Clean helper").font(.system(size: 14, weight: .medium))
        Text(failure ?? state.rawValue).font(.system(size: 12)).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer()
      if state == .unavailable && PersonalEdition.active {
        PersonalServiceNotice(service: "CleanService")
      } else if state == .off {
        Button(DryRun.title("Install")) { if !DryRun.preview("Clean service", "Install") { installing = true } }
      } else if state == .pending || state == .enabled {
        if state == .pending {
          Button("Settings") { SMAppService.openSystemSettingsLoginItems() }
        }
        Button(DryRun.title("Uninstall")) { change(false) }
      }
    }
    .buttonStyle(.bordered).disabled(busy).frame(minHeight: 60)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      state = CleanClient.state
    }
    .alert("Install the Clean helper?", isPresented: $installing) {
      Button("Cancel", role: .cancel) {}
      Button("Install") { change(true) }
    } message: {
      Text("Allow the signed app to scan system caches and old macOS installer data and permanently delete items you confirm. Only the active administrator can use the service.")
    }
  }

  private func change(_ install: Bool) {
    if DryRun.preview("Clean service", install ? "Install" : "Uninstall") { return }
    guard !busy, state == CleanClient.state, CleanClient.peer != nil else { return }
    busy = true
    failure = nil
    let operation = ActiveOperations.begin()
    Task {
      defer { ActiveOperations.finish(operation) }
      defer { state = CleanClient.state; busy = false }
      do {
        if install { try CleanClient.service.register() }
        else { try await CleanClient.service.unregister() }
      } catch {
        if CleanClient.state != .pending || !install { failure = error.localizedDescription }
      }
    }
  }
}
