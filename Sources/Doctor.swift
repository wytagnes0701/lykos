import SwiftUI

enum Operations {
  static let url = home.appendingPathComponent("Library/Logs/" + appWindowName + "/Operations.log")
  static func lines(_ file: URL = url) -> [String] {
    // Read prior history until the first new entry is recorded. Leave the old file intact.
    let source = file == url && !fm.fileExists(atPath: file.path)
      ? home.appendingPathComponent("Library/Logs/Burrow Next/Operations.log") : file
    guard let data = try? Data(contentsOf: source), data.count < 65536 else { return [] }
    return String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(20).map(String.init)
  }
  @MainActor static func record(_ summary: String, file: URL = url) {
    guard !DryRun.active else { return }
    #if TESTING
      guard file != url else { return }
    #endif
    do {
      try fm.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let line = Date().ISO8601Format() + "  " + summary
      let data = (lines(file).suffix(19) + [line]).joined(separator: "\n") + "\n"
      try Data(data.utf8).write(to: file, options: .atomic)
    } catch { NSLog("Lykos could not save the operations summary") }
  }
}

extension Sample {
  var penalties: [(String, Int)] {
    var items = [(String, Int)]()
    if cpu > 50 { items.append(("CPU load high", cpu > 85 ? 20 : 10)) }
    if pressure > 1 { items.append(("Memory pressure", pressure == 2 ? 10 : 20)) }
    if capacity > 0 && free < capacity / 5 {
      items.append(("Disk space low", Double(free) * 100 < Double(capacity) * 7 ? 20 : 10))
    }
    switch ProcessInfo.processInfo.thermalState {
    case .serious: items.append(("Thermal state", 5))
    case .critical: items.append(("Thermal state", 15))
    default: break
    }
    if uptimeSeconds > 7 * 86400 {
      items.append(("Long time since restart", uptimeSeconds > 14 * 86400 ? 6 : 3))
    }
    if let cycles = batteryCondition.cycles, cycles > 1000 {
      items.append(("High battery cycle count", 10))
    }
    if let capacity = batteryCondition.percent, capacity < 80 {
      items.append(("Reduced battery capacity", capacity < 60 ? 20 : 10))
    }
    if highDiskActivity { items.append(("High disk activity", 5)) }
    if driveFailing {
      let remaining = 100 - items.reduce(0) { $0 + $1.1 }
      items.insert(("Drive reports a failure", max(30, remaining - 44)), at: 0)
    }
    return items
  }
  var healthNote: String {
    guard let first = penalties.first else { return "All checks passed" }
    if first.0 == "Disk space low" {
      return localized("Only {value} of disk space left", String(format: "%.0f GB", Double(free) / 1e9))
    }
    return first.0
  }
  var score: Int { max(0, 100 - penalties.reduce(0) { $0 + $1.1 }) }
}
struct DoctorReport {
  struct Section {
    let title: String
    let rows: [(String, String)]
  }
  let issues: [(String, String)]
  let sections: [Section]
  var text: String {
    let blocks = [Section(title: "Detected issues", rows: issues)] + sections
    return blocks.map { block in
      ([block.title.uppercased()] + block.rows.map { $0.0 + "  " + $0.1 }).joined(separator: "\n")
    }.joined(separator: "\n\n")
  }
  static func sipSummary(_ value: String) -> String {
    let status = value.trimmingCharacters(in: .whitespacesAndNewlines)
    for label in ["enabled", "disabled"]
    where status.lowercased() == "system integrity protection status: " + label + "." {
      return label
    }
    return status.isEmpty ? "Unknown" : status
  }
  static func fans(_ sensors: SensorValues) -> String {
    let count = sensors.fanCount
    let rpm = sensors.rpm > 0 ? "\(Int(sensors.rpm.rounded())) RPM" : "—"
    guard count > 0 && count <= 16 else { return rpm }
    return "\(count) " + (count == 1 ? "fan" : "fans") + " detected · primary " + rpm
  }
  static func tunnels() -> String {
    var start: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&start) == 0, let start else { return "—" }
    defer { freeifaddrs(start) }
    var names = Set<String>()
    var current: UnsafeMutablePointer<ifaddrs>? = start
    while let entry = current?.pointee {
      let name = String(cString: entry.ifa_name)
      if name.hasPrefix("utun") && entry.ifa_flags & UInt32(IFF_UP) != 0
        && (entry.ifa_addr?.pointee.sa_family == UInt8(AF_INET)
          || entry.ifa_addr?.pointee.sa_family == UInt8(AF_INET6))
      {
        names.insert(name)
      }
      current = entry.ifa_next
    }
    return names.isEmpty ? "None" : names.sorted().joined(separator: ", ") + " (active)"
  }
  static func read(display: String) -> DoctorReport {
    let s = Sample.read()
    let info = ProcessInfo.processInfo
    let version = info.operatingSystemVersion
    let defaults = UserDefaults.standard
    let diskAccess = DiskAccess.probe()
    var issues = [(String, String)]()
    if diskAccess.suggestSettings {
      issues.append(
        ("Disk access could not be verified. Some items may be skipped.", "Go to System Settings"))
    }
    if s.pressure > 1 {
      issues.append(
        ("Memory pressure is elevated. Closing unused apps will help.", "Go to Status"))
    }
    if ResourceAlerts.lowDisk(free: s.free, capacity: s.capacity) {
      issues.append(("Free space is below 10% and 30 GB.", "Go to Clean"))
    }
    if info.thermalState == .critical || info.thermalState == .serious {
      issues.append(("The Mac is running hot.", "Go to Status"))
    }
    if issues.isEmpty { issues.append(("No issues detected.", "")) }
    var load = [Double](repeating: 0, count: 3)
    let loadCount = getloadavg(&load, 3)
    let loads =
      loadCount == 3 ? load.map { String(format: "%.2f", $0) }.joined(separator: ", ") : "—"
    func ratio(_ used: Int64, _ capacity: Int64) -> String {
      guard capacity > 0 else { return "—" }
      return "\(size(used)) / \(size(capacity)) (\(100*used/capacity)%)"
    }
    func degrees(_ value: Double) -> String { value > 0 ? "\(Int(value.rounded()))°C" : "—" }
    let gib = 1073741824.0
    let memory = String(
      format: "%.2f GB / %.0f GB (%d%%)", s.ram / gib, Double(info.physicalMemory) / gib,
      Int(100 * s.ram / Double(info.physicalMemory)))
    let macVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    #if arch(arm64)
      let arch = "arm64"
    #else
      let arch = "x86_64"
    #endif
    let env = Section(
      title: "Environment",
      rows: [
        ("macOS", macVersion + (version.majorVersion == 26 ? " (Tahoe)" : "")),
        ("Chip", s.chip.hasPrefix("M") && s.chip != "Mac" ? "Apple " + s.chip : s.chip),
        ("Model", s.model), ("Architecture", arch),
        ("Locale", Language.current),
        ("Bundle", Bundle.main.bundleIdentifier ?? "—"), ("Display", display),
      ])
    let state =
      ["nominal", "fair", "serious", "critical"].enumerated().first {
        $0.offset == info.thermalState.rawValue
      }?.element ?? "—"
    let factors = s.penalties.map { "\($0.0) -\($0.1)" }.joined(separator: " · ")
    let volumes =
      fm.mountedVolumeURLs(
        includingResourceValuesForKeys: [.volumeNameKey], options: .skipHiddenVolumes)?.compactMap {
        try? $0.resourceValues(forKeys: [.volumeNameKey]).volumeName
      }.joined(separator: ", ") ?? "—"
    var system: [(String, String)] = [
      ("CPU", s.cpu >= 0 ? String(format: "%.1f%%", s.cpu) : "—"),
      ("Load avg", loads + " (\(info.processorCount) cores)"),
      ("Memory", memory),
      ("Memory pressure", [1: "normal", 2: "warn", 4: "critical"][s.pressure] ?? "—"),
      ("Thermal state", state),
      ("Temperature sensors", "CPU " + degrees(s.sensors.cpu) + " · GPU " + degrees(s.sensors.gpu)),
      ("Fans", fans(s.sensors)),
      ("Disk /", ratio(s.capacity - s.free, s.capacity)),
      ("Uptime", "\(s.uptime/86400)d \(s.uptime/3600%24)h"), ("Health score", "\(s.score)/100"),
      ("Health factors", factors.isEmpty ? "None" : factors), ("Top processes", ""),
    ]
    for p in s.processes.sorted(by: { $0.cpu > $1.cpu }).prefix(5) {
      system.append((p.name, String(format: "%.1f%%", p.cpu)))
    }
    system += [("Volumes", volumes), ("Network tunnels", tunnels())]
    let sip = command("/usr/bin/csrutil", ["status"])
    let count = Operations.lines().count
    let logStatus =
      !fm.fileExists(atPath: Operations.url.path)
      ? "No operations yet" : fm.isReadableFile(atPath: Operations.url.path) ? "ok" : "Unavailable"
    let menuEnabled = defaults.object(forKey: "menuBar") as? Bool != false
    let menuMode = defaults.string(forKey: "menuContent") ?? "Icon"
    let app = Bundle.main.infoDictionary ?? [:]
    let appVersion = app["CFBundleShortVersionString"] as? String ?? "—"
    let build = app["CFBundleVersion"] as? String ?? "—"
    return DoctorReport(
      issues: issues,
      sections: [
        env, Section(title: "System", rows: system),
        Section(
          title: "Permissions",
          rows: [
            ("Full Disk Access", diskAccess == .readable ? "Protected file readable" : "Unverified"),
            ("Accessibility", AXIsProcessTrusted() ? "granted" : "not granted"),
          ]),
        Section(
          title: "Configuration",
          rows: [
            (
              "Delete mode",
              defaults.bool(forKey: "eraseCaches")
                ? "permanent for eligible caches" : "Move to Trash"
            ),
            ("Menu bar HUD", menuEnabled ? "on" : "off"),
            ("Menu bar content", menuMode),
            ("Apple lookup", defaults.bool(forKey: "appleLookup") ? "On" : "Off"),
          ]),
        Section(
          title: "Security",
          rows: [
            ("SIP", sip.0 ? sipSummary(sip.1) : "Unknown"),
            (
              "Architecture mode",
              Sample.number("sysctl.proc_translated") == 1 ? "translated" : "native " + arch
            ),
            ("Update feed", "Local build · manual updates"),
          ]),
        Section(
          title: "Lykos runtime",
          rows: [
            ("App version", "\(appVersion) (build \(build))"),
            ("Operations log", logStatus), ("Recent operations", "\(count) in last log window"),
          ]),
      ])
  }
}

