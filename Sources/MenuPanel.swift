import SwiftUI

struct ScreenWiper: Shape {
  func path(in rect: CGRect) -> Path {
    var line = Path()
    line.addRoundedRect(in: CGRect(x: 0.6, y: 0.8, width: 10.8, height: 4.4), cornerSize: CGSize(width: 1, height: 1))
    line.move(to: CGPoint(x: 1, y: 3.1))
    line.addLine(to: CGPoint(x: 11, y: 3.1))
    line.move(to: CGPoint(x: 3, y: 5.3))
    line.addLine(to: CGPoint(x: 6, y: 7.2))
    line.addLine(to: CGPoint(x: 9, y: 5.3))
    line.move(to: CGPoint(x: 6, y: 7.2))
    line.addLine(to: CGPoint(x: 6, y: 11.2))
    return line.applying(CGAffineTransform(scaleX: rect.width / 12, y: rect.height / 12)
      .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
  }
}

enum MonitorText {
  static func processMemory(_ bytes: Int64) -> String {
    guard bytes >= 1 << 20, bytes < 1 << 30 else { return StatusReading.panelMemory(bytes) }
    return (Double(bytes) / 1_048_576).formatted(.number.precision(.fractionLength(0...1))
      .grouping(.never)) + " MB"
  }

  static func accessoryIcon(_ name: String) -> String {
    let lower = name.lowercased()
    if lower.contains("mouse") { return "computermouse" }
    if lower.contains("remote") { return "appletvremote.gen4" }
    if lower.contains("keyboard") { return "keyboard" }
    if lower.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
    if lower.contains("airpods") { return "airpods" }
    if lower.contains("buds") { return "earbuds" }
    if lower.contains("speaker") { return "hifispeaker" }
    if lower.contains("headphone") || lower.contains("headset") { return "headphones" }
    return "battery.75percent"
  }

  // The compact card shows capacity during quiet intervals and the busier
  // direction during transfers. Keep both directions available to VoiceOver.
  static func diskActivity(from old: DiskTraffic, to next: DiskTraffic, elapsed: TimeInterval)
    -> (visible: String, spoken: String)?
  {
    guard let rates = StatusReading.diskRates(from: old, to: next, elapsed: elapsed) else { return nil }
    let read = next.read - old.read
    let written = next.written - old.written
    guard Double(max(read, written)) / elapsed >= 5_000_000 else { return nil }
    let r = localized("Read {value}", rates.read)
    let w = localized("Write {value}", rates.written)
    return (read >= written ? r : w, r + " · " + w)
  }

  static func privacy(camera: Bool?, mic: Bool?) -> String {
    if camera == true && mic == true { return "Camera and mic in use" }
    if camera == true { return "Camera in use" }
    if mic == true { return "Mic in use" }
    return camera == nil || mic == nil ? "Unknown" : "Not in use"
  }

  static func uptime(_ seconds: Int) -> String {
    if Language.current == "en" { return "up " + StatusReading.uptime(seconds) }
    let formatter = DateComponentsFormatter()
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Language.locale
    formatter.calendar = calendar
    formatter.allowedUnits = [.day, .hour, .minute]
    formatter.maximumUnitCount = 2
    formatter.unitsStyle = .abbreviated
    return formatter.string(from: TimeInterval(seconds)) ?? StatusReading.uptime(seconds)
  }

  static func awake(until deadline: TimeInterval?, now: TimeInterval) -> String {
    guard let deadline else { return localized("On") }
    return localized("{value} min", String(max(0, Int(ceil((deadline - now) / 60)))))
  }
}

struct MenuPanel: View {
  @ObservedObject var tools: ToolState
  let resize: (CGFloat) -> Void
  // Cache display data only. Reopening never restores a hover, menu or action.
  struct Preview {
    let sample: Sample
    let devices: [BluetoothAccessory]
    let deviceTime: Date?
    let gpu, memory, downloads, uploads: [Double]
    let clocks: ClockReadout
    let watts: ChipPower
    let diskActivity: (visible: String, spoken: String)?
  }

