import Foundation
import Security

@objc(BurrowFanProtocol) protocol FanProtocol {
  func request(_ operation: Int, withReply reply: @escaping (Int) -> Void)
}

enum FanOperation: Int { case status, boost, restore, prepareRemoval, supervisedMax, supervisedCool, renew }
enum FanReply: Int {
  case automatic, boosted, busy, unconfirmed, unavailable, prepared, denied, draining, interrupted
  case unsafeSpeed
  var message: String {
    switch self {
    case .unsafeSpeed: "Fan speed was too low or unavailable. Check the fan before starting another session."
    case .automatic: "Automatic fan control verified."
    case .boosted: "Fan target verified. Automatic control resumes within 10 minutes."
    case .busy: "Manual control or removal in progress. Check the active controller."
    case .unconfirmed: "Restoration unconfirmed. Check the fan and retry Restore."
    case .unavailable: "Service or signed single-fan utility unavailable."
    case .prepared: "Service ready for removal."
    case .denied: "Service access denied."
    case .interrupted:
      "No reply from the fan service. The request may have taken effect. Check fan status before retrying."
    case .draining: "The helper is waiting for removal. Retry Uninstall or Repair."
    }
  }
}
extension FanOperation {
  // Persistent channels are authenticated and resumed once by FanChannel.
  func send(on channel: NSXPCConnection, persistent: Bool = false) async -> FanReply {
    await withCheckedContinuation { continuation in
      let lock = NSLock()
      var finished = false
      func finish(_ result: FanReply) {
        lock.lock()
        let first = !finished
        finished = true
        lock.unlock()
        guard first else { return }
        if !persistent || result == .interrupted { channel.invalidate() }
        continuation.resume(returning: result)
      }
      if !persistent {
        channel.remoteObjectInterface = NSXPCInterface(with: FanProtocol.self)
        channel.interruptionHandler = { finish(.interrupted) }
        channel.invalidationHandler = { finish(.interrupted) }
        channel.resume()
      }
      guard let server = channel.remoteObjectProxyWithErrorHandler({ _ in finish(.interrupted) })
        as? FanProtocol else {
        finish(.unavailable)
        return
      }
      server.request(rawValue) { finish(FanReply(rawValue: $0) ?? .interrupted) }
      DispatchQueue.global().asyncAfter(deadline: .now() + 25) { finish(.interrupted) }
    }
  }
}

enum HelperIdentity {
  static let host = "local.burrow.Cleaner.Next"
  static let label = host + ".FanService"
  static func requirement(_ id: String, team: String) -> String {
    "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
  }
  static func valid(_ code: SecStaticCode, _ expression: String) -> Bool {
    var requirement: SecRequirement?
    return SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess
      && SecStaticCodeCheckValidity(
        code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement)
        == errSecSuccess
  }
  static func peer(_ own: String, _ other: String) -> String? {
    var running: SecCode?
    var code: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
      SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code,
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        == errSecSuccess,
      let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
      team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil,
      valid(code, requirement(own, team: team))
    else { return nil }
    return requirement(other, team: team)
  }
}

struct FanReading {
  let automatic: Bool
  let maximum, target: Int
  var actual: Double? = nil
  var minimum: Double? = nil
  var validRPM: Bool {
    guard let actual else { return false }
    return actual.isFinite && actual >= Double(max(target, 1)) * 0.3 && actual >= 300 && actual <= Double(maximum) * 1.1
  }
  static func parse(_ text: String) -> Self? {
    let lines = text.components(separatedBy: .newlines)
    func only(_ prefix: String) -> String? {
      let values = lines.filter { $0.hasPrefix(prefix) }
      return values.count == 1 ? String(values[0].dropFirst(prefix.count)) : nil
    }
    guard Double(only("Number of fans: ") ?? "") == 1, let mode = only("Mode: "),
      ["automatic", "forced"].contains(mode),
      let maximum = Double(only("Maximum speed: ") ?? ""), (3000...10000).contains(maximum),
      let target = Double(only("Target speed: ") ?? ""), (0...10000).contains(target)
    else { return nil }
    let actual = Double(only("Actual speed: ") ?? "")
    return Self(automatic: mode == "automatic", maximum: Int(maximum), target: Int(target), actual: actual,
      minimum: Double(only("Minimal speed: ") ?? ""))
  }
}