// Only the scroll offset survives dismissal. Each opening still samples a new report.
private struct DoctorScroll: ViewModifier {
  let tools: ToolState

  @ViewBuilder func body(content: Content) -> some View {
    if #available(macOS 15, *) {
      content.modifier(DoctorPosition(tools: tools))
    } else {
      content
    }
  }
}

@available(macOS 15, *)
private struct DoctorPosition: ViewModifier {
  let tools: ToolState
  @State private var position: ScrollPosition

  init(tools: ToolState) {
    self.tools = tools
    _position = State(initialValue: ScrollPosition(y: tools.doctorOffset))
  }

  func body(content: Content) -> some View {
    content.scrollPosition($position)
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        min(max(0, geometry.contentOffset.y),
            max(0, geometry.contentSize.height - geometry.containerSize.height))
      } action: { _, y in
        tools.doctorOffset = y
      }
  }
}

struct DoctorPanel: View {
  @ObservedObject var tools: ToolState
  @State private var report: DoctorReport?
  @State private var refresh = 0
  @State private var copied = false
  var body: some View {
    VStack(spacing: 16) {
      HStack {
        Text(localized("Doctor")).font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
        Spacer()
        Button {
          tools.close()
        } label: {
          Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(
            width: 28, height: 28
          ).background(.white.opacity(0.09), in: Circle())
        }.accessibilityLabel(localized("Close"))
      }
      if let report {
        ScrollView {
          VStack(spacing: 12) {
            block("Detected issues") {
              ForEach(report.issues.indices, id: \.self) { i in
                let issue = report.issues[i]
                HStack(spacing: 32) {
                  Text(localized(issue.0)).fixedSize(horizontal: false, vertical: true).frame(
                    maxWidth: .infinity, alignment: .leading)
                  if !issue.1.isEmpty {
                    Button(localized(issue.1)) {
                      if issue.1 == "Go to System Settings" {
                        openDiskSettings()
                      } else {
                        tools.route = String(issue.1.dropFirst(6))
                      }
                    }.foregroundStyle(.mint).fixedSize()
                  }
                }
              }
            }
            ForEach(report.sections.indices, id: \.self) { i in
              let section = report.sections[i]
              block(section.title) {
                ForEach(section.rows.indices, id: \.self) { j in
                  let row = section.rows[j]
                  HStack(alignment: .top) {
                    Text(row.0).foregroundStyle(.white.opacity(0.76)).frame(
                      width: 140, alignment: .leading)
                    Text(row.1).font(.system(size: 12, weight: .medium, design: .monospaced))
                      .textSelection(.enabled)
                      .fixedSize(horizontal: false, vertical: true)
                  }
                }
              }
            }
          }
        }.modifier(DoctorScroll(tools: tools))
      } else {
        Spacer()
        ProgressView()
        Spacer()
      }
      HStack(spacing: 12) {
        Button {
          report = nil
          copied = false
          refresh += 1
        } label: {
          Image(systemName: "arrow.clockwise").frame(width: 28, height: 28).background(
            .white.opacity(0.09), in: Circle())
        }.accessibilityLabel(localized("Refresh")).disabled(report == nil)
        Button(localized("Show Operations Log in Finder")) {
          NSWorkspace.shared.activateFileViewerSelecting([Operations.url])
        }.disabled(!fm.fileExists(atPath: Operations.url.path))
        Spacer()
        Button(localized(copied ? "Copied" : "Copy Report")) {
          guard let report else { return }
          NSPasteboard.general.clearContents()
          copied = NSPasteboard.general.setString(report.text, forType: .string)
        }.padding(.horizontal, 17).frame(height: 28).background(.white.opacity(0.08), in: Capsule())
          .disabled(report == nil).help(
            localized("Includes process and volume names. Review before sharing."))
      }
    }.font(.system(size: 12, weight: .medium))
      .padding(.horizontal, 32).padding(.top, 32).padding(.bottom, 24)
      .frame(width: 600, height: 664)
      .background(ToolPanelFill()).shadow(radius: 30).offset(y: 2)
      .task(id: refresh) {
        let screen = NSScreen.main
        let display =
          "\(NSScreen.screens.count) connected · \(Int(screen?.frame.width ?? 0))×\(Int(screen?.frame.height ?? 0)) @ \(Int(screen?.backingScaleFactor ?? 1))x"
        let next = await Task.detached(priority: .utility) { DoctorReport.read(display: display) }
          .value
        if !Task.isCancelled { report = next }
      }
  }
  func block<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(localized(title).uppercased(with: Language.locale)).accessibilityAddTraits(.isHeader)
        .tracking(1).font(.system(size: 10, weight: .bold)).foregroundStyle(
        .secondary)
      content()
    }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(
      .white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
  }
}
