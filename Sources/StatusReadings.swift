import CoreWLAN
import SwiftUI
import SystemConfiguration

enum StatusReading {
  static func healthRating(_ score: Int) -> String {
    switch score {
    case 85...: return localized("Excellent")
    case 65...: return localized("Good")
    case 45...: return localized("Fair")
    default: return Language.current == "en" ? "Needs Attention" : localized("Needs attention")
    }
  }

  // The health clock includes sleep. Never substitute elapsed awake time on failure.
  static func bootUptime() -> TimeInterval {
    var mib = [CTL_KERN, KERN_BOOTTIME]
    var boot = timeval()
    var size = MemoryLayout<timeval>.size
    guard sysctl(&mib, 2, &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return 0 }
    return max(0, Date().timeIntervalSince1970 - Double(boot.tv_sec))
  }

  static func memoryHelp(_ s: Sample, dram: Double?) -> String {
    let read = panelMemory
    return [
      localized("App Memory {value}, all apps and background processes", read(s.appMemory)),
      localized("Wired Memory {value}, held by the system kernel", read(s.memory.wired)),
      localized("Compressed") + " " + read(s.memory.compressed),
      dram.map { localized("Memory Power") + " " + ChipPower.label($0) },
    ].compactMap { $0 }.joined(separator: "\n")
  }
  static func panelMemory(_ bytes: Int64) -> String {
    guard bytes >= 1 << 30 else { return memory(bytes) }
    return (Double(bytes) / 1_073_741_824).formatted(.number.precision(.fractionLength(0...2)))
      + " GB"
  }
  static func memory(_ bytes: Int64) -> String {
    guard bytes >= 0 else { return "—" }
    let divisor: Double = bytes >= 1 << 30 ? 1_073_741_824 : bytes >= 1 << 20 ? 1_048_576 : 1024
    let value = Double(bytes) / divisor
    let digits = divisor == 1_073_741_824 ? 1 : 0
    let number = value.formatted(.number.precision(.fractionLength(digits)).grouping(.never))
    return number + (divisor == 1_073_741_824 ? " GB" : divisor == 1_048_576 ? " MB" : " KB")
  }
  static func rate(_ bytes: Int64) -> String {
    if bytes > 0 && bytes < 1000 { return "<1 KB/s" }
    return size(bytes) + "/s"
  }
  static func highDiskActivity(from previous: DiskTraffic, to current: DiskTraffic,
    elapsed: TimeInterval) -> Bool {
    guard elapsed.isFinite, elapsed > 0, elapsed <= 15, previous.read > 0, previous.written >= 0,
      current.read >= previous.read, current.written >= previous.written else { return false }
    let total = Double(current.read - previous.read) + Double(current.written - previous.written)
    return total / elapsed > 157_286_400
  }
  static func diskRates(from previous: DiskTraffic, to current: DiskTraffic, elapsed: TimeInterval)
    -> (read: String, written: String)?
  {
    guard elapsed.isFinite, elapsed > 0, previous.read > 0, previous.written >= 0,
      current.read >= previous.read, current.written >= previous.written else { return nil }
    let read = Double(current.read - previous.read) / elapsed
    let written = Double(current.written - previous.written) / elapsed
    guard max(read, written) < Double(Int64.max) else { return nil }
    return (rate(Int64(read)), rate(Int64(written)))
  }
  static func storageDescription(capacity: Int64, free: Int64, rates: String) -> String {
    guard capacity > 0 else { return "Measuring disk activity…" }
    let used = storageDetail(capacity: capacity, free: free, rates: "", elapsed: 0)
    return [
      String(format: "%.0f GB Free", Double(free) / 1e9), used,
      String(format: "%.0f GB", Double(capacity) / 1e9), rates,
    ]
    .filter { !$0.isEmpty }.joined(separator: ", ")
  }
  static func storageDetail(capacity: Int64, free: Int64, rates: String, elapsed: TimeInterval)
    -> String
  {
    guard capacity > 0 else { return "Measuring disk activity…" }
    if !rates.isEmpty && elapsed.truncatingRemainder(dividingBy: 12) >= 6 { return rates }
    let used = max(0, capacity - max(0, free))
    return String(
      format: "%.0f GB used · %.0f%%", Double(used) / 1e9, 100 * Double(used) / Double(capacity))
  }
  // Preserve the live percentage while smoothing the text across short spikes.
  static func loadLabel(_ history: [Double], current: Double) -> String {
    guard current >= 0 else { return "Unavailable" }
    let recent = history.suffix(6)
    return utilization(recent.isEmpty ? current : recent.reduce(0, +) / Double(recent.count))
  }
  static func memoryDetail(used: Double, swap: Int64) -> String {
    let gib = 1_073_741_824.0
    let swapText = (Double(swap) / gib).formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX")))
    return String(format: "%.2f GB · ", used / gib)
      + swapText + " GB swap"
  }
  static func utilization(_ value: Double) -> String {
    if value < 0 { return "Unavailable" }
    if value < 20 { return "idle" }
    if value < 40 { return "normal" }
    return value < 80 ? "busy" : "high"
  }
  static func uptime(_ seconds: Int) -> String {
    let days = seconds / 86400
    let hours = (seconds / 3600) % 24
    let minutes = (seconds / 60) % 60
    let hoursText = "\(hours) " + (hours == 1 ? "hr" : "hrs")
    let minutesText = "\(minutes) min"
    if days > 0 {
      let dayText = "\(days) " + (days == 1 ? "day" : "days")
      if hours > 0 { return dayText + ", " + hoursText }
      return minutes > 0 ? dayText + ", " + minutesText : dayText
    }
    return hours > 0 ? hoursText + ", " + minutesText : minutesText
  }
  static func loadAverages(_ values: [Double]) -> String {
    values.map { String(format: "%.2f", $0) }.joined(separator: " · ")
  }
  static func detailPower(_ value: Double?) -> String {
    value.map { String(format: "%.2f W", $0) } ?? ""
  }
  static func normalized(_ history: [Double], against other: [Double]) -> [Double] {
    let peak = max(1, history.max() ?? 0, other.max() ?? 0)
    return history.map { max(0, $0) * 100 / peak }
  }
}
struct NetworkLink {
  var kind = "Offline", device = "", ipv4 = "", signal = "", speed = "", proxy = ""
  static func signalLabel(_ rssi: Int) -> String {
    guard rssi < 0 else { return "" }
    let strength = rssi >= -60 ? "Strong" : rssi >= -70 ? "Good" : rssi >= -80 ? "Fair" : "Weak"
    return strength + ", " + String(rssi) + " dBm"
  }
  static func linkLabel(mode: Int, band: Int, rate: Double) -> String {
    let standard = [4: "Wi-Fi 4", 5: "Wi-Fi 5", 6: "Wi-Fi 6"][mode]
    let frequency = [1: "2.4 GHz", 2: "5 GHz", 3: "6 GHz"][band]
    let speed = rate.isFinite && rate > 0 ? String(format: "%.0f Mbps", rate) : nil
    return [standard, frequency, speed].compactMap { $0 }.joined(separator: ", ")
  }
  static func read() -> Self {
    var link = Self()
    guard let store = SCDynamicStoreCreate(nil, "Lykos status" as CFString, nil, nil) else {
      return link
    }
    func state(_ path: String) -> [String: Any] {
      SCDynamicStoreCopyValue(store, path as CFString) as? [String: Any] ?? [:]
    }
    guard
      let device =
        (state("State:/Network/Global/IPv4")["PrimaryInterface"]
        ?? state("State:/Network/Global/IPv6")["PrimaryInterface"]) as? String
    else { return link }
    link.device = device
    link.ipv4 =
      (state("State:/Network/Interface/" + device + "/IPv4")["Addresses"] as? [String])?.first ?? ""
    let config = state("State:/Network/Global/Proxies")
    let types = ["HTTP", "HTTPS", "SOCKS", "ProxyAutoConfig"].filter {
      config[$0 + "Enable"] as? Int == 1
    }
    link.proxy = types.isEmpty ? "Direct" : types.joined(separator: ", ")
    if let wifi = CWWiFiClient.shared().interface(), wifi.interfaceName == device {
      link.kind = "Wi-Fi"
      link.signal = signalLabel(wifi.rssiValue())
      link.speed = linkLabel(
        mode: wifi.activePHYMode().rawValue, band: wifi.wlanChannel()?.channelBand.rawValue ?? 0,
        rate: wifi.transmitRate())
    } else if device.hasPrefix("utun") {
      link.kind = "VPN"
    } else if device.hasPrefix("en") {
      link.kind = "Ethernet"
    } else {
      link.kind = device
    }
    return link
  }
}
struct StatusLine: View {
  let values: [Double]
  let tint: Color
  var samples = 32
  var body: some View {
    Canvas { context, bounds in
      guard let initial = values.first else { return }
      // Keep the latest point on the right while the dashboard fills its history.
      let series = Array(repeating: initial, count: max(0, samples - values.count)) + values
      let step: CGFloat = bounds.width / CGFloat(series.count - 1)
      var points = [CGPoint]()
      for (i, n) in series.enumerated() {
        let fraction = CGFloat(min(100.0, max(n, 0.0))) / 100
        let y: CGFloat = 1 + (bounds.height - 2) * (1 - fraction)
        points.append(CGPoint(x: step * CGFloat(i), y: y))
      }
      var stroke = Path()
      stroke.move(to: points[0])
      for i in 1..<points.count {
        let a = points[i - 1]
        let b = points[i]
        // Round the samples without overshooting either end of a spike.
        let middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        stroke.addQuadCurve(to: middle, control: a)
        if i == points.count - 1 { stroke.addLine(to: b) }
      }
      var fill = stroke
      fill.addLine(to: CGPoint(x: bounds.width, y: bounds.height))
      fill.addLine(to: CGPoint(x: 0, y: bounds.height))
      fill.closeSubpath()
      context.fill(
        fill,
        with: .linearGradient(
          Gradient(colors: [tint.opacity(0.25), tint.opacity(0.01)]), startPoint: .zero,
          endPoint: CGPoint(x: 0, y: bounds.height)))
      context.stroke(stroke, with: .color(tint.opacity(0.94)), lineWidth: 1.5)
    }
  }
}
struct Readout: View {
  let title: String
  let value: String
  var body: some View {
    let parts = value.split(separator: " ")
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      if title == "THERMAL" && parts.count == 4 {
        Text(String(parts[0]))
        unit("CPU").padding(.trailing, 16)
        Text(String(parts[2]))
        unit("GPU")
      } else if value.hasSuffix("%") {
        Text(String(value.dropLast()))
        unit("%")
      } else if let first = parts.first {
        Text(String(first))
        if parts.count > 1 { unit(parts.dropFirst().joined(separator: " ")) }
      }
    }.font(.system(size: title == "THERMAL" ? 23 : 27, weight: .bold)).lineLimit(1)
      .minimumScaleFactor(0.75).monospacedDigit()
  }
  func unit(_ s: String) -> some View {
    Text(s).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.78))
  }
}
extension View {
  // Anchor to the visible badge, keeping the chart and value outside its hit area.
  func statusBadge<Content: View>(
    _ name: String, value: String, open: Binding<Bool>,
    @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    overlay(alignment: .topTrailing) {
      Button {
        open.wrappedValue.toggle()
      } label: {
        Text(localized(value)).font(.system(size: 11, weight: .semibold)).fixedSize().hidden()
          .padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel(localized(name)).accessibilityValue(localized(value))
        .popover(
          isPresented: open,
          attachmentAnchor: .point(UnitPoint(x: name == "Memory details" ? 0.18 : 0.5, y: 0.82)),
          arrowEdge: .bottom, content: content)
        .padding(.trailing, 10).padding(.top, 8)
    }
  }
}
struct StatusDetail: View {
  let rows: [(String, String)]
  // Keep the window size constant as the first power, link or disk sample arrives.
  var valueWidth: CGFloat = 138
  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
      ForEach(rows.indices, id: \.self) { i in
        GridRow {
          Text(localized(rows[i].0)).foregroundStyle(.white.opacity(0.76))
          Group {
            if rows[i].1.isEmpty || rows[i].1 == "—" {
              Text("—")
            } else {
              Button(rows[i].1) {
                let board = NSPasteboard.general
                board.clearContents()
                board.setString(rows[i].1, forType: .string)
              }.buttonStyle(.plain).help("Copy " + rows[i].0)
            }
          }
          .frame(width: valueWidth, height: 15, alignment: .leading)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
        }
      }
    }.font(.system(size: 11, weight: .semibold)).monospacedDigit().padding(12)
      .background(Color(rgb: 0x362f22).opacity(0.95).ignoresSafeArea())
  }
}

