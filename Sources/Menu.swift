import Combine
import IOKit
import IOKit.ps
import SwiftUI

enum MenuClick {
  static func opensTools(right: Bool, swapped: Bool) -> Bool { right != swapped }
}

final class PassiveIcon<Content: View>: NSHostingView<Content> {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
enum MonitorLayout {
  static func accessoryLimit(hasBattery: Bool) -> Int { hasBattery ? 2 : 5 }
  static func height(accessories: Int, processes: Bool, tools: Bool, hasBattery: Bool) -> CGFloat {
    let count = min(accessoryLimit(hasBattery: hasBattery), max(0, accessories))
    // One card with shared vertical padding and a single gap to the next card.
    let group = count == 0 ? 0 : 16 + count * 28
    return 456 + CGFloat(group) + (processes ? 183 : 0) + (tools ? 100 : 0)
  }
  static func frame(anchor: CGRect, visible: CGRect, height: CGFloat) -> CGRect {
    let top = min(visible.maxY, anchor.minY) - 8
    let h = min(height, max(1, top - visible.minY - 6))
    let width = min(340, max(1, visible.width - 12))
    let left = max(visible.minX + 6, min(anchor.midX - width / 2, visible.maxX - width - 6))
    return CGRect(x: left.rounded(), y: top - h, width: width, height: h)
  }
}

private final class MonitorWindow: NSPanel {
  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { close() }
}

@MainActor final class MenuController: NSObject, NSWindowDelegate {
  static let shared = MenuController()
  private var item: NSStatusItem?
  private var panel: MonitorWindow?
  var preview: MenuPanel.Preview?
  weak var dashboard: DashboardCache?
  let panelReading = CurrentValueSubject<MenuFrame?, Never>(nil)
  func publishPanel(_ sample: Sample) {
    guard panel != nil else { return }
    panelReading.send(MenuFrame(sample))
  }
  private var outsideClick: Any?
  private var localClick: Any?
  private weak var tools: ToolState?
  @objc func stopAwake() { tools?.stopAwake() }
  func configure(_ tools: ToolState, enabled: Bool) {
    self.tools = tools
    if !enabled {
      preview = nil
      panelReading.send(nil)
      panel?.close()
      if let item { NSStatusBar.system.removeStatusItem(item) }
      item = nil
      return
    }
    if let item {
      updateLabel(item)
      return
    }
    let entry = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    entry.autosaveName = "BurrowDashboard"
    entry.isVisible = true
    item = entry
    guard let button = entry.button else { return }
    button.setAccessibilityLabel("Lykos")
    button.target = self
    button.action = #selector(click)
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    updateLabel(entry)
  }
  private weak var labelView: NSView?
  private var configuration: MetricLayout?
  private func updateLabel(_ entry: NSStatusItem) {
    guard let button = entry.button else { return }
    let raw = UserDefaults.standard.string(forKey: "menuContent") ?? "Icon"
    let mode = LiveMenuLabel.modes.contains(raw) ? raw : "Icon"
    let layout = MetricLayout(mode: mode)
    // Reopening the main window can call configure again. Keep the peak width and
    // running network interval when the effective display has not changed.
    if configuration == layout, labelView?.superview === button { return }
    panelReading.send(nil)
    configuration = layout
    labelView?.removeFromSuperview()
    entry.length = layout.width
    button.setAccessibilityLabel("Lykos")
    button.toolTip = nil
    button.imagePosition = .imageOnly
    button.imageScaling = .scaleNone
    let icon = PassiveIcon(rootView: LiveMenuLabel(layout: layout, draw: { [weak button] image in
      button?.image = image
    }) { [weak button, weak entry] label, width in
      if entry?.length != width { entry?.length = width }
      button?.setAccessibilityLabel(label)
      button?.toolTip = label
    }.allowsHitTesting(false))
    icon.sizingOptions = []
    icon.frame = button.bounds
    icon.autoresizingMask = [.width, .height]
    button.addSubview(icon)
    labelView = icon
  }
  @objc private func click() {
    let right =
      NSApp.currentEvent?.type == .rightMouseUp
      || NSApp.currentEvent?.modifierFlags.contains(.control) == true
    if MenuClick.opensTools(
      right: right, swapped: UserDefaults.standard.bool(forKey: "swapMenuClicks"))
    {
      showTools()
    } else {
      toggle()
    }
  }
  func toggle() {
    guard let button = item?.button, let tools else {
      Shortcut.shared.show?()
      return
    }
    if let panel {
      panel.close()
      return
    }
    guard let bar = button.window, let screen = bar.screen else { return }
    let anchor = bar.convertToScreen(button.convert(button.bounds, to: nil))
    let visible = screen.visibleFrame
    let frame = MonitorLayout.frame(anchor: anchor, visible: visible, height: 456)
    let window = MonitorWindow(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.hidesOnDeactivate = false
    window.level = .popUpMenu
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    window.delegate = self
    panel = window
    let content = MenuPanel(tools: tools) { [weak window] height in
      guard let window else { return }
      let target = MonitorLayout.frame(anchor: anchor, visible: visible, height: height)
      guard window.frame != target else { return }
      window.setFrame(target, display: false)
    }
    // Size before attaching SwiftUI. Avoid forcing a second display pass in layout.
    window.setFrame(MonitorLayout.frame(anchor: anchor, visible: visible,
      height: content.contentHeight), display: false)
    let host = NSHostingView(rootView: content.environment(\.locale, Language.locale))
    host.sizingOptions = []
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    outsideClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak window] _ in
      if window?.attachedSheet == nil { window?.close() }
    }
    localClick = NSEvent.addLocalMonitorForEvents(matching: clicks) {
      [weak window, weak bar] event in
      if let window, let target = event.window, target !== bar, target !== window,
        target.parent !== window, target.isMainWindow || target.canBecomeMain,
        window.attachedSheet == nil
      {
        window.close()
      }
      return event
    }
  }
  func windowWillClose(_ notification: Notification) {
    guard let closing = notification.object as? MonitorWindow, closing === panel else { return }
    if let outsideClick { NSEvent.removeMonitor(outsideClick) }
    if let localClick { NSEvent.removeMonitor(localClick) }
    outsideClick = nil
    localClick = nil
    panel = nil
    panelReading.send(nil)
  }
  func inspect(_ process: ProcessInspection) {
    tools?.inspection = process
    navigate("Status")
  }
  func showTools() {
    guard let item, let tools else { return }
    panel?.close()
    let menu = NSMenu()
    func add(
      _ name: String, _ symbol: String, _ action: Selector, tag: Int = 0, to target: NSMenu? = nil
    ) -> NSMenuItem {
      let entry = NSMenuItem(title: localized(name), action: action, keyEquivalent: "")
      entry.target = self
      entry.tag = tag
      if !symbol.isEmpty {
        entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      }
      (target ?? menu).addItem(entry)
      return entry
    }
    func utility(_ tool: Utility) {
      let entry = add(
        tool == .settings ? "Settings…" : tool.rawValue, tool.icon, #selector(run(_:)),
        tag: Utility.allCases.firstIndex(of: tool)!)
      if tool == .desktop && !tools.covers.isEmpty { entry.state = .on }
    }
    _ = add("Open Lykos", "macwindow", #selector(openWindow))
    utility(.settings)
    menu.addItem(.separator())
    let icons = [
      "sparkles", "square.grid.2x2", "wand.and.stars", "chart.pie",
      "gauge.with.dots.needle.50percent",
    ]
    for i in tabs.indices { _ = add(tabs[i], icons[i], #selector(openTab(_:)), tag: i) }
    menu.addItem(.separator())
    let modeParent: NSMenu
    if tools.awake != nil {
      modeParent = menu
      _ = add("Stop Keeping Awake", Utility.awake.icon, #selector(stopAwake))
    } else {
      let awake = add("Keep Screen On", Utility.awake.icon, #selector(openWindow))
      let options = NSMenu()
      awake.submenu = options
      for seconds in AwakeDuration.options {
        let option = NSMenuItem(title: AwakeDuration.label(seconds),
          action: #selector(startAwake(_:)), keyEquivalent: "")
        option.target = self
        option.tag = seconds
        options.addItem(option)
      }
      options.addItem(.separator())
      modeParent = options
    }
    let modes = NSMenu()
    add("Keep Screen On mode", "", #selector(openWindow), to: modeParent).submenu = modes
    for (i, mode) in AwakeMode.allCases.enumerated() {
      add(mode.rawValue, "", #selector(setAwakeMode(_:)), tag: i, to: modes).state =
        mode == AwakeMode.current ? .on : .off
    }
    utility(.screen)
    utility(.fan)
    _ = add("WiFi Low Latency", "wifi", #selector(openNetwork))
    utility(.desktop)
    add("Cut in Finder", "scissors", #selector(toggleFinder)).state =
      UserDefaults.standard.bool(forKey: "finderCut") ? .on : .off
    let displays = NSMenu()
    add("Displays", "display", #selector(openWindow)).submenu = displays
    for screen in NSScreen.screens {
      guard let id = screen.externalID else { continue }
      let entry = add(
        screen.localizedName, "display", #selector(toggleDisplay(_:)), tag: Int(id), to: displays)
      entry.toolTip = "Blank this display. Double-click to restore."
      if NSScreen.screens.count == 1 {
        entry.target = nil
        entry.action = nil
        entry.toolTip = "Keep one display visible."
      }
      let slider = NSSlider(value: DisplayTools.shared.relativeBrightness(id),
        minValue: 0.125, maxValue: 1, target: self, action: #selector(dimDisplay(_:)))
      slider.tag = Int(id)
      slider.frame = NSRect(x: 18, y: 4, width: 190, height: 22)
      slider.setAccessibilityLabel(screen.localizedName + " software brightness")
      slider.toolTip = "Software dimming. Move to the right to restore full brightness."
      let item = NSMenuItem()
      item.view = NSView(frame: NSRect(x: 0, y: 0, width: 226, height: 30))
      item.view?.addSubview(slider)
      displays.addItem(item)
    }
    if !displays.items.isEmpty { displays.addItem(.separator()) }
    add("External Display Keyboard Control", "", #selector(toggleMedia), to: displays).state =
      UserDefaults.standard.bool(forKey: "displayKeys") ? .on : .off
    menu.addItem(.separator())
    utility(.network)
    utility(.doctor)
    utility(.updates)
    utility(.about)
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "Quit Lykos", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    item.menu = menu
    item.button?.performClick(nil)
    item.menu = nil
  }
  @objc private func openWindow() { perform(Utility?.none) }
  @objc private func openTab(_ sender: NSMenuItem) { navigate(tabs[sender.tag]) }
  func navigate(_ name: String) {
    perform(Utility?.none)
    DispatchQueue.main.async { self.tools?.route = name }
  }
  @objc private func openNetwork() { perform(.network) }
  @objc private func startAwake(_ sender: NSMenuItem) { tools?.startAwake(seconds: sender.tag) }
  @objc private func setAwakeMode(_ sender: NSMenuItem) {
    tools?.setAwakeMode(AwakeMode.allCases[sender.tag])
  }
  @objc private func dimDisplay(_ sender: NSSlider) {
    guard let id = UInt32(exactly: sender.tag) else { return }
    DisplayTools.shared.dim(id, to: sender.doubleValue)
  }
  @objc private func toggleDisplay(_ sender: NSMenuItem) {
    DisplayTools.shared.toggle(only: UInt32(sender.tag))
  }
  @objc private func toggleMedia() {
    guard !DryRun.active else { return }
    let next = !UserDefaults.standard.bool(forKey: "displayKeys")
    UserDefaults.standard.set(next, forKey: "displayKeys")
    DisplayTools.shared.setMedia(next)
  }
  @objc private func toggleFinder() {
    guard !DryRun.active else { return }
    let next = !UserDefaults.standard.bool(forKey: "finderCut")
    UserDefaults.standard.set(next, forKey: "finderCut")
    FinderCut.shared.configure(next)
  }
  @objc private func run(_ sender: NSMenuItem) { perform(Utility.allCases[sender.tag]) }
  func openTraffic() {
    panel?.close()
    NetworkWindow.shared.show()
  }
  func perform(_ tool: Utility?) {
    panel?.close()
    if let tool, [Utility.awake, .desktop, .screen].contains(tool) {
      tools?.run(tool)
      return
    }
    Shortcut.shared.show?()
    if let tool { DispatchQueue.main.async { self.tools?.run(tool) } }
  }
}

enum InternalBattery {
  static let metrics = ["Battery level", "Battery time remaining", "Charging power"]

  static func read() -> [String: String]? { source().flatMap(readings) }

  static func lowForAwake() -> Bool { source().map(lowForAwake) ?? false }

  static func lowForAwake(_ info: [String: Any]) -> Bool {
    guard info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
      info[kIOPSIsPresentKey] as? Bool != false,
      info[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
      let capacity = info[kIOPSMaxCapacityKey] as? Int, capacity > 0,
      let current = info[kIOPSCurrentCapacityKey] as? Int, (0...capacity).contains(current)
    else { return false }
    return Double(current) * 100 < Double(capacity) * 15
  }

  private static func source() -> [String: Any]? {
    guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [Any]
    else { return nil }
    for source in sources {
      if let info = IOPSGetPowerSourceDescription(snapshot, source as CFTypeRef)?
        .takeUnretainedValue() as? [String: Any],
        info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
        info[kIOPSIsPresentKey] as? Bool != false
      {
        return info
      }
    }
    return nil
  }

  static func readings(_ source: [String: Any]) -> [String: String]? {
    guard source[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
      source[kIOPSIsPresentKey] as? Bool != false
    else { return nil }
    var values = [String: String]()
    if let capacity = source[kIOPSMaxCapacityKey] as? Int, capacity > 0,
      let current = source[kIOPSCurrentCapacityKey] as? Int, (0...capacity).contains(current)
    {
      values["Battery level"] = String(format: "%.0f%%", 100 * Double(current) / Double(capacity))
    }
    if source[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
      let minutes = source[kIOPSTimeToEmptyKey] as? Int, minutes > 0
    {
      values["Battery time remaining"] = String(format: "%d:%02d", minutes / 60, minutes % 60)
    }
    // Use power reaching the pack, not the adapter rating or total system draw.
    if source[kIOPSIsChargingKey] as? Bool == true,
      let voltage = source[kIOPSVoltageKey] as? Int, (1...50000).contains(voltage),
      let current = source[kIOPSCurrentKey] as? Int, (1...30000).contains(current)
    {
      values["Charging power"] = String(format: "%.1fW", Double(voltage * current) / 1e6)
    }
    return values
  }
}

struct MetricLayout: Equatable {
  static let options =
    [
      "CPU usage", "Memory usage", "Memory pressure", "Swap usage", "GPU usage", "Disk space used",
      "Chip temperature", "Power draw", "Fan speed", "Accessory battery",
    ] + (InternalBattery.read() == nil ? [] : InternalBattery.metrics) + ["Hidden"]
  // Registration defaults leave saved modes, hidden slots and opt-outs intact.
  static let launchDefaults: [String: Any] = [
    "menuContent": "Icon and data", "metric2": "GPU usage",
    "metric3": "Disk space used", "metricNetwork": true,
  ]
  static let defaults = ["CPU usage", "Memory usage", "Hidden", "Hidden"]
  let slots: [String]
  let stacked, network, icon: Bool
  init(mode: String, preferences: UserDefaults = .standard) {
    let data = ["Live data", "Icon and data"].contains(mode)
    slots =
      data
      ? Self.defaults.enumerated().compactMap { index, fallback in
        let value = preferences.string(forKey: "metric\(index)") ?? fallback
        return Self.options.dropLast().contains(value) ? value : nil
      } : []
    stacked = data && preferences.bool(forKey: "stackMetrics")
    network = mode == "Network only" || (data && preferences.bool(forKey: "metricNetwork"))
    icon = mode != "Live data" && mode != "Network only" || (slots.isEmpty && !network)
  }
  // Keep the widest percentage seen during this configuration. A busy CPU can
  // reach three digits, then drop back on the next sample without moving the bar.
  private var expanded = Set<String>()
  mutating func reserve(_ readings: [String: String]) {
    guard !stacked else { return }
    for name in slots where readings[name] == "100%" { expanded.insert(name) }
  }

  var groups: [Range<Int>] {
    let step = stacked ? 2 : 1
    return stride(from: 0, to: slots.count, by: step).map { $0..<min($0 + step, slots.count) }
  }
  func columnWidth(_ group: Range<Int>) -> CGFloat {
    let wide = group.contains { ["Memory pressure", "Swap usage", "Power draw", "Charging power"]
      .contains(slots[$0]) }
    if stacked { return wide ? 64 : 54 }
    if wide { return 44 }
    return expanded.contains(slots[group.lowerBound]) ? 40 : 33
  }
  var width: CGFloat {
    if slots.isEmpty && !network { return NSStatusItem.squareLength }
    // AppKit adds two points around the requested length on the 24-point bar.
    return 12 + (icon ? 24 : 0) + groups.map(columnWidth).reduce(0, +) + (network ? 50 : 0)
  }
}
struct MenuCPU {
  let percent: Double
  let sampled: Date
  func current(at now: Date) -> Double? {
    let age = now.timeIntervalSince(sampled)
    return (0...100).contains(percent) && age >= 0 && age < 2 ? percent : nil
  }
}

struct MenuFrame {
  let cpu: MenuCPU
  let temperature: Double
  let memory: Double
  init(_ sample: Sample) {
    cpu = MenuCPU(percent: sample.cpu, sampled: sample.time)
    temperature = max(sample.sensors.cpu, sample.sensors.gpu)
    memory = 100 * sample.ram / Double(ProcessInfo.processInfo.physicalMemory)
  }
  func apply(to values: inout [String: String], slots: [String], now: Date) {
    guard let percent = cpu.current(at: now) else { return }
    if slots.contains("CPU usage") { values["CPU usage"] = String(format: "%.0f%%", percent) }
    if slots.contains("Memory usage"), (0...100).contains(memory) {
      values["Memory usage"] = String(format: "%.0f%%", memory)
    }
    if slots.contains("Chip temperature"), temperature > 0 {
      values["Chip temperature"] = String(format: "%.0f°C", temperature)
    }
  }
}

enum MenuReadings {
  static func number(_ service: String, _ key: String, _ field: String) -> Double? {
    let device = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
    guard device != 0 else { return nil }
    defer { IOObjectRelease(device) }
    let data =
      IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? [String: Any]
    return (data?[field] as? NSNumber)?.doubleValue
  }
  static func read(_ slots: [String], cpu: Double? = nil) -> [String: String] {
    let names = Set(slots)
    var result =
      names.isDisjoint(with: InternalBattery.metrics) ? [:] : InternalBattery.read() ?? [:]
    let sensors =
      names.isDisjoint(with: ["Chip temperature", "Fan speed"]) ? SensorValues() : readSensors()
    func percent(_ value: Double?) -> String? {
      guard let value, (0...100).contains(value) else { return nil }
      return String(format: "%.0f%%", value)
    }
    for name in names {
      switch name {
      case "CPU usage": result[name] = percent(cpu ?? cpuUsage(MetricStream.label.rawValue))
      case "Memory usage":
        result[name] = percent(100 * memoryUsage() / Double(ProcessInfo.processInfo.physicalMemory))
      case "Memory pressure":
        result[name] =
          [1: "Normal", 2: "Warn", 4: "High"][Sample.number("kern.memorystatus_vm_pressure_level")]
      case "Swap usage":
        var swap = xsw_usage()
        var len = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &len, nil, 0) == 0 {
          result[name] = String(format: "%.1fG", Double(swap.xsu_used) / 1_073_741_824)
        }
      case "GPU usage":
        result[name] = percent(
          number("IOAccelerator", "PerformanceStatistics", "Device Utilization %"))
      case "Disk space used":
        let disk = StorageReading.read()
        if disk.capacity > 0 {
          result[name] = percent(100 * (1 - Double(disk.available) / Double(disk.capacity)))
        }
      case "Chip temperature":
        let t = max(sensors.cpu, sensors.gpu)
        if t > 0 { result[name] = String(format: "%.0f°C", t) }
      case "Power draw":
        if let mw = number("AppleSmartBattery", "PowerTelemetryData", "SystemLoad"),
          (0...500000).contains(mw)
        {
          result[name] = String(format: "%.1fW", mw / 1000)
        }
      case "Fan speed":
        if sensors.maxRPM > 0 || sensors.rpm > 0 {
          result[name] = String(format: "%.0f", sensors.rpm)
        }
      case "Accessory battery":
        if let low = ResourceAlerts.accessories().compactMap(\.percent).min() { result[name] = "\(low)%" }
      default: break
      }
    }
    return result
  }
}
struct LiveMenuLabel: View {
  @State private var layout: MetricLayout
  let describe: (String, CGFloat) -> Void
  @Environment(\.displayScale) private var scale
  let draw: (NSImage) -> Void
  init(layout: MetricLayout, draw: @escaping (NSImage) -> Void, describe: @escaping (String, CGFloat) -> Void) {
    _layout = State(initialValue: layout)
    self.draw = draw
    self.describe = describe
  }
  @State private var values = [String: String]()
  @State private var incoming = "—"
  @State private var outgoing = "—"
  static let modes = ["Icon", "Network only", "Live data", "Icon and data"]
  static func rate(_ current: UInt64, _ previous: UInt64, elapsed: Double) -> String {
    guard current >= previous, elapsed.isFinite, elapsed > 0, elapsed < 90 else { return "—" }
    let n = Double(current - previous) / elapsed
    if n >= 1e9 { return String(format: "%.1fG", n / 1e9) }
    if n >= 1e6 { return String(format: "%.1fM", n / 1e6) }
    return String(format: "%.0fK", n / 1000)
  }
  private func publish(_ next: [String: String]) {
    var display = next
    MenuController.shared.panelReading.value?.apply(to: &display, slots: layout.slots, now: Date())
    values = display
    var parts = layout.slots.map { localized($0) + " " + (display[$0] ?? localized("Unavailable")) }
    if layout.network {
      parts.append(MenuStrip.networkDescription(incoming: incoming, outgoing: outgoing))
    }
    layout.reserve(display)
    describe(parts.joined(separator: ", "), layout.width)
  }
  private struct Frame: Equatable {
    let layout: MetricLayout
    let values: [String: String]
    let incoming, outgoing: String
    let pose: MenuPose?
    let scale: CGFloat
  }

  var body: some View {
    MenuAnimation(statusItem: true, cpu: values["CPU usage"].flatMap { Double($0.dropLast()) },
      enabled: layout.icon) { pose in
      let frame = Frame(layout: layout, values: values, incoming: incoming, outgoing: outgoing,
        pose: layout.icon ? pose : nil, scale: scale)
      return Color.clear.overlay {
        if layout.network {
          MenuNetworkDots().frame(width: layout.width, height: 22, alignment: .trailing)
        }
      }.onChange(of: frame, initial: true) { _, next in
        let strip = MenuStrip(layout: next.layout, values: next.values, incoming: next.incoming,
          outgoing: next.outgoing, pose: next.pose)
        if let image = strip.template(scale: next.scale) { draw(image) }
      }
    }
      .onReceive(MenuController.shared.panelReading) { frame in
        if frame != nil && !layout.slots.isEmpty { publish(values) }
      }
      .task {
        let slots = layout.slots
        guard layout.network || !slots.isEmpty else { return }
        var previous = layout.network ? traffic() : Traffic()
        var last = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
          let next = slots.isEmpty ? [:] : await Task.detached(priority: .utility) {
            MenuReadings.read(slots)
          }.value
          guard !Task.isCancelled else { return }
          publish(next)
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          if layout.network {
            let next = traffic()
            let now = ProcessInfo.processInfo.systemUptime
            let same = previous.interfaces != 0 && previous.interfaces == next.interfaces
            incoming = same ? Self.rate(next.received, previous.received, elapsed: now - last) : "—"
            outgoing = same ? Self.rate(next.sent, previous.sent, elapsed: now - last) : "—"
            previous = next
            last = now
          }
        }
      }
  }
}
