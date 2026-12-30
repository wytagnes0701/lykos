import Foundation
import IOKit.ps

struct BluetoothAccessory: Identifiable, Equatable {
  let name: String
  let type: String
  let address: String?
  var percent: Int?
  var id: String { address ?? name.lowercased() }

  init(_ name: String, type: String = "", address: String? = nil, percent: Int?) {
    self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    self.type = type
    let hex = (address ?? "").lowercased().filter { $0 != ":" && $0 != "-" }
    self.address = hex.count == 12 && hex.allSatisfy(\.isHexDigit) ? hex : nil
    self.percent = percent
  }

  static func numericPercent(_ field: Any?) -> Int? {
    guard let number = field as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
      let value = Int(exactly: number.doubleValue), (0...100).contains(value) else { return nil }
    return value
  }

  static func connected(_ json: String) -> [Self] {
    parseConnected(json) ?? []
  }

  static func parseConnected(_ json: String) -> [Self]? {
    guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
          let sections = root["SPBluetoothDataType"] as? [[String: Any]], !sections.isEmpty else { return nil }
    var result = [Self]()
    for section in sections {
      guard let entries = (section["device_connected"] ?? []) as? [[String: Any]] else { return nil }
      for entry in entries {
        for (name, value) in entry {
          guard let fields = value as? [String: Any],
                !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
          func level(_ key: String) -> Int? {
            let field = fields["device_batteryLevel" + key]
            guard let raw = field as? String else { return numericPercent(field) }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let n = Int((text.hasSuffix("%") ? String(text.dropLast()) : text).trimmingCharacters(in: .whitespaces)),
                  (0...100).contains(n) else { return nil }
            return n
          }
          // If only separate earbud readings exist, show the lower one, never the case.
          let percent = level("Main") ?? level("") ?? ["Left", "Right"].compactMap(level).min()
          result.append(Self(name, type: fields["device_minorType"] as? String ?? "",
            address: fields["device_address"] as? String, percent: percent))
        }
      }
    }
    return result
  }

  // Use the accessory snapshot only to supplement a confirmed connection.
  // Some devices publish a UUID instead of the profiler's Bluetooth address.
  private static func presentName(_ source: [String: Any]) -> String? {
    guard source["Type"] as? String == "Accessory Source",
      source["Transport Type"] as? String == "Bluetooth",
      source["Is Present"] as? Bool == true,
      let raw = source["Name"] as? String else { return nil }
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
  }

  static func addingSources(_ sources: [[String: Any]], to connected: [Self]) -> [Self] {
    typealias Reading = (identifier: String?, part: String, percent: Int)
    var matches = [Int: [Reading]]()
    for source in sources {
      guard let name = presentName(source),
        let level = source["Current Capacity"] as? NSNumber,
        CFGetTypeID(level) != CFBooleanGetTypeID(),
        let maximum = source["Max Capacity"] as? NSNumber,
        CFGetTypeID(maximum) != CFBooleanGetTypeID(),
        maximum.doubleValue.isFinite, maximum.doubleValue > 0,
        level.doubleValue >= 0, level.doubleValue <= maximum.doubleValue,
        source["Accessory Category"] as? String != "Audio Battery Case"
      else { continue }
      let part = (source["Part Identifier"] as? String ?? "Single").lowercased()
      guard ["single", "left", "right", "main"].contains(part) else { continue }
      let identifier = source["Accessory Identifier"] as? String
      let identity = Self(name, address: identifier, percent: nil)
      let exact = connected.indices.filter { identity.address != nil && connected[$0].address == identity.address }
      let candidates = exact.isEmpty ? connected.indices.filter {
        connected[$0].name.caseInsensitiveCompare(identity.name) == .orderedSame
      } : exact
      guard candidates.count == 1, let i = candidates.first else { continue }
      if let address = identity.address, let other = connected[i].address, address != other { continue }
      let percent = Int((level.doubleValue / maximum.doubleValue * 100).rounded())
      let group = identity.address ?? identifier.flatMap { UUID(uuidString: $0)?.uuidString }
      matches[i, default: []].append((group, part, percent))
    }
    var result = connected
    for (i, readings) in matches where result[i].percent == nil {
      // Two name matches alone cannot establish that the buds belong together.
      if readings.count == 1 {
        result[i].percent = readings[0].percent
      } else if readings.count == 2, let id = readings[0].identifier,
        id == readings[1].identifier, Set(readings.map(\.part)) == ["left", "right"] {
        result[i].percent = min(readings[0].percent, readings[1].percent)
      }
    }
    return result
  }

