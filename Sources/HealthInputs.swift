import Foundation
import IOKit

struct BatteryCondition {
  var cycles: Int?
  var percent: Int?

  static func parse(installed: Bool?, cycles: Int?, nominal: Int?, design: Int?) -> Self {
    guard installed == true else { return Self() }
    var result = Self()
    if let cycles, (0...100_000).contains(cycles) { result.cycles = cycles }
    // NominalChargeCapacity and DesignCapacity are both in mAh.
    // MaxCapacity may instead be a normalized state of charge.
    if let nominal, let design, (100...100_000).contains(design),
      nominal > 0, nominal <= design * 2 {
      result.percent = min(100, nominal * 100 / design)
    }
    return result
  }

  static func read() -> Self {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard service != 0 else { return Self() }
    defer { IOObjectRelease(service) }
    func property(_ name: String) -> Any? {
      IORegistryEntryCreateCFProperty(service, name as CFString, nil, 0)?.takeRetainedValue()
    }
    return parse(installed: property("BatteryInstalled") as? Bool,
      cycles: property("CycleCount") as? Int, nominal: property("NominalChargeCapacity") as? Int,
      design: property("DesignCapacity") as? Int)
  }
}

enum DriveCondition {
  static func reportsFailure(_ data: Data) -> Bool {
    guard let result = try? PropertyListSerialization.propertyList(from: data, format: nil)
      as? [String: Any], let status = result["SMARTStatus"] as? String else { return false }
    return status.caseInsensitiveCompare("Failing") == .orderedSame
  }

  static func readFailure() -> Bool {
    let (ok, text) = command("/usr/sbin/diskutil", ["info", "-plist", "/"])
    return ok && reportsFailure(Data(text.utf8))
  }
}