struct StorageReading {
  let capacity: Int64
  let immediate: Int64
  let available: Int64

  func projectedFree(reclaiming bytes: Int64) -> Int64? {
    guard capacity > 0, available >= 0, available <= capacity else { return nil }
    return available + min(capacity - available, max(0, bytes))
  }

  static func read(at location: URL = home) -> Self {
    // A persistent URL can retain resource values across several dashboard readings.
    let volume = URL(fileURLWithPath: location.path, isDirectory: true)
    let disk = try? fm.attributesOfFileSystem(forPath: volume.path)
    let capacity = (disk?[.systemSize] as? NSNumber)?.int64Value ?? 0
    let immediate = (disk?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    let values = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    let estimate = values?.volumeAvailableCapacityForImportantUsage ?? 0
    let available = DiskCollector.available(capacity: capacity, free: immediate, estimate: estimate)
    return Self(capacity: capacity, immediate: immediate, available: available)
  }
}

struct ChipPower {
  var cpu: Double?
  var gpu: Double?
  var dram: Double?
  var ane: Double?
  static func watts(_ current: Double, _ previous: Double, _ seconds: Double) -> Double? {
    guard previous >= 0, current >= previous, seconds > 0, seconds <= 15 else { return nil }
    let value = (current - previous) / seconds
    return value.isFinite ? value : nil
  }
  static func delta(_ current: ChipEnergy, _ previous: ChipEnergy, _ seconds: Double) -> Self {
    Self(
      cpu: watts(current.cpu, previous.cpu, seconds),
      gpu: watts(current.gpu, previous.gpu, seconds),
      dram: watts(current.dram, previous.dram, seconds),
      ane: watts(current.ane, previous.ane, seconds))
  }
  static func label(_ watts: Double) -> String {
    String(format: watts >= 10 ? "%.0fW" : "%.1fW", watts)
  }
}

struct ClockReadout {
  var efficiency = "", performance = "", gpu = ""
  static func frequency(_ now: ClockTotals, _ old: ClockTotals) -> String {
    guard old.ticks > 0, now.ticks > old.ticks else { return "" }
    let ghz = (now.weighted - old.weighted) / (now.ticks - old.ticks)
    guard (0.1...6).contains(ghz) else { return "" }
    return String(format: "%.2f GHz", ghz)
  }
  static func label(_ key: String, _ now: ClockTotals, _ old: ClockTotals) -> String {
    let reading = frequency(now, old)
    return reading.isEmpty ? "" : "\n" + key + " " + reading
  }
  var performanceValue = "", efficiencyValue = "", gpuValue = ""
  static func delta(_ now: ChipClocks, _ old: ChipClocks) -> Self {
    Self(
      efficiency: label("Efficiency cores", now.efficiency, old.efficiency),
      performance: label("Performance cores", now.performance, old.performance),
      gpu: label("GPU frequency", now.gpu, old.gpu),
      performanceValue: frequency(now.performance, old.performance),
      efficiencyValue: frequency(now.efficiency, old.efficiency),
      gpuValue: frequency(now.gpu, old.gpu))
  }
}
