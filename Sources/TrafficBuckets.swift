import Charts
import SwiftUI

// App counters can describe both legs of a relay. Only the separate interface
// deltas contribute to device totals, even if the rows appear to agree.
struct TrafficAccounting: Codable, Equatable {
  var measured: Transfer?
  var partial = false
  var excess = false
  // Optional so existing saved buckets still decode.
  var missingAppSamples: Bool?
  var proxy: [String: Transfer]?
  mutating func include(_ part: Self) {
    if let traffic = part.proxy {
      if proxy == nil { proxy = [:] }
      for (name, bytes) in traffic { proxy![name, default: Transfer()] = proxy![name, default: Transfer()] + bytes }
    }
    if let bytes = part.measured { measured = (measured ?? Transfer()) + bytes }
    partial = partial || part.partial || part.measured == nil
    excess = excess || part.excess
    if part.missingAppSamples == true { missingAppSamples = true }
  }
  static func interval(_ apps: [String: Transfer], measured: Transfer?) -> Self {
    guard let measured else { return Self(partial: true) }
    let counters = apps.values.reduce(Transfer(), +)
    return Self(measured: measured,
      excess: counters.down > measured.down || counters.up > measured.up)
  }
  var note: String {
    if missingAppSamples == true {
      return localized("Some app readings are missing. App totals may also overlap.")
    }
    if excess { return "App counters exceeded interface traffic. Relays or timing can cause overlap." }
    if partial { return "Interface data incomplete. App counters may overlap." }
    return "App counters can overlap through a VPN or proxy. Don’t add the rows."
  }
}

struct TrafficBucket: Codable {
  var start: TimeInterval
  var apps: [String: Transfer]
  // Absent in earlier archives. Never infer interface bytes from existing rows.
  var accounting: TrafficAccounting?
  static let ranges = ["Live", "1 hour", "1 day", "7 days", "30 days"]
  static let spans: [TimeInterval] = [0, 3600, 86400, 604800, 2_592_000]
  static func prune(_ history: inout [Self], now: TimeInterval) {
    history.removeAll { $0.start < now - spans.last! || $0.start > now }
  }
  static func merge(_ rows: [String: Transfer], measured: Transfer? = nil,
    missingApps: Bool = false, proxy: [String: Transfer] = [:], at time: TimeInterval, into history: inout [Self]) {
    let minute = floor(time / 60) * 60
    if history.last?.start != minute {
      prune(&history, now: time)
      if history.last?.start != minute {
        history.append(Self(start: minute, apps: [:], accounting: TrafficAccounting()))
      }
    }
    let last = history.count - 1
    if history[last].accounting == nil { history[last].accounting = TrafficAccounting(partial: true) }
    var part = TrafficAccounting.interval(rows, measured: measured)
    if !proxy.isEmpty { part.proxy = proxy }
    history[last].accounting?.include(part)
    if missingApps { history[last].accounting?.missingAppSamples = true }
    for (app, value) in rows where value.sum > 0 {
      history[last].apps[app, default: Transfer()] =
        history[last].apps[app, default: Transfer()] + value
    }
  }
  static func summary(_ history: [Self], range: Int, now: TimeInterval) -> (
    apps: [String: Transfer], accounting: TrafficAccounting
  ) {
    guard range > 0 && spans.indices.contains(range) else { return ([:], TrafficAccounting()) }
    var values = [String: Transfer]()
    var result = TrafficAccounting()
    var previousMinute: TimeInterval?
    for bucket in history where bucket.start >= now - spans[range] && bucket.start <= now {
      if let previousMinute, bucket.start - previousMinute > 60 { result.missingAppSamples = true }
      previousMinute = bucket.start
      result.include(bucket.accounting ?? TrafficAccounting(partial: true))
      for (name, value) in bucket.apps { values[name, default: Transfer()] = values[name, default: Transfer()] + value }
    }
    return (values, result)
  }
}
// Only keep a short in-memory list of measured senders. An idle row may
// outlive a panel close only if the same process still has matching counters.
struct TrafficSenders {
  private struct Sender {
    let name: String
    let birth: TimeInterval
    let seen: Date
  }
  private var recent = [String: Sender]()
  mutating func note(_ key: String, name: String, birth: TimeInterval?, now: Date) {
    guard let birth, birth > 0 else { return }
    recent[key] = Sender(name: name, birth: birth, seen: now)
  }
  mutating func idleNames(births: [String: TimeInterval], now: Date) -> [String: Date] {
    recent = recent.filter { key, sender in
      births[key] == sender.birth && (0..<TrafficBucket.spans.last!).contains(now.timeIntervalSince(sender.seen))
    }
    var result = [String: Date]()
    for sender in recent.values { result[sender.name] = max(result[sender.name] ?? .distantPast, sender.seen) }
    return result
  }
  static func ranked(_ rates: [String: Transfer], seen: [String: Date]) -> [(String, Transfer)] {
    let sorted = rates.sorted { a,b in
      if a.value.sum != b.value.sum { return a.value.sum > b.value.sum }
      let left = seen[a.key] ?? .distantPast, right = seen[b.key] ?? .distantPast
      return left == right ? a.key < b.key : left > right
    }
    // All active senders remain accessible even when the panel fills up.
    return sorted.enumerated().compactMap { index, pair in
      index < 12 || pair.value.sum > 0 ? (pair.key, pair.value) : nil
    }
  }
}
