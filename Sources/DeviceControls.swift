import Cocoa

struct DeviceFailure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

// User-session integrations only. No shell, sudo, password, or installation.
struct DeviceTool: Equatable {
  let file: URL
  let stamp: Stamp
  static func find(_ path: String) -> Self? {
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard let stamp = Stamp(url), !stamp.directory, fm.isExecutableFile(atPath: url.path),
      let attrs = try? fm.attributesOfItem(atPath: url.path),
      let owner = attrs[.ownerAccountID] as? UInt32, owner == getuid() || owner == 0,
      let mode = attrs[.posixPermissions] as? Int, mode & 0o022 == 0
    else { return nil }
    return Self(file: url, stamp: stamp)
  }
  static var batt: Self? {
    ["/opt/homebrew/bin/batt", "/usr/local/bin/batt"].compactMap(find).first
  }
  static var betterDisplay: Self? {
    let path = "/Applications/BetterDisplay.app/Contents/MacOS/BetterDisplay"
    guard let tool = find(path), tool.file.path == path,
      NSRunningApplication.runningApplications(
        withBundleIdentifier: "pro.betterdisplay.BetterDisplay"
      )
      .contains(where: { $0.executableURL?.path == path }),
      command(
        "/usr/bin/codesign",
        [
          "--verify", "--strict",
          "-R=anchor apple generic and identifier \"pro.betterdisplay.BetterDisplay\"", path,
        ]
      ).0
    else { return nil }
    return tool
  }
  static func bundledDisplay(in bundle: Bundle) -> Self? {
    // Bundle may return a relative URL with a base, unlike the resolved tool URL.
    guard let url = bundle.url(forAuxiliaryExecutable: "m1ddc"),
      let tool = find(url.path), tool.file.path == url.path,
      tool.file.deletingLastPathComponent().path == bundle.executableURL?.deletingLastPathComponent().path
    else { return nil }
    return tool
  }
  static var display: Self? {
    if let betterDisplay { return betterDisplay }
    #if arch(arm64)
      if let tool = bundledDisplay(in: .main) { return tool }
      return ["/opt/homebrew/bin/m1ddc", "/usr/local/bin/m1ddc"].compactMap(find)
        .first { $0.file.lastPathComponent == "m1ddc" }
    #else
      return nil
    #endif
  }
  var displayBackend: DisplayBackend {
    file.lastPathComponent == "m1ddc" ? .m1ddc : .betterDisplay
  }
  func run(_ arguments: [String]) throws -> String {
    if DryRun.active {
      guard arguments == ["status", "--json"] || arguments.first == "get"
        || (arguments.first == "display" && arguments.suffix(2) == ["get", "standby"])
      else { throw DeviceFailure(DryRun.banner) }
    }
    guard geteuid() != 0, Self.find(file.path) == self else {
      throw DeviceFailure("The control tool changed or is unavailable. Check again.")
    }
    let process = Process()
    process.executableURL = file
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard let output = HardwareOutput.collect(process, timeout: .seconds(6))
    else {
      throw DeviceFailure("Request failed or timed out. Check the current state before retrying.")
    }
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

struct ChargeReading: Equatable {
  let limit: Int
  let full: Bool
  let backend: String
  let level: Int
  let pending: Bool
  let pluggedIn: Bool
  var limits: [Int] = [80]
  var title: String {
    let setting = full ? "One-time charge to 100%" : limit == 100 ? "Limit off" : "Limit \(limit)%"
    return "\(level)% · \(setting)" + (pending ? " · Applying" : "")
  }
  enum Request: String, CaseIterable {
    case limit = "Limit to 80%"
    case full = "Charge to 100% once"
    case resume = "Resume limit"
    case off = "Turn limit off"
    var args: [String] {
      switch self {
      case .limit: ["limit", "80"]
      case .full: ["charge", "full"]
      case .resume: ["charge", "cancel"]
      case .off: ["limit", "100"]
      }
    }
    func target(previous: Int) -> Int {
      switch self {
      case .limit: 80
      case .off: 100
      case .resume, .full: previous
      }
    }
    func label(_ reading: ChargeReading) -> String {
      self == .resume ? "Resume \(reading.limit)% limit" : rawValue
    }
  }
  func permits(_ request: Request, cap: Int = 80) -> Bool {
    guard !pending else { return false }
    switch request {
    case .limit: return limits.contains(cap) && limit != cap && !full
    case .full: return pluggedIn && limit < 100 && !full && level < 100
    case .resume: return full && limit < 100
    case .off: return limit < 100 && !full
    }
  }
  private struct Status: Decodable {
    struct Config: Decodable {
      let enabled, allowNonRootAccess: Bool
      let upperLimitPercent: Int
      let chargeOnceTargetPercent: Int?
    }
    struct Mode: Decodable {
      let chargingControl: Bool
      let chargeControlMode: String
      let supportedLimits: [Int]?
      let calibration: Bool
    }
    struct Charging: Decodable {
      let pluggedIn: Bool
      let chargeLimitPending, chargingToFullOverride, useAdapter: Bool?
    }
    struct Battery: Decodable { let currentChargePercent: Int }
    struct Calibration: Decodable { let phase: String }
    let configuration: Config
    let compatibility: Mode
    let charging: Charging
    let battery: Battery
    let calibration: Calibration?
  }
  static func parse(_ text: String) throws -> Self {
    let data = Data(text.utf8)
    guard let status = try? JSONDecoder().decode(Status.self, from: data),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let config = object["configuration"] as? [String: Any],
      config.keys.contains("chargeOnceTargetPercent")
    else {
      throw DeviceFailure(
        "Batt status is incomplete. A version with JSON and one-time charging is required.")
    }
    let c = status.configuration
    let mode = status.compatibility
    guard c.allowNonRootAccess, mode.chargingControl,
      ["native", "firmware", "legacy"].contains(mode.chargeControlMode),
      (mode.supportedLimits ?? []).isEmpty || mode.supportedLimits?.contains(80) == true,
      !mode.calibration || status.calibration?.phase == "Idle",
      status.charging.useAdapter != false, (1...100).contains(c.upperLimitPercent),
      c.enabled == (c.upperLimitPercent < 100),
      (0...100).contains(status.battery.currentChargePercent),
      c.chargeOnceTargetPercent == nil || (c.chargeOnceTargetPercent == 100 && c.enabled),
      (mode.supportedLimits ?? []).isEmpty || !c.enabled
        || mode.supportedLimits?.contains(c.upperLimitPercent) == true,
      status.charging.chargingToFullOverride != true || c.chargeOnceTargetPercent == 100
    else {
      throw DeviceFailure(
        "Batt cannot safely apply this policy. Check user access, mode and active calibration.")
    }
    return Self(
      limit: c.upperLimitPercent, full: c.chargeOnceTargetPercent == 100,
      backend: mode.chargeControlMode, level: status.battery.currentChargePercent,
      pending: status.charging.chargeLimitPending == true
        || (c.chargeOnceTargetPercent == 100 && status.charging.chargingToFullOverride == false),
      pluggedIn: status.charging.pluggedIn,
      limits: [80, 85, 90, 95].filter { $0 == 80 || mode.supportedLimits?.contains($0) == true })
  }
  static func apply(
    _ request: Request, expected: Self, cap: Int = 80, run: ([String]) throws -> String,
    pause: () -> Void = { Thread.sleep(forTimeInterval: 0.4) }
  ) throws -> Self {
    try DryRun.requireLive()
    let current = try parse(run(["status", "--json"]))

    guard current.backend == expected.backend, current.limit == expected.limit,
      current.full == expected.full, current.pluggedIn == expected.pluggedIn,
      current.limits == expected.limits, current.permits(request, cap: cap),
      expected.permits(request, cap: cap)
    else {
      throw DeviceFailure("Charging changed. Check again before continuing.")
    }
    // A timeout may occur after Batt has committed the policy. Only retry reads.
    _ = try? run(request == .limit ? ["limit", String(cap)] : request.args)
    for _ in 0..<4 {
      pause()
      guard let state = try? parse(run(["status", "--json"])) else { continue }
      guard state.backend == current.backend else { break }
      if !state.pending && (request != .full || state.pluggedIn)
        && state.limit == (request == .limit ? cap : request.target(previous: current.limit))
        && state.full == (request == .full)
      {
        return state
      }
    }
    throw DeviceFailure("The new charging policy is unconfirmed. Check Batt before retrying.")
  }
}

struct MonitorID: Hashable, Codable {
  let uuid: UUID
  let vendor, model, serial: UInt32
  static func identify(_ id: CGDirectDisplayID) -> Self? {
    guard CGDisplayIsBuiltin(id) == 0, CGDisplaySerialNumber(id) != 0,
      CGDisplayVendorNumber(id) != 0, CGDisplayModelNumber(id) != 0,
      let value = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
      let uuid = UUID(uuidString: CFUUIDCreateString(nil, value) as String)
    else { return nil }
    return Self(
      uuid: uuid, vendor: CGDisplayVendorNumber(id),
      model: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id))
  }

}
enum DisplayBackend: String {
  case betterDisplay = "BetterDisplay"
  case m1ddc
  func arguments(for id: MonitorID, setting: MonitorPower.State? = nil) -> [String] {
    switch self {
    case .betterDisplay:
      let selector = [
        "-UUID=" + id.uuid.uuidString, "-objectType=display", "-feature=ddc", "-vcp=0xD6",
      ]
      if let setting { return ["set"] + selector + ["-value=\(setting.rawValue)"] }
      return ["get"] + selector + ["-value"]
    case .m1ddc:
      let selector = ["display", "uuid=" + id.uuid.uuidString]
      if let setting { return selector + ["set", "standby", String(setting.rawValue)] }
      return selector + ["get", "standby"]
    }
  }
}
struct MonitorPower {
  enum State: Int {
    case on = 1
    case standby = 2
    case suspend = 3
    case off = 4
  }
  struct Device: Equatable {
    let identity: MonitorID?
    let builtin: Bool
    let active: Bool
    let mirrored: Bool
  }
  let devices: () throws -> [Device]
  let run: ([String]) throws -> String
  var backend: DisplayBackend = .betterDisplay
  var pause: () -> Void = { Thread.sleep(forTimeInterval: 0.55) }
  static func inventory() throws -> [Device] {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
      throw DeviceFailure("Display inventory unavailable.")
    }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &ids, &count) == .success, count == ids.count else {
      throw DeviceFailure("Display configuration changed.")
    }
    return ids.map { id in
      Device(
        identity: MonitorID.identify(id), builtin: CGDisplayIsBuiltin(id) != 0,
        active: CGDisplayIsActive(id) != 0 && CGDisplayIsAsleep(id) == 0,
        mirrored: CGDisplayIsInMirrorSet(id) != 0)
    }
  }
  static func resolve(_ id: MonitorID, in all: [Device]) throws -> Device {
    let matches = all.filter {
      guard let other = $0.identity else { return false }
      return other.uuid == id.uuid
        || (other.serial == id.serial && other.vendor == id.vendor && other.model == id.model)
    }
    guard matches.count == 1, let device = matches.first, device.identity == id,
      !device.builtin, !device.mirrored, id.serial != 0, id.vendor != 0, id.model != 0
    else {
      throw DeviceFailure(
        "Display changed, mirrored or disconnected. Verify the display and refresh.")
    }
    return device
  }
  func read(_ id: MonitorID) throws -> State {
    _ = try Self.resolve(id, in: devices())
    let text = try run(backend.arguments(for: id))
    let raw = text.lowercased().hasPrefix("0x") ? Int(text.dropFirst(2), radix: 16) : Int(text)
    guard let raw, let state = State(rawValue: raw) else {
      throw DeviceFailure("The monitor did not return a supported DDC power state.")
    }
    _ = try Self.resolve(id, in: devices())
    return state
  }
  static func canPowerOff(_ id: MonitorID, in all: [Device]) -> Bool {
    guard let target = try? resolve(id, in: all), target.active else { return false }
    return all.contains { other in
      guard other.active, !other.mirrored else { return false }
      if other.builtin { return true }
      guard let backup = other.identity, backup != id else { return false }
      return (try? resolve(backup, in: all)) != nil
    }
  }
  private func hasVerifiedBackup(for id: MonitorID, in all: [Device]) -> Bool {
    all.contains { other in
      guard other.active, !other.mirrored else { return false }
      if other.builtin { return true }
      guard let backup = other.identity, backup != id else { return false }
      return (try? read(backup)) == .on
    }
  }
  func change(_ id: MonitorID, from expected: State, to wanted: State) throws {
    try DryRun.requireLive()
    let all = try devices()
    let target = try Self.resolve(id, in: all)
    guard wanted == .on || wanted == .off, expected != wanted,
      try read(id) == expected
    else { throw DeviceFailure("Display state changed. Refresh first.") }
    if wanted == .off {
      guard target.active, expected == .on, Self.canPowerOff(id, in: all),
        hasVerifiedBackup(for: id, in: all)
      else { throw DeviceFailure("Keep another verified, active display on.") }
    }
    guard try devices() == all else {
      throw DeviceFailure("Display configuration changed. Refresh first.")
    }
    // Some displays stop responding as soon as the command reaches them.
    // Never repeat a write or switch backends on a missing acknowledgement.
    _ = try? run(backend.arguments(for: id, setting: wanted))
    for _ in 0..<3 {
      pause()
      guard (try? read(id)) == wanted, let current = try? devices(),
        let observed = try? Self.resolve(id, in: current) else { continue }
      // DDC can report on before macOS has reactivated the screen.
      if wanted == .on {
        if observed.active { return }
      } else if hasVerifiedBackup(for: id, in: current), (try? devices()) == current {
        return
      }
    }
    throw DeviceFailure(
      "Power change unconfirmed. Use the display’s power button if necessary, then refresh.")
  }
}
