import Foundation

struct BatteryHealth: Equatable {
  let cycles: Int?
  let percent: Int?
  init(cycles: Int?, rawMaximum: Int?, design: Int?) {
    self.cycles = cycles.flatMap { (0...100_000).contains($0) ? $0 : nil }
    if let rawMaximum, let design, (100...100_000).contains(design),
      rawMaximum > 0, rawMaximum <= design * 12 / 10 {
      percent = min(100, Int((Double(rawMaximum) * 100 / Double(design)).rounded()))
    } else { percent = nil }
  }
}

struct FanTelemetry: Equatable {
  let rpm: Int
  let maximum: Int
  init?(count: Int, speed: Double, limit: Double) {
    guard count == 1, (3000...10000).contains(limit), speed.isFinite,
      speed >= 300, speed <= limit * 1.1 else { return nil }
    rpm = Int(speed.rounded())
    maximum = Int(limit.rounded())
  }
  static func read() -> Self? {
    let sample = readSensors()
    return Self(count: Int(sample.fanCount), speed: sample.rpm, limit: sample.maxRPM)
  }
}

// A power reading authorizes at most one action in the same display layout.
// Never infer a new target from its screen index after hot-plug or sleep.
struct DisplayReview {
  let devices: [MonitorPower.Device]
  let generation: UInt64
  let sampled: ContinuousClock.Instant
  init(_ devices: [MonitorPower.Device], generation: UInt64, sampled: ContinuousClock.Instant = .now) {
    self.devices = devices
    self.generation = generation
    self.sampled = sampled
  }
  func check(_ current: [MonitorPower.Device], generation: UInt64,
    now: ContinuousClock.Instant = .now) throws {
    guard self.generation == generation, current == devices,
      now >= sampled, now < sampled.advanced(by: .seconds(60)) else {
      throw DeviceFailure(localized("Display changed or reading expired. Read power again."))
    }
  }
}

final class DisplayEpoch: @unchecked Sendable {
  private let lock = NSLock()
  private var value: UInt64 = 0
  var current: UInt64 { lock.withLock { value } }
  func invalidate() { lock.withLock { value &+= 1 } }
}
