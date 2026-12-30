import CoreWLAN
import SwiftUI

enum SessionMode: String {
  case lowLag = "Low Lag"
  case cool = "Cool"
  case maxFan = "Max"
  static var stopWhenCool: Bool {
    UserDefaults.standard.object(forKey: "stopFanWhenCool") as? Bool ?? true
  }
  func shouldRestore(cpu: Double, gpu: Double, early: Bool) -> Bool {
    !wireless
      && (cpu <= 0 || gpu <= 0 || !cpu.isFinite || !gpu.isFinite
        || (self == .cool && early && max(cpu, gpu) < 50))
  }
  var wireless: Bool { self == .lowLag }
  var description: String {
    if wireless {
      return
        "Pause AWDL for up to 30 minutes. AirDrop, iPhone Mirroring, Handoff and AirPlay may stop working. Stop Low Lag to restore the interface."
    }
    return "Use the signed Stats utility for this Mac’s single fan. "
      + (self == .cool
        ? "Start at 40% or higher and increase with temperature for up to ten minutes."
          + (Self.stopWhenCool ? " Stop when both sensors fall below 50°C." : "")
        : "Run at maximum for up to ten minutes.")
      + " Lykos requests automatic control again when the session ends. Do not run another fan controller at the same time."
  }
  static let smc = "/Applications/Stats.app/Contents/Resources/smc"
  static let requirement =
    #"anchor apple generic and identifier "smc" and certificate leaf[subject.OU] = "RP2S87B72W""#
  static func up(_ text: String) -> Bool? {
    guard let line = text.split(separator: "\n").first, line.hasPrefix("awdl0: flags="),
      let a = line.firstIndex(of: "<"), let b = line.firstIndex(of: ">"), a < b
    else { return nil }
    return line[line.index(after: a)..<b].split(separator: ",").contains("UP")
  }
  static func automatic(_ text: String) -> Bool? {
    let lines = text.split(whereSeparator: \.isNewline)
    let counts = lines.filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("Number of fans:") }
    let modes = lines.filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("Mode:") }
    guard counts == ["Number of fans: 1.0"], lines.contains(where: { $0.hasPrefix("0: Fan #0") }),
      modes.count == 1 else { return nil }
    if modes[0] == "Mode: automatic" { return true }
    return modes[0] == "Mode: forced" ? false : nil
  }
  func restored() -> Bool? {
    if wireless {
      let (ok, report) = command("/sbin/ifconfig", ["awdl0"])
      return ok ? Self.up(report) : nil
    }
    guard
      command("/usr/bin/codesign", ["--verify", "--strict", "-R=" + Self.requirement, Self.smc]).0
    else { return nil }
    let (ok, report) = command(Self.smc, ["fans"])
    return ok ? Self.automatic(report) : nil
  }

  var supervisedOperation: FanOperation? {
    switch self {
    case .lowLag: nil
    case .cool: .supervisedCool
    case .maxFan: .supervisedMax
    }
  }
  // The privileged process never sources user files. A private marker is checked only for existence.
  func script(_ token: UUID, pid: pid_t) -> String {
    let keep = "kill -0 \(pid) 2>/dev/null && [ -f /private/tmp/burrow-\(token.uuidString)/active ]"
    let start = """
      PATH=/usr/bin:/bin:/usr/sbin:/sbin
      export PATH
      umask 077
      \(keep) || exit 1
      trap 'exit 1' HUP INT TERM
      """
    if wireless {
      return start + "\n" + """
        isup() { /sbin/ifconfig awdl0 | /usr/bin/grep -q '^awdl0: flags=[0-9]*<UP[,>]' ; }
        isup || exit 2
        restore() {
          trap - EXIT
          for retry in 1 2 3; do
            /sbin/ifconfig awdl0 up
            isup && return
            /bin/sleep 1
          done
          exit 3
        }
        trap restore EXIT
        /sbin/ifconfig awdl0 down || exit 4
        end=$(( $(/bin/date +%s) + 1800 ))
        while \(keep) && [ "$(/bin/date +%s)" -lt "$end" ]; do
          isup && break
          /bin/sleep 2
        done
        """
    }
    preconditionFailure("Manual fan control requires FanService")
  }
  static func authorize(_ script: String) -> (Bool, String) {
    command(
      "/usr/bin/osascript",
      [
        "-e", "on run argv", "-e", "do shell script (item 1 of argv) with administrator privileges",
        "-e", "end run", script,
      ])
  }
}

