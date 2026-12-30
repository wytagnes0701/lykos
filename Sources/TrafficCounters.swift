import Charts
import SwiftUI

extension Traffic {
  init(received: UInt64, sent: UInt64, interfaces: UInt64) {
    self.init()
    self.received = received
    self.sent = sent
    self.interfaces = interfaces
  }
}

// Keep cumulative counters integral until after subtraction.
struct ProcessBytes: Equatable {
  let down, up: UInt64
  func processDelta(from prior: Self, oldBirth: TimeInterval?, newBirth: TimeInterval?) -> Transfer? {
    guard oldBirth == newBirth, down >= prior.down, up >= prior.up else { return nil }
    return Transfer(down: Double(down - prior.down), up: Double(up - prior.up))
  }
}

struct Transfer: Codable, Equatable {
  var down = 0.0, up = 0.0
  var sum: Double { down + up }
  static func + (l: Self, r: Self) -> Self { Self(down: l.down + r.down, up: l.up + r.up) }
  func since(_ old: Self, seconds: Double = 1) -> Self {
    guard seconds > 0 else { return Self() }
    return Self(down: max(0, down - old.down) / seconds, up: max(0, up - old.up) / seconds)
  }
  static func interfaceBytes(from old: Traffic, to new: Traffic, elapsed: Double) -> Self? {
    guard old.interfaces != 0, new.interfaces == old.interfaces,
      elapsed > 0, elapsed.isFinite, elapsed < 90,
      new.received >= old.received, new.sent >= old.sent, trafficContinuous(old, new) != 0 else { return nil }
    let bytes = Self(down: Double(new.received - old.received), up: Double(new.sent - old.sent))
    return bytes.sum / elapsed < Double(Int64.max) ? bytes : nil
  }
  static func physical(from old: Traffic, to new: Traffic, elapsed: Double) -> Self? {
    interfaceBytes(from: old, to: new, elapsed: elapsed)?.since(Self(), seconds: elapsed)
  }
  // Only names with verified lifetimes survive a close. Never
  // carry a measured speed into an interval for which there are no counters.
  static func recentNames(_ active: [String: Date], now: Date) -> [String: Date] {
    active.filter { (0..<60).contains(now.timeIntervalSince($0.value)) }
  }
  static func appBundle(_ path: String) -> URL? {
    guard path.hasPrefix("/"), let end = path.range(of: ".app/") else { return nil }
    return URL(fileURLWithPath: String(path[..<end.lowerBound]) + ".app")
  }
  static func rate(_ bytes: Double) -> String {
    guard bytes.isFinite && bytes >= 0 else { return "—" }
    if bytes == 0 { return "0 KB/s" }
    if bytes < 1000 { return "<1 KB/s" }
    let unit: (Double, String) =
      bytes >= 1e9 ? (1e9, "GB/s") : bytes >= 1e6 ? (1e6, "MB/s") : (1000, "KB/s")
    return String(format: unit.0 == 1000 ? "%.0f" : "%.1f", bytes / unit.0) + " " + unit.1
  }
  static func owner(executable: String?, responsible: URL?) -> URL? {
    if let direct = executable.flatMap(appBundle) { return direct }
    if let executable, Proc.standaloneName((executable as NSString).lastPathComponent) != nil {
      return nil
    }
    guard let responsible, responsible.isFileURL, responsible.pathExtension == "app",
      responsible.path.hasPrefix("/Applications/")
        || responsible.path.hasPrefix(home.path + "/Applications/")
    else { return nil }
    return appBundle(responsible.path + "/") ?? responsible
  }
  static func counters(_ text: String) -> [String: ProcessBytes] {
    var rows = [String: ProcessBytes]()
    for line in text.split(separator: "\n") {
      var parts = line.split(separator: ",", omittingEmptySubsequences: false)
      if parts.last == "" { parts.removeLast() }
      guard parts.count >= 3, let sent = UInt64(parts.removeLast()),
        let received = UInt64(parts.removeLast())
      else { continue }
      let key = parts.joined(separator: ",")
      guard let dot = key.lastIndex(of: "."), Int32(key[key.index(after: dot)...]) != nil else {
        continue
      }
      rows[key] = ProcessBytes(down: received, up: sent)
    }
    return rows
  }
  static func snapshot(_ text: String, beganAt: TimeInterval, started: (Int) -> TimeInterval?)
    -> ([String: ProcessBytes], [String: TimeInterval]) {
    var births = [String: TimeInterval]()
    let rows = counters(text).filter { key, _ in
      guard let dot = key.lastIndex(of: "."), let pid = Int(key[key.index(after: dot)...]) else { return false }
      guard let birth = started(pid) else { return true }
      // The PID may have changed hands between collection and lookup. Drop
      // the counter itself so it cannot become the new occupant's baseline.
      guard birth > 0, birth <= beganAt else { return false }
      births[key] = birth
      return true
    }
    return (rows, births)
  }
}
