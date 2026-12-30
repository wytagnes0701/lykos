import Charts
import SwiftUI

enum SpeedReadings {
  static let fields = ["Download", "Upload", "Latency", "Under Load"]
  static func parse(_ text: String) -> [String: String] {
    if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
      guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
      else { return [:] }
      func value(_ key: String) -> Double? {
        guard let n = json[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
        return n.doubleValue
      }
      guard json["error_code"] == nil || value("error_code") == 0 else { return [:] }
      var readings = [String: String]()
      for (key, name) in [("dl_throughput", "Download"), ("ul_throughput", "Upload")] {
        if let bits = value(key) { readings[name] = String(format: "%.2f Mbps", bits / 1e6) }
      }
      if let idle = value("base_rtt") { readings["Latency"] = String(format: "%.1f ms", idle) }
      // For separate phases, show latency from the less responsive direction.
      let phases = ["dl_responsiveness", "ul_responsiveness"].compactMap(value).filter { $0 > 0 }
      if let rpm = value("responsiveness").flatMap({ $0 > 0 ? $0 : nil }) ?? phases.min() {
        readings["Under Load"] = String(format: "%.1f ms", 60000 / rpm)
      }
      return readings
    }
    var result = [String: String]()
    for line in text.split(separator: "\n") {
      let parts = line.split(separator: ":", maxSplits: 1)
      guard parts.count == 2 else { continue }
      let label = parts[0].lowercased().trimmingCharacters(in: .whitespaces)
      let value = parts[1].trimmingCharacters(in: .whitespaces)
      if label.hasPrefix("downlink capacity") || label.hasPrefix("uplink capacity") {
        let rate = value.range(
          of: #"^[0-9]+(?:[.,][0-9]+)?\s*[kKmMgGtT]?(?:bps|bit/s)\b"#, options: .regularExpression)
        result[label.hasPrefix("downlink") ? "Download" : "Upload"] =
          rate.map { String(value[$0]) }
      }
      if label == "idle latency" || label.hasPrefix("responsiveness") || label == "latency" {
        let normalized = value.replacingOccurrences(of: "milliseconds", with: "ms")
          .replacingOccurrences(of: "millisecond", with: "ms")
        let number = normalized.range(
          of: #"[0-9]+(?:[.,][0-9]+)?\s*ms"#, options: .regularExpression)
        result[label.hasPrefix("responsiveness") ? "Under Load" : "Latency"] =
          number.map { String(normalized[$0]) }
      }
    }
    return result
  }
}