  // Borrow recent display metrics only. Do not start a background sampler or
  // carry process actions, network configuration or accessory state across views.
  static func initialPreview(panel: Preview?, dashboard: DashboardCache.Snapshot?, now: Date) -> Preview? {
    let recent = panel.flatMap { DashboardCache.fresh($0.sample.time, now: now) ? $0 : nil }
    guard let dashboard, DashboardCache.fresh(dashboard.sample.time, now: now),
      dashboard.sample.time > (recent?.sample.time ?? .distantPast),
      dashboard.histories.count >= 3 else { return recent }
    var sample = dashboard.sample
    sample.copyProcesses(from: Sample())
    let kind = sample.link.kind
    sample.link = NetworkLink()
    sample.link.kind = kind
    return Preview(sample: sample, devices: recent?.devices ?? [], deviceTime: recent?.deviceTime,
      gpu: Array(dashboard.histories[1].suffix(32)), memory: Array(dashboard.histories[2].suffix(32)),
      downloads: Array(dashboard.downHistory.suffix(32)), uploads: Array(dashboard.upHistory.suffix(32)),
      clocks: dashboard.clocks, watts: dashboard.watts, diskActivity: nil)
  }

  @MainActor init(tools: ToolState, resize: @escaping (CGFloat) -> Void) {
    self.tools = tools
    self.resize = resize
    let now = Date()
    if let preview = Self.initialPreview(panel: MenuController.shared.preview,
      dashboard: MenuController.shared.dashboard?.last, now: now) {
      _s = State(initialValue: preview.sample)
      if let date = preview.deviceTime, (0..<2).contains(now.timeIntervalSince(date)) {
        _devices = State(initialValue: preview.devices)
        _deviceTime = State(initialValue: date)
      }
      _gpu = State(initialValue: preview.gpu)
      _memory = State(initialValue: preview.memory)
      _downloads = State(initialValue: preview.downloads)
      _uploads = State(initialValue: preview.uploads)
      _clocks = State(initialValue: preview.clocks)
      _watts = State(initialValue: preview.watts)
      _diskActivity = State(initialValue: preview.diskActivity)
      _ready = State(initialValue: (0..<2).contains(now.timeIntervalSince(preview.sample.time)))
    }
  }
  private let hasBattery = MetricLayout.options.contains("Battery level")
  var contentHeight: CGFloat {
    MonitorLayout.height(accessories: devices.count, processes: processes, tools: showTools, hasBattery: hasBattery)
  }
  @SessionSetting("showProcesses") var processes = true
  @SessionSetting("showTools") var showTools = true
  @SessionSetting("cleanedBytes") var cleanedBytes = 0
  @SessionSetting("uninstalledCount") var removed = 0
  @SessionSetting("optimizedCount") var optimized = 0
  @State private var s = Sample()
  @State private var ready = false
  @State private var cpuHistory = [Double]()
  @State private var clocks = ClockReadout()
  @State private var watts = ChipPower()
  @State private var gpu = [Double]()
  @State private var memory = [Double]()
  @State private var downloads = [Double]()
  @State private var diskActivity: (visible: String, spoken: String)?
  @State private var memoryHovered = false
  @State private var uploads = [Double]()
  @State private var deviceTime: Date?
  @State private var devices = [BluetoothAccessory]()
  @State private var camera: Bool?
  @State private var mic: Bool?
  @State private var sortCPU = false
  @State private var menuRow: Proc?
  @State private var pin: ProcessPin?
  @State private var request: ProcessQuitRequest?
  @State private var failure = false
  @State private var held: [Proc]?
  @ObservedObject private var fan = ControlSession.fan
  private let ram = Double(ProcessInfo.processInfo.physicalMemory)
  private var used: Double {
    s.capacity > 0 ? min(1, max(0, 1 - Double(s.free) / Double(s.capacity))) : 0
  }
  private var top: [Proc] {
    if let held { return Proc.refreshingMetrics(held, from: s.processes) }
    let rows = s.processes.filter { $0.id != Int(getpid()) }.sorted {
      sortCPU && $0.cpu != $1.cpu ? $0.cpu > $1.cpu : Proc.largestFirst($0, $1)
    }
    return Array(ProcessPin.ordered(rows, pins: pin.map { [$0] } ?? []).prefix(5))
  }
  private func badge(_ text: String) -> some View {
    Text(localized(text)).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
      .foregroundStyle(text == "High" ? Color(rgb: 0xffca80) : Color.white.opacity(0.72))
      .padding(.horizontal, 5).padding(.vertical, 1)
      .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
  }
  private var summary: some View {
    let os = ProcessInfo.processInfo.operatingSystemVersion
    return Button {
      MenuController.shared.perform(Utility?.none)
    } label: {
      VStack(alignment: .leading, spacing: 9) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Image(systemName: "sun.max.fill").font(.system(size: 19)).foregroundStyle(
            Color(rgb: s.score >= 85 ? 0x45cfa8 : 0xffca80))
          Text(String(s.score)).font(.system(size: 26, weight: .bold, design: .rounded))
            .accessibilityLabel(Text(localized("HEALTH") + " " + String(s.score)))
          Text(StatusReading.healthRating(s.score)).fontWeight(
            .semibold)
        }
        HStack(spacing: 4) {
          badge(s.chip)
          badge("macOS \(os.majorVersion).\(os.minorVersion)")
          badge(MonitorText.uptime(s.uptime))
        }.minimumScaleFactor(0.8)
      }.offset(y: 1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }.help("Open Lykos")
  }
  private func card<Chart: View>(
    _ title: String, _ icon: String, _ color: Color, _ tag: String, _ value: String, _ unit: String,
    _ detail: String, @ViewBuilder chart: () -> Chart
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 4) {
        if icon == "display" {
          HStack(spacing: 1) {
            ForEach(0..<2, id: \.self) { _ in
              Circle().stroke(lineWidth: 0.6).frame(width: 2.5, height: 2.5)
            }
          }.frame(width: 9, height: 6).overlay(
            RoundedRectangle(cornerRadius: 1).stroke(lineWidth: 0.7)
          )
          .foregroundStyle(color.opacity(0.8)).accessibilityHidden(true)
        } else {
          Image(systemName: icon).font(.system(size: 9)).foregroundStyle(color.opacity(0.8))
        }
        Text(localized(title)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
          .minimumScaleFactor(0.72)
          .layoutPriority(1)
        Spacer(minLength: 1)
        badge(tag).fixedSize()
      }.font(.system(size: 11, weight: .semibold))
      HStack(alignment: .firstTextBaseline, spacing: 2) {
        Text(value).font(.system(size: 18, weight: .bold, design: .rounded))
        Text(unit).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
      }.monospacedDigit().lineLimit(1)
      chart().frame(height: 18).offset(y: icon == "cylinder" ? 3 : 1)
      Spacer(minLength: 0)
      HStack(spacing: 2) {
        if title == "Network" {
          ViewThatFits(in: .horizontal) {
            Text(localized("Upload {value}", detail)).fixedSize()
            Text(detail).lineLimit(1).minimumScaleFactor(0.74)
          }.accessibilityLabel(localized("Upload {value}", detail))
        } else {
          Text(detail).lineLimit(1).minimumScaleFactor(0.74).layoutPriority(1)
        }
        Spacer(minLength: 0)
        if title == "Network" { SessionControls(session: .wifi, wifi: true).fixedSize() }
      }.font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.79))
    }.padding(.vertical, 8).padding(.horizontal, 10).frame(width: 156, height: 110).monitorCard()
  }
  private func temp(_ n: Double) -> String { n > 0 ? String(format: "%.0f°C", n) : "—" }
  private func number(_ n: Double) -> String { String(format: "%.0f", n) }
  private var metrics: some View {
    let down = StatusReading.rate(Int64(downloads.last ?? 0)).split(separator: " ")
    let usage = s.cpu
    let cpuText =
      localized(StatusReading.loadLabel(cpuHistory, current: usage)) + " · "
      + (watts.cpu.map(ChipPower.label) ?? localized("{value} cores", String(s.cores.count)))
    let gpuText =
      localized(StatusReading.loadLabel(gpu, current: s.gpu ?? -1)) + " · "
      + (watts.gpu.map(ChipPower.label) ?? localized("{value} cores", String(s.gpuCores)))
    let memoryText = StatusReading.panelMemory(Int64(s.ram)) + " / \(Int(ram/1_073_741_824)) GB"
    let swapText = localized("Swap used") + " " + StatusReading.panelMemory(s.swap)
    let spaceText = s.capacity > 0
      ? localized("{value} used", number(Double(max(0, s.capacity - max(0, s.free))) / 1e9) + " GB")
        + " · " + number(100 * used) + "%" : localized("Unavailable")
    return Grid(horizontalSpacing: 8, verticalSpacing: 8) {
      GridRow {
        card("CPU", "cpu", .mint, temp(s.sensors.cpu), number(usage), "%", cpuText) {
          HStack(alignment: .bottom, spacing: 2) {
            ForEach(s.cores.indices, id: \.self) { i in
              RoundedRectangle(cornerRadius: 1).fill(
                (i < Sample.efficiencyCores ? Color(rgb: 0x498dcc) : Color(rgb: 0x42ba92)).gradient
              )
              .frame(height: max(1, 18 * s.cores[i] / 100))
            }
          }.frame(height: 18, alignment: .bottom)
        }.accessibilityElement(children: .combine)
          .accessibilityLabel(Text(["CPU", number(usage) + " %", temp(s.sensors.cpu), cpuText,
            localized("Load average {value}", String(format: "%.1f", s.load))].joined(separator: ", ")))
          .help(
          cpuText + " · " + localized("Load average {value}", String(format: "%.1f", s.load))
            + clocks.efficiency
            + clocks.performance)
        card(
          "GPU", "display", Color(rgb: 0xe0a366), temp(s.sensors.gpu), s.gpu.map(number) ?? "—",
          "%", gpuText
        ) {
          StatusLine(values: gpu, tint: Color(rgb: 0xe0a366))
        }.accessibilityElement(children: .combine)
          .accessibilityLabel(Text(["GPU", (s.gpu.map(number) ?? "—") + " %", temp(s.sensors.gpu),
            gpuText].joined(separator: ", "))).help(gpuText + clocks.gpu)
      }
      GridRow {
        card(
          "RAM", "memorychip", .yellow, s.pressure > 1 ? "High" : "Normal",
          number(100 * s.ram / ram), "%",
          memoryHovered ? swapText : memoryText
        ) {
          StatusLine(values: memory, tint: Color(rgb: 0xeac682))
        }.onHover { memoryHovered = $0 }
          .accessibilityElement(children: .combine)
          .accessibilityLabel(localized("RAM") + ", " + number(100 * s.ram / ram) + "%, "
            + localized(s.pressure > 1 ? "High" : "Normal"))
          .accessibilityValue(memoryText + ", " + swapText)
          .help(StatusReading.memoryHelp(s, dram: watts.dram))
        card(
          "Free space", "cylinder", .blue, number(Double(s.capacity) / 1e9) + " GB",
          number(Double(s.free) / 1e9), "GB",
          diskActivity?.visible ?? spaceText
        ) {
          GeometryReader { g in
            Capsule().fill(.white.opacity(0.1)).overlay(alignment: .leading) {
              Capsule().fill(
                LinearGradient(
                  colors: [Color(rgb: 0x466287), Color(rgb: 0x578bce)], startPoint: .leading,
                  endPoint: .trailing)
              ).frame(width: g.size.width * used)
            }.frame(height: 8).frame(maxHeight: .infinity)
          }
        }.accessibilityElement(children: .combine)
          .accessibilityLabel(localized("Free space") + " " + number(Double(s.free) / 1e9) + " GB, "
            + number(Double(s.capacity) / 1e9) + " GB")
          .accessibilityValue(diskActivity?.spoken ?? spaceText).help(
          "Available space includes space macOS can free up when needed.")
      }
      GridRow {
        card(
          "Network", "globe", .blue, s.link.kind, down.first.map(String.init) ?? "0",
          down.dropFirst().joined(separator: " "),
          StatusReading.rate(Int64(uploads.last ?? 0))
        ) {
          Button {
            MenuController.shared.openTraffic()
          } label: {
            ZStack {
              StatusLine(values: StatusReading.normalized(downloads, against: uploads), tint: .blue)
              StatusLine(values: StatusReading.normalized(uploads, against: downloads), tint: .mint)
            }.contentShape(Rectangle())
          }.accessibilityLabel("Network by App").help("Network by App")
            .accessibilityValue(
              localized("Download {value}", down.joined(separator: " ")) + ", "
                + localized("Upload {value}", StatusReading.rate(Int64(uploads.last ?? 0))))
        }
        VStack(alignment: .leading, spacing: 7) {
          HStack(spacing: 4) {
            Image(systemName: "fanblades").font(.system(size: 9)).foregroundStyle(
              Color(rgb: 0xcfab76))
            Text(localized("Fan")).lineLimit(1).minimumScaleFactor(0.72).foregroundStyle(.white.opacity(0.72))
            Spacer(minLength: 1)
            if s.sensors.maxRPM > 0 {
              let percentage = number(100 * s.sensors.rpm / s.sensors.maxRPM) + "%"
              let description = localized("Speed {value}", percentage)
              ViewThatFits(in: .horizontal) {
                badge(description).fixedSize()
                badge(percentage).fixedSize()
              }.accessibilityLabel(Text(description)).help(description)
            } else {
              badge("Auto")
            }
          }.font(.system(size: 11, weight: .semibold))
          HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(s.sensors.rpm > 0 ? Int(s.sensors.rpm).formatted() : "—").font(
              .system(size: 19, weight: .bold))
            Text("RPM").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
          }
          Text(localized(fan.status.isEmpty ? "Managed by macOS" : fan.status))
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.72))
            .lineLimit(1).minimumScaleFactor(0.75)
          SessionControls(session: fan, wifi: false, compact: true)
        }.padding(.horizontal, 10).frame(width: 156, height: 110).monitorCard()
          .accessibilityElement(children: .contain).accessibilityLabel(Text(localized("Fan")))
      }
    }
  }
  private var processList: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Text("Top Processes").lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(
          .white.opacity(0.72))
        Spacer()
        Button("Memory") {
          held = nil
          sortCPU = false
        }.opacity(sortCPU ? 0.6 : 1).accessibilityLabel(
          "Sort by Memory")
        Button("% CPU") {
          held = nil
          sortCPU = true
        }.frame(width: 56, alignment: .trailing).opacity(
          sortCPU ? 1 : 0.6
        ).accessibilityLabel("Sort by % CPU").help("100% is one fully busy core")
        Color.clear.frame(width: 19, height: 1)
      }.font(.system(size: 11, weight: .semibold)).frame(height: 27)
      ForEach(top) { p in
        HStack(spacing: 6) {
          Button {
            MenuController.shared.inspect(ProcessInspection(group: p, snapshot: s.members))
          } label: {
            HStack(spacing: 6) {
              Text(p.name).foregroundStyle(.white.opacity(0.82)).lineLimit(1).truncationMode(.tail)
              Spacer(minLength: 0)
              Text(MonitorText.processMemory(p.rss)).font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
              Text(String(format: "%.1f", p.cpu)).font(.system(size: 10.5, weight: .semibold))
                .frame(width: 56, alignment: .trailing)
                .foregroundStyle(p.cpu >= 40 ? Color.orange : Color.white.opacity(0.72))
            }.contentShape(Rectangle())
          }.accessibilityLabel(Text(p.name)).accessibilityValue(
            "PID \(String(p.displayPID)), CPU \(String(format: "%.1f", p.cpu)), \(localized("Memory")) \(MonitorText.processMemory(p.rss))"
          ).help("Why is this running?")
          Button {
            menuRow = p
          } label: {
            Image(systemName: pin == ProcessPin(p) ? "pin.fill" : "ellipsis").frame(
              width: 20, height: 24)
              .contentShape(Rectangle()).padding(.leading, -5)
          }.accessibilityLabel("Process actions")
            .popover(
              isPresented: Binding(get: { menuRow?.id == p.id }, set: { if !$0 { menuRow = nil } })
            ) {
              if let row = menuRow {
                ProcessActions(
                  row: row, pinned: pin == ProcessPin(row),
                  pin: { pin = pin == ProcessPin(row) ? nil : ProcessPin(row) },
                  inspect: {
                    MenuController.shared.inspect(
                      ProcessInspection(group: row, snapshot: s.members))
                  },
                  confirm: { request = $0 })
              }
            }
        }.font(.system(size: 11.5, weight: .medium)).monospacedDigit().frame(height: 27)
      }
    }.padding(.horizontal, 10).padding(.top, 5).frame(height: 175, alignment: .top).monitorCard()
      .onHover { inside in held = inside && !top.isEmpty ? top : nil }
  }
  private func total(_ value: String, _ title: String) -> some View {
    Button {
      MenuController.shared.navigate(title == "Optimized" ? "Optimize" : title)
    } label: {
      VStack(spacing: 3) {
        Text(value).font(.system(size: 16, weight: .bold)).foregroundStyle(.white.opacity(0.81))
        Text(localized(title)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          .minimumScaleFactor(0.75)
      }.contentShape(Rectangle())
    }.accessibilityLabel(Text(localized(title))).accessibilityValue(Text(value))
  }
  private var shortcuts: some View {
    VStack(spacing: 12) {
      HStack(spacing: 8) {
        Image(systemName: "camera").foregroundStyle(camera == true ? Color.green : Color.secondary)
        Image(systemName: "mic").foregroundStyle(mic == true ? Color.orange : Color.secondary)
        let activity = localized(MonitorText.privacy(camera: camera, mic: mic))
        Text(activity).lineLimit(2).minimumScaleFactor(0.75).help(activity)
        Spacer(minLength: 0)
        let active = tools.awake != nil
        let duration = MonitorText.awake(
          until: tools.awakeUntil, now: ProcessInfo.processInfo.systemUptime)
        Button {
          tools.run(.awake)
        } label: {
          Label(active ? duration : localized("Awake"), systemImage: "cup.and.saucer")
            .fixedSize()
        }.accessibilityLabel(Text(localized(active ? "Turn Off" : "Keep Screen On")))
          .accessibilityValue(active ? duration : "")
          .help(
            active
              ? (tools.awakeUntil == nil
                ? localized("Turn Off") : localized("{value} remaining", duration))
              : localized("Keep Screen On")
          )
          .contextMenu {
            if active {
              Button("Turn Off") { if tools.awake != nil { tools.run(.awake) } }
            } else {
              ForEach(AwakeDuration.options, id: \.self) { seconds in
                Button(AwakeDuration.label(seconds)) { tools.startAwake(seconds: seconds) }
              }
            }
          }
        MonitorEject()
        Button {
          MenuController.shared.perform(.screen)
        } label: {
          Label {
            Text(localized("Screen"))
          } icon: {
            ScreenWiper().stroke(style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
              .frame(width: 12, height: 12)
          }.fixedSize().padding(.leading, 6)
        }.help("Blacks out the screen and locks the keyboard so you can clean it")
      }.font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.73)).padding(.trailing, 5)
      Divider().opacity(0.25)
      HStack {
        total(cleanSize(Int64(cleanedBytes)), "Cleaned")
        Spacer()
        total(String(removed), "Uninstalled")
        Spacer()
        total(String(optimized), "Optimized")
      }.padding(.horizontal, 6)
    }.padding(.horizontal, 10).frame(height: 92).monitorCard()
  }
  private func accessoryRow(_ device: BluetoothAccessory) -> some View {
    let icon = MonitorText.accessoryIcon(device.name + " " + device.type)
    let status = device.percent.map { "\($0)%" } ?? localized("Connected")
    return HStack(spacing: 8) {
      Image(systemName: icon).font(.system(size: 14)).frame(width: 18)
      Text(device.name).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
      Spacer()
      if let percent = device.percent {
        Circle().stroke(.white.opacity(0.14), lineWidth: 2).overlay {
          Circle().trim(from: 0, to: Double(percent) / 100)
            .stroke(percent < 20 ? Color.orange : Color(rgb: 0x43b595), lineWidth: 2)
            .rotationEffect(.degrees(-90))
        }.frame(width: 20, height: 20).overlay {
          Image(systemName: icon).font(.system(size: 8))
        }
      }
      Text(status).fixedSize()
    }.font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
      .padding(.horizontal, 10).frame(height: 28)
      .accessibilityElement(children: .ignore)
      // SwiftUI drops AXValue from a passive group. Keep both in its spoken label.
      .accessibilityLabel(Text(device.name + " " + status))
  }
  private var content: some View {
    VStack(spacing: 8) {
      summary.frame(height: 59)
      metrics.frame(height: 346)
      if !devices.isEmpty {
        VStack(spacing: 0) {
          ForEach(devices.prefix(MonitorLayout.accessoryLimit(hasBattery: hasBattery))) { device in
            accessoryRow(device)
          }
        }.padding(.vertical, 4).monitorCard()
      }
      if processes { processList }
      if showTools { shortcuts }
      Button {
        MenuController.shared.perform(Utility?.none)
      } label: {
        Label("Open Lykos", systemImage: "checkmark.seal.fill")
      }.font(.system(size: 13, weight: .semibold)).foregroundStyle(.mint).frame(height: 15)
    }.padding(10).frame(width: 340)
  }
  var body: some View {
    GeometryReader { proxy in
      let scale = min(1, proxy.size.width / 340)
      if !ready {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if scale < 1 {
        ScrollView {
          content.scaleEffect(scale, anchor: .topLeading)
            .frame(width: proxy.size.width, height: contentHeight * scale, alignment: .topLeading)
        }.scrollIndicators(.hidden)
      } else if proxy.size.height < contentHeight {
        ScrollView { content }.scrollIndicators(.hidden)
      } else {
        content
      }
    }.buttonStyle(.plain).preferredColorScheme(.dark)
      .background(
        LinearGradient(
          colors: [Color(rgb: 0x403213), Color(rgb: 0x16151c)], startPoint: .top,
          endPoint: .bottom)
      )
      .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      .focusEffectDisabled()
      .onChange(of: contentHeight, initial: true) { _, height in resize(height) }
      .alert(item: $request) { action in
        Alert(
          title: Text(action.prompt.title),
          message: Text(action.explanation),
          primaryButton: .destructive(Text(action.prompt.action)) {
            guard let app = action.target else {
              failure = true
              return
            }
            if DryRun.preview("Quit app", app.localizedName ?? "Application") { return }
            failure = !(action.forced ? app.forceTerminate() : app.terminate())
          }, secondaryButton: .cancel(Text(localized("Cancel"))))
      }.alert("Could not quit this app. Check Activity Monitor.", isPresented: $failure) {
        Button("OK") {}
      }
      .task { await refresh() }
      .task(id: processes) {
        guard processes else { return }
        while !Task.isCancelled {
          let rows = await ProcessFeed.shared.read()
          guard !Task.isCancelled else { return }
          s.copyProcesses(from: rows)
          if ready { savePreview() }
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
      }
      .task {
        while !Task.isCancelled {
          let result = await Task.detached(priority: .utility) {
            (ResourceAlerts.accessories(), InputActivity.camera(), InputActivity.microphone())
          }.value
          guard !Task.isCancelled else { return }
          (devices, camera, mic) = result
          deviceTime = Date()
          if ready { savePreview() }
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
      }
  }
  @MainActor private func savePreview() {
    MenuController.shared.preview = Preview(sample: s, devices: devices, deviceTime: deviceTime, gpu: gpu, memory: memory,
      downloads: downloads, uploads: uploads, clocks: clocks, watts: watts, diskActivity: diskActivity)
  }
  @MainActor private func refresh() async {
    var gpuInterval = [Double?]()
    while !Task.isCancelled {
      let time = s.time
      let gpuPoints = gpuInterval
      var next = await HardwareFeed.shared.read()
      guard !Task.isCancelled else { return }
      async let points = GPUReading.interval()
      // A quick reopen can return the exact snapshot already on screen.
      // Keep the preview's rates and history until a new interval exists.
      if ready && next.time == time {
        MenuController.shared.publishPanel(s)
        gpuInterval = await points
        continue
      }
      next.gpu = GPUReading.mean(gpuPoints + [next.gpu])
      let model = next.chip
      async let chip = ChipFeed.shared.read(chip: model)
      // No energy delta exists on a cold start. Show the core count while the
      // first interval warms up. Publish subsequent readings as complete frames.
      if ready {
        let reading = await chip
        guard !Task.isCancelled else { return }
        (watts, clocks) = reading
      }
      next.copyProcesses(from: s)
      let rate = Transfer.physical(from: s.transfer, to: next.transfer,
        elapsed: next.time.timeIntervalSince(time))
      downloads = Array((downloads + [rate?.down ?? 0]).suffix(32))
      uploads = Array((uploads + [rate?.up ?? 0]).suffix(32))
      gpu = Array((gpu + [next.gpu ?? 0]).suffix(32))
      memory = Array((memory + [100 * next.ram / ram]).suffix(32))
      diskActivity = MonitorText.diskActivity(
        from: s.diskIO, to: next.diskIO, elapsed: next.diskTime - s.diskTime)
      cpuHistory = Array((cpuHistory + [next.cpu]).suffix(6))
      s = next
      ready = true
      savePreview()
      MenuController.shared.publishPanel(next)
      _ = await chip
      gpuInterval = await points
    }
  }
}

extension View {
  fileprivate func monitorCard() -> some View {
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    return background(.white.opacity(0.044), in: shape)
      .overlay(shape.strokeBorder(.white.opacity(0.052), lineWidth: 0.5).allowsHitTesting(false))
  }
}