  // pmset can expose a headset battery even when system_profiler omits it.
  // Only fill existing connected rows with an unambiguous name match.
  static func addingPower(_ data: Data, to connected: [Self], sources: [[String: Any]] = []) -> [Self] {
    // pmset omits part and address. Do not let it reinstate a rejected case
    // or choose between multiple present sources with the same name.
    let reported = Set(sources.compactMap(presentName))
    var levels = [String: [Int]]()
    for bytes in data.split(separator: 10) {
      // pmset may print legacy Mac Roman punctuation on individual lines.
      guard let line = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .macOSRoman),
        line.hasPrefix(" -"), line.hasSuffix("present: true"),
        let marker = line.range(of: #" \(id=[0-9]+\)\t"#, options: [.regularExpression, .backwards]),
        let end = line[marker.upperBound...].range(of: "%; "),
        let level = Int(line[marker.upperBound..<end.lowerBound]), (0...100).contains(level)
      else { continue }
      let name = line[..<marker.lowerBound].dropFirst(2).trimmingCharacters(in: .whitespaces)
      guard !name.isEmpty, !reported.contains(name) else { continue }
      levels[name, default: []].append(level)
    }
    let counts = Dictionary(grouping: connected, by: \.name)
    return connected.map { row in
      guard row.percent == nil, counts[row.name]?.count == 1,
        let values = levels[row.name], values.count == 1 else { return row }
      var filled = row
      filled.percent = values[0]
      return filled
    }
  }

  static func merge(hid: [Self], connected: [Self]) -> [Self] {
    var rows = [Self]()
    let all = hid + connected
    // Decide name uniqueness before merging so input order cannot pick a twin.
    let byName = Dictionary(grouping: all, by: { $0.name.lowercased() })
    let ambiguous = Set(byName.compactMap { name, devices in
      Set(devices.compactMap(\.address)).count > 1 ? name : nil
    })
    for (index, item) in all.enumerated() {
      if let i = rows.firstIndex(where: {
        if let a = $0.address, let b = item.address { return a == b }
        let name = item.name.lowercased()
        return $0.name.lowercased() == name &&
          ($0.address == item.address || !ambiguous.contains(name))
      }) {
        let old = rows[i]
        rows[i] = Self(old.name, type: old.type.isEmpty ? item.type : old.type,
          address: old.address ?? item.address, percent: index < hid.count ? [old.percent, item.percent].compactMap { $0 }.min() : old.percent ?? item.percent)
      } else { rows.append(item) }
    }
    return rows
  }
}

// The panel, optional menu metric and alerts share a short-lived, memory-only
// snapshot. Only worker tasks call this probe. Never cache paired-device records.
final class BluetoothSnapshot: @unchecked Sendable {
  static let shared = BluetoothSnapshot()
  private let lock = NSLock()
  private var last: ContinuousClock.Instant?
  private var rows = [BluetoothAccessory]()

  func read() -> [BluetoothAccessory] {
    read(at: { .now }, report: Self.report, power: Self.power, sources: Self.sources)
  }

  func read(at now: () -> ContinuousClock.Instant, report: () -> String?, power: () -> Data? = { nil },
    sources: () -> [[String: Any]] = { [] }) -> [BluetoothAccessory] {
    lock.lock()
    defer { lock.unlock() }
    if let last, last.duration(to: now()) < .seconds(2) { return rows }
    // A failed probe is not a disconnect. Never extend freshness on failure.
    if let snapshot = report().flatMap(BluetoothAccessory.parseConnected) {
      let readings = snapshot.contains(where: { $0.percent == nil }) ? sources() : []
      let snapshot = BluetoothAccessory.addingSources(readings, to: snapshot)
      if snapshot.contains(where: { $0.percent == nil }), let data = power() {
        rows = BluetoothAccessory.addingPower(data, to: snapshot, sources: readings)
      } else {
        rows = snapshot
      }
      last = now()
    } else if let last, last.duration(to: now()) >= .seconds(6) {
      rows.removeAll()
    }
    return rows
  }

  private static func sources() -> [[String: Any]] {
    // Optional macOS SPI used by pmset. Type zero includes accessory sources.
    typealias Copy = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPSCopyPowerSourcesByType"),
      let snapshot = unsafeBitCast(symbol, to: Copy.self)(0)?.takeRetainedValue(),
      let items = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [Any]
    else { return [] }
    return items.compactMap {
      IOPSGetPowerSourceDescription(snapshot, $0 as CFTypeRef)?.takeUnretainedValue() as? [String: Any]
    }
  }

  private static func power() -> Data? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    process.arguments = ["-g", "accps"]
    process.standardError = FileHandle.nullDevice
    return HardwareOutput.collectData(process, timeout: .milliseconds(500))
  }

  private static func report() -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
    process.arguments = ["SPBluetoothDataType", "-json", "-timeout", "2"]
    process.standardError = FileHandle.nullDevice
    return HardwareOutput.collect(process, timeout: .seconds(2))
  }
}
