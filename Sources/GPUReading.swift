import Foundation
import IOKit

// Match the core count and utilization to the same accelerator. An unavailable
// counter must not turn into an observed zero in the interval average.
struct GPUReading {
  let cores: Int
  let usage: Double?
  static func read() -> Self {
    let device = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
    guard device != 0 else { return Self(cores: 0, usage: nil) }
    defer { IOObjectRelease(device) }
    let cores =
      IORegistryEntryCreateCFProperty(device, "gpu-core-count" as CFString, nil, 0)?
      .takeRetainedValue() as? NSNumber
    return Self(cores: cores?.intValue ?? 0, usage: utilization(device))
  }
  private static func utilization(_ device: io_service_t) -> Double? {
    let stats =
      IORegistryEntryCreateCFProperty(device, "PerformanceStatistics" as CFString, nil, 0)?
      .takeRetainedValue() as? [String: Any]
    guard let percent = (stats?["Device Utilization %"] as? NSNumber)?.doubleValue,
      (0...100).contains(percent)
    else { return nil }
    return percent
  }
  static func mean(_ samples: [Double?]) -> Double? {
    let valid = samples.compactMap { $0 }.filter { (0...100).contains($0) }
    return valid.isEmpty ? nil : valid.reduce(0, +) / Double(valid.count)
  }
  // Sample during the existing one-second card interval, without starting a separate timer.
  static func interval() async -> [Double?] {
    let device = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
    defer { if device != 0 { IOObjectRelease(device) } }
    guard device != 0 else {
      try? await Task.sleep(for: .seconds(1))
      return []
    }
    var points = [Double?]()
    for i in 1...4 {
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return [] }
      if i < 4 { points.append(utilization(device)) }
    }
    return points
  }
}