@MainActor final class ControlSession: ObservableObject {
  static let fan = ControlSession(wireless: false)
  static let wifi = ControlSession(wireless: true)
  private let wireless: Bool
  private let connect: @MainActor () -> FanChannel?
  private var channel: FanChannel?
  private var fanTask: Task<Void, Never>?
  private let sleepCenter: NotificationCenter
  private var sleepObserver: NSObjectProtocol?
  private let defaults: UserDefaults
  private let key: String
  private let inspect: @MainActor (SessionMode) async -> Bool?
  private let execute: @MainActor (String) async -> (Bool, String)
  private let network: @MainActor () -> (connected: Bool, name: String?)
  @Published private(set) var needsVerification: Bool {
    didSet {
      if needsVerification { defaults.set(true, forKey: key) }
      else { defaults.removeObject(forKey: key) }
    }
  }
  var requiresCheckAtQuit: Bool { mode != nil || needsVerification }
  init(wireless: Bool, defaults: UserDefaults = .standard,
    inspect: @escaping @MainActor (SessionMode) async -> Bool? = { choice in
      await Task.detached { choice.restored() }.value
    },
    execute: @escaping @MainActor (String) async -> (Bool, String) = { script in
      await Task.detached { SessionMode.authorize(script) }.value
    },
    sleepCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
    connect: @escaping @MainActor () -> FanChannel? = FanChannel.connect,
    network: @escaping @MainActor () -> (Bool, String?) = {
      let wifi = CWWiFiClient.shared().interface()
      return (wifi?.powerOn() == true && wifi?.serviceActive() == true, wifi?.ssid())
    }
  ) {
    self.wireless = wireless
    self.defaults = defaults
    self.inspect = inspect
    self.execute = execute
    self.network = network
    self.connect = connect
    self.sleepCenter = sleepCenter
    key = wireless ? "verifyAWDLRestoration" : "verifyFanRestoration"
    needsVerification = defaults.bool(forKey: key)
    if needsVerification { status = "Restoration unconfirmed" }
  }
  func verifyRestoration() async {
    guard !DryRun.active, mode == nil, needsVerification else { return }
    let recovered = await inspect(wireless ? .lowLag : .cool)
    guard !DryRun.active, mode == nil, needsVerification else { return }
    if recovered == true {
      needsVerification = false
      status = ""
      error = ""
    } else {
      error = wireless
        ? "Could not verify AWDL restoration. Check Wi-Fi before using AirDrop."
        : "Automatic control is unconfirmed. Check fan mode in Stats before quitting."
    }
  }
  @Published private(set) var mode: SessionMode?
  @Published private(set) var status = ""
  @Published var error = ""
  private var marker: URL?
  private func startFan(_ choice: SessionMode, operation: FanOperation) {
    mode = choice
    status = "Checking…"
    sleepObserver = sleepCenter.addObserver(
      forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
    fanTask = Task {
      defer {
        if let sleepObserver { sleepCenter.removeObserver(sleepObserver) }
        sleepObserver = nil
        channel?.close()
        channel = nil
        fanTask = nil
        mode = nil
        status = needsVerification ? "Restoration unconfirmed" : ""
      }
      guard await inspect(choice) == true else {
        error = "Requires a supported single fan in Auto and the signed Stats utility."
        return
      }
      guard !Task.isCancelled else { return }
      guard let link = connect() else {
        error = "Install and approve the signed Fan Service in Settings → Tools first."
        return
      }
      channel = link
      needsVerification = true
      let end = ContinuousClock.now.advanced(by: .seconds(600))
      var reply = await link.send(operation)
      while !Task.isCancelled && reply == .boosted && ContinuousClock.now < end {
        status = choice == .cool ? "Adaptive cooling" : "Maximum cooling"
        do { try await Task.sleep(for: .seconds(2)) } catch { break }
        guard !Task.isCancelled, ContinuousClock.now < end else { break }
        reply = await link.send(.renew)
        guard reply == .boosted, !Task.isCancelled else { break }
        let s = await Task.detached(priority: .utility) { readSensors() }.value
        guard !Task.isCancelled else { break }
        if choice.shouldRestore(cpu: s.cpu, gpu: s.gpu, early: SessionMode.stopWhenCool) {
          if s.cpu <= 0 || s.gpu <= 0 { reply = .unavailable }
          break
        }
      }
      let requestedStop = Task.isCancelled
      if channel != nil { link.close(); channel = nil }
      status = "Restoring…"
      // An invalidated connection releases the lease asynchronously. Verify
      // independently, even if the start reply was lost.
      let check = Task { @MainActor in
        for attempt in 0..<6 {
          if await inspect(choice) == true { return true }
          if attempt < 5 { try? await Task.sleep(for: .milliseconds(150)) }
        }
        return false
      }
      needsVerification = !(await check.value)
      if needsVerification {
        error = "Automatic control is unconfirmed. Check fan mode in Stats before quitting."
      } else if !requestedStop && reply != .boosted {
        error = "Fan protection stopped the session. Automatic control verified. " +
          (reply == .unconfirmed ? "Check fan speed and the service connection." : reply.message)
      }
    }
  }

  func stop() {
    if let fanTask {
      status = "Restoring…"
      fanTask.cancel()
      channel?.close()
      channel = nil
      return
    }
    guard let marker else { return }
    status = "Restoring…"
    do {
      try fm.removeItem(at: marker)
      self.marker = nil
    } catch {
      self.error = "Could not request restoration. Try stopping again."
    }
  }
  func begin(_ choice: SessionMode) {
    if DryRun.preview(choice.rawValue, choice.description) { return }
    guard mode == nil, !needsVerification, wireless == choice.wireless else { return }
    error = ""
    if let operation = choice.supervisedOperation {
      startFan(choice, operation: operation)
      return
    }
    let token = UUID()
    let folder = URL(fileURLWithPath: "/private/tmp/burrow-" + token.uuidString)
    let flag = folder.appendingPathComponent("active")
    let initial = network()
    if !initial.connected {
      error = "Connect to Wi-Fi first."
      return
    }
    do {
      try fm.createDirectory(
        at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      try Data().write(to: flag, options: .withoutOverwriting)
    } catch {
      self.error = error.localizedDescription
      return
    }
    mode = choice
    marker = flag
    status = "Checking…"
    Task {
      defer {
        marker = nil
        try? fm.removeItem(at: flag)
        try? fm.removeItem(at: folder)
        mode = nil
        status = needsVerification ? "Restoration unconfirmed" : ""
      }
      guard await inspect(choice) == true else {
        error = "AWDL is unavailable or already paused."
        return
      }
      guard marker != nil else { return }
      status = "Awaiting approval…"
      let script = choice.script(token, pid: getpid())
      needsVerification = true
      let watcher = Task {
        while !Task.isCancelled && marker != nil {
          try? await Task.sleep(for: .seconds(2))
          guard !Task.isCancelled, marker != nil else { break }
          let restored = await inspect(choice)
          guard !Task.isCancelled, marker != nil else { break }
          if restored == false { status = "AWDL paused" }
          let current = network()
          if !current.connected || current.name != initial.name { stop() }
        }
      }
      let outcome = await execute(script)
      watcher.cancel()
      needsVerification = await inspect(choice) != true
      if needsVerification {
        error = "Could not verify AWDL restoration. Check Wi-Fi before using AirDrop."
      } else if !outcome.0 {
        error = "Session declined or unsupported. Original state verified."
      }
    }
  }
}
struct SessionControls: View {
  @ObservedObject private var simulation = DryRun.shared
  @ObservedObject var session: ControlSession
  let wifi: Bool
  var compact = false
  @State private var pending: SessionMode?
  func pill(_ title: String, _ selected: Bool) -> some View {
    Text(localized(title)).font(.system(size: 11, weight: .semibold)).lineLimit(1)
      .minimumScaleFactor(0.75).frame(
        width: DryRun.active ? 116 : compact ? 39 : 56, height: compact ? 21 : 23
      )
      .foregroundStyle(.white.opacity(selected ? 1 : 0.82))
      .background(
        selected ? Color(rgb: 0xeac682).opacity(0.28) : Color.white.opacity(0.08), in: Capsule())
  }
  var body: some View {
    HStack(spacing: compact ? 4 : wifi ? 6 : 10) {
      if session.mode == nil && session.needsVerification {
        Button(localized("Check Again")) { Task { await session.verifyRestoration() } }
      } else if wifi {
        Button(DryRun.title(localized(session.mode == nil ? "Low Lag" : "Stop Low Lag"))) {
          if DryRun.preview("Low Lag", SessionMode.lowLag.description) { return }
          if session.mode == nil { pending = .lowLag } else { session.stop() }
        }
        .lineLimit(1).minimumScaleFactor(0.72)
        .accessibilityLabel(Text(localized("WiFi Low Latency")))
        .accessibilityValue(Text(session.mode == nil ? localized("Disabled") :
          (session.status.isEmpty ? localized("Stop Low Lag") : session.status)))
        .help(session.status.isEmpty ? SessionMode.lowLag.description : session.status)
      } else {
        Button {
          session.stop()
        } label: {
          pill("Auto", session.mode == nil)
        }.disabled(session.mode == nil).help("Let macOS manage fan speed.")
        ForEach([SessionMode.cool, .maxFan], id: \.self) { option in
          Button {
            if DryRun.preview("Fan · " + option.rawValue, option.description) { return }
            if PersonalEdition.active { session.error = PersonalEdition.explanation }
            else { pending = option }
          } label: {
            pill(DryRun.title(option.rawValue), session.mode == option)
          }.disabled(session.mode != nil).help(
            option.description)
        }
      }
    }.buttonStyle(.plain).controlSize(.small)
      .alert(
        "Start " + (pending?.rawValue ?? "") + "?",
        isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
        presenting: pending
      ) { choice in
        Button("Cancel", role: .cancel) {}
        Button("Continue…") { session.begin(choice) }
      } message: { choice in
        Text(choice.description + (wifi ? " Requires administrator approval." : " Requires the approved Fan Service."))
      }
      .alert(
        "Lykos",
        isPresented: Binding(
          get: { !session.error.isEmpty }, set: { if !$0 { session.error = "" } })
      ) {
        Button("OK") { session.error = "" }
      } message: {
        Text(session.error)
      }
  }
}