enum FanCurve {
  static func target(_ text: String, maximum: Int, floor: Int) -> Int? {
    guard floor > 0, floor <= maximum else { return nil }
    var cpu = false, gpu = false, hottest = 0.0
    for line in text.split(separator: "\n") {
      let fields = line.split(whereSeparator: { $0.isWhitespace })
      guard let key = fields.first, key.count == 6, key.last == "]",
        key.hasPrefix("[Tp") || key.hasPrefix("[Te") || key.hasPrefix("[Tg") else { continue }
      guard fields.count >= 2, let value = Double(fields[1]), value > 0, value <= 130 else { return nil }
      if key.hasPrefix("[Tg") { gpu = true } else { cpu = true }
      hottest = max(hottest, value)
    }
    guard cpu && gpu else { return nil }
    let fraction = min(1, max(0.4, 0.4 + (hottest - 50) * 0.024))
    return max(floor, Int((Double(maximum) * fraction).rounded()))
  }
}

// Serialized by the daemon. Only restore a lease we journaled before touching the fan.
final class FanLease {
  var owned: Bool
  var deadline: Date?
  var continuousDeadline: ContinuousClock.Instant?
  var draining = false
  private var owner: UUID?
  private var faultedClient: UUID?
  private var renewal: ContinuousClock.Instant?
  private var grace: ContinuousClock.Instant?
  private var lowSamples = 0
  private var target = 0
  private var maximum = 0
  private var floorRPM: Int?
  var temperatures: () -> String? = { nil }
  var adjust: (Int) -> Bool = { _ in false }

  // Only the connection that started a session can renew or lose it.
  func request(_ op: FanOperation, client: UUID, instant: ContinuousClock.Instant = .now) -> FanReply {
    switch op {
    case .supervisedMax, .supervisedCool:
      recover(instant: instant)
      guard !owned else { return .busy }
      let result = handle(op)
      if result == .boosted {
        faultedClient = nil
        owner = client
        renewal = ContinuousClock.now.advanced(by: .seconds(10))
      }
      return result
    case .renew:
      if faultedClient == client { return .unsafeSpeed }
      guard client == owner, let renewal, instant < renewal else {
        disconnect(client)
        return .unconfirmed
      }
      recover(instant: instant)
      guard owned, owner == client else { return .unconfirmed }
      self.renewal = instant.advanced(by: .seconds(10))
      return .boosted
    case .boost: return .denied // Legacy one-shot clients cannot hold a lease.
    default: return respond(to: op)
    }
  }

  func disconnect(_ client: UUID) {
    if owner == client { suspend() }
  }

  private func speedFault() {
    faultedClient = owner
    NSLog("Fan telemetry failed safety checks. Requesting automatic control.")
    suspend()
  }

  func suspend() {
    if owned { _ = handle(.restore) }
  }

  let record: (Bool) -> Bool
  let read: () -> FanReading?
  let force: (Int) -> Bool
  let restore: () -> Bool
  init(
    owned: Bool, record: @escaping (Bool) -> Bool, read: @escaping () -> FanReading?,
    force: @escaping (Int) -> Bool, restore: @escaping () -> Bool
  ) {
    self.owned = owned
    self.record = record
    self.read = read
    self.force = force
    self.restore = restore
  }
  func recover(now: Date = Date(), instant: ContinuousClock.Instant = .now) {
    guard owned else { return }
    // A clock adjustment must not extend a lease. Missing deadlines mean daemon restart.
    if let deadline, let continuousDeadline, now < deadline, instant < continuousDeadline,
      renewal.map({ instant < $0 }) ?? true { return }
    _ = handle(.restore)
  }
  // Called only by the daemon timer. A missing or implausible RPM sample or
  // lost target ends our boost early. Never acquire or change another lease.
  func watchdog(now: Date = Date(), instant: ContinuousClock.Instant = .now) {
    guard owned else { return }
    recover(now: now, instant: instant)
    guard owned, deadline != nil else { return }
    guard let sample = read(), !sample.automatic, sample.maximum == maximum,
      abs(sample.target - target) <= 1, let actual = sample.actual,
      actual.isFinite, actual > 0, actual <= Double(maximum) * 1.1
    else { speedFault(); return }
    if let grace, instant >= grace {
      lowSamples = sample.validRPM ? 0 : lowSamples + 1
      if lowSamples >= 2 { speedFault(); return }
    }
    if let floorRPM {
      guard let text = temperatures(),
        let next = FanCurve.target(text, maximum: maximum, floor: floorRPM)
      else { suspend(); return }
      if next != target {
        guard adjust(next) else { suspend(); return }
        target = next
      }
    }
  }
  func respond(to op: FanOperation) -> FanReply {
    // Restore and removal already perform recovery. A second read after cleanup
    // could require the original utility again and discard a verified result.
    if op == .status || op == .boost { recover() }
    return handle(op)
  }
  func handle(_ op: FanOperation) -> FanReply {
    if op == .prepareRemoval {
      if owned && handle(.restore) != .automatic { return .unconfirmed }
      draining = true
      return .prepared
    }
    if op == .restore && owned {
      owner = nil
      renewal = nil
      deadline = nil
      continuousDeadline = nil
      // A prior restoration may have succeeded with only the journal cleanup failing.
      if read()?.automatic != true {
        // A lost command reply does not establish whether automatic mode was restored.
        _ = restore()
        guard read()?.automatic == true else { return .unconfirmed }
      }
      guard record(false) else { return .unconfirmed }
      owned = false
      return .automatic
    }
    if draining { return .draining }
    guard let state = read() else { return .unavailable }
    if op != .boost && op != .supervisedMax && op != .supervisedCool {
      if !owned { return state.automatic ? .automatic : .busy }
      return deadline != nil && !state.automatic && state.maximum == maximum && abs(target - state.target) <= 1
        ? .boosted : .unconfirmed
    }
    guard !owned, state.automatic else { return .busy }
    if op != .boost && !state.validRPM { return .unavailable }
    maximum = state.maximum
    target = maximum
    floorRPM = nil
    if op == .supervisedCool {
      guard let minimum = state.minimum, minimum > 0, minimum <= Double(maximum),
        let actual = state.actual, let text = temperatures() else { return .unavailable }
      let floor = max(Int(minimum.rounded()), state.target, Int(actual.rounded()))
      guard let next = FanCurve.target(text, maximum: maximum, floor: floor) else { return .unavailable }
      floorRPM = floor
      target = next
    }
    guard record(true) else { return .unavailable }
    owned = true
    deadline = Date().addingTimeInterval(600)
    continuousDeadline = .now.advanced(by: .seconds(600))
    lowSamples = 0
    grace = nil
    if force(target) {
      grace = ContinuousClock.now.advanced(by: .seconds(4))
      for attempt in 0..<4 {
        if attempt > 0 { Thread.sleep(forTimeInterval: 0.25) }
        if handle(.status) == .boosted { return .boosted }
      }
    }
    return handle(.restore) == .automatic ? .unavailable : .unconfirmed
  }
}

// A tool or descendant may hold stdout open after termination. Bound the data and
// elapsed time while reading, including when a timed-out child exits successfully.
enum HardwareOutput {
  static func collect(_ process: Process, timeout: Duration) -> String? {
    collectData(process, timeout: timeout).flatMap { String(data: $0, encoding: .utf8) }
  }
  static func collectData(_ process: Process, timeout: Duration) -> Data? {
    let pipe = Pipe()
    process.standardOutput = pipe
    let handle = pipe.fileHandleForReading
    let fd = handle.fileDescriptor
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { return nil }
    do { try process.run() } catch { return nil }
    defer {
      if process.isRunning { process.terminate() }
      try? handle.close()
    }
    let deadline = ContinuousClock.now.advanced(by: timeout)
    var bytes = Data()
    var buffer = [UInt8](repeating: 0, count: 8192)
    while ContinuousClock.now < deadline {
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count > 0 {
        guard bytes.count + count < 262144 else { return nil }
        bytes.append(buffer, count: count)
        continue
      }
      if count == 0 && !process.isRunning {
        guard process.terminationReason == .exit && process.terminationStatus == 0 else {
          return nil
        }
        return bytes
      }
      if count < 0 && errno != EAGAIN && errno != EINTR { return nil }
      Thread.sleep(forTimeInterval: 0.01)
    }
    return nil
  }
}
