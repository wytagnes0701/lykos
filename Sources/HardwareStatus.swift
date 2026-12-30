import IOKit
import IOKit.ps
import SwiftUI

enum BatteryCapability: Equatable {
  case unknown, absent, optimizedCharging, systemLimit
  static func detect(installed: Bool?, appleSilicon: Bool, version: OperatingSystemVersion) -> Self
  {
    guard let installed else { return .unknown }
    guard installed else { return .absent }
    let hasLimit =
      version.majorVersion > 26 || (version.majorVersion == 26 && version.minorVersion >= 4)
    return appleSilicon && hasLimit ? .systemLimit : .optimizedCharging
  }
  var settings: URL? {
    guard self == .systemLimit || self == .optimizedCharging else { return nil }
    return URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")
  }
  var details: String? {
    switch self {
    case .systemLimit:
      return
        "In Battery settings, open Charging and set Charge Limit to 80%. For a temporary override, choose Charge to Full Now in the battery menu. macOS manages the limit."
    case .optimizedCharging:
      return
        "This Mac does not support a fixed macOS charge limit. Check Battery settings for Optimized Battery Charging."
    default: return nil
    }
  }
}

struct HardwareStatus: View {
  @ObservedObject private var simulation = DryRun.shared
  @Environment(\.dismiss) private var dismiss
  @State private var report: Report?
  @State private var settingsError = false
  struct Report {
    let fans: Int
    let automatic: Bool?
    let battery: Bool?
    var health: BatteryHealth?
    var batteryID: UInt64?
    var capability: BatteryCapability {
      #if arch(arm64)
        let appleSilicon = true
      #else
        let appleSilicon = false
      #endif
      return .detect(
        installed: battery, appleSilicon: appleSilicon,
        version: ProcessInfo.processInfo.operatingSystemVersion)
    }
    var charging: String {
      guard let battery else { return "Battery status unavailable" }
      return battery ? "Internal battery detected" : "No internal battery detected"
    }
    var control: String {
      guard fans == 1 else { return fans == 0 ? "No fan detected" : "Multiple fans unsupported" }
      guard let automatic else { return "Signed Stats utility unavailable or incompatible" }
      return automatic ? "Automatic · Ready" : "Manual control in use"
    }
    static func read() -> Self {
      let count = Int(readSensors().fanCount)
      let service = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
      let installed: Bool?
      var health: BatteryHealth?
      var batteryID: UInt64?
      if service == 0 {
        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [Any]
        {
          installed = sources.isEmpty ? false : InternalBattery.read() != nil ? true : nil
        } else {
          installed = nil
        }
      } else {
        installed =
          IORegistryEntryCreateCFProperty(service, "BatteryInstalled" as CFString, nil, 0)?
          .takeRetainedValue() as? Bool
        if installed == true {
          var registryID: UInt64 = 0
          if IORegistryEntryGetRegistryEntryID(service, &registryID) == KERN_SUCCESS, registryID != 0 {
            batteryID = registryID
          }
          func metric(_ key: String) -> Int? {
            IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() as? Int
          }
          health = BatteryHealth(cycles: metric("CycleCount"), rawMaximum: metric("AppleRawMaxCapacity"),
            design: metric("DesignCapacity"))
        }
        IOObjectRelease(service)
      }
      return Self(
        fans: count, automatic: count == 1 ? SessionMode.cool.restored() : nil,
        battery: installed, health: health, batteryID: batteryID)
    }
  }
  @State private var telemetry: FanTelemetry?
  @State private var epoch = DisplayEpoch()
  @State private var layout: DisplayReview?
  @State private var tab = "Helper"
  @ObservedObject private var fanSession = ControlSession.fan
  @State private var registration = FanClient.Registration.unsupported
  @State private var charge: ChargeReading?
  @State private var batt: DeviceTool?
  @State private var display: DeviceTool?
  @State private var monitorNames: [MonitorID: String] = [:]
  @State private var monitors: [MonitorID] = []
  @State private var eligibleForOff = Set<MonitorID>()
  @State private var powers: [MonitorID: MonitorPower.State] = [:]
  @State private var message = ""
  @State private var busy = false
  @State private var confirmation = false
  @State private var title = ""
  @State private var warning = ""
  @State private var action: (() -> Void)?
  private func confirm(_ name: String, _ details: String, _ perform: @escaping () -> Void) {
    if DryRun.preview("Hardware · " + name, details) { return }
    title = name
    warning = details
    action = perform
    confirmation = true
  }
  private func invalidateDevices() {
    epoch.invalidate()
    layout = nil
    powers = [:]
    monitors = []
    charge = nil
    action = nil
    confirmation = false
    if !busy { refresh() }
  }
  private func refresh() {
    busy = true
    message = ""
    powers = [:]
    layout = nil
    charge = nil
    let generation = epoch.current
    Task {
      let result = await Task.detached(priority: .utility) {
        (
          Report.read(), FanClient.live.state(), DeviceTool.batt, DeviceTool.display,
          (try? MonitorPower.inventory()) ?? []
        )
      }.value
      report = result.0
      registration = result.1
      batt = result.2
      display = result.3
      guard generation == epoch.current else {
        monitors = []
        busy = false
        message = localized("Display changed or reading expired. Read power again.")
        return
      }
      monitors = result.4.compactMap { device in
        guard let id = device.identity, !device.mirrored,
          (try? MonitorPower.resolve(id, in: result.4)) != nil
        else { return nil }
        return id
      }
      monitorNames = [:]
      for screen in NSScreen.screens {
        if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
          let id = MonitorID.identify(number.uint32Value), monitors.contains(id) {
          monitorNames[id] = screen.localizedName
        }
      }
      eligibleForOff = Set(monitors.filter { MonitorPower.canPowerOff($0, in: result.4) })
      busy = false
    }
  }
  private func perform(_ operation: @escaping () async throws -> String) {
    busy = true
    message = ""
    Task {
      let token = ActiveOperations.begin()
      defer { ActiveOperations.finish(token) }
      do { message = try await operation() } catch { message = error.localizedDescription }
      busy = false
    }
  }
  private func service(_ operation: FanClient.Action) {
    perform {
      defer { registration = FanClient.live.state() }
      if operation == .boost && fanSession.requiresCheckAtQuit {
        throw DeviceFailure("End the previous fan session and verify automatic control first.")
      }
      if operation == .boost {
        guard await Task.detached(operation: { FanTelemetry.read() }).value != nil else {
          throw DeviceFailure(localized("Fan reading unavailable"))
        }
        fanSession.begin(.maxFan)
        return ""
      }
      if fanSession.mode != nil && [.restore, .repair, .remove].contains(operation) {
        fanSession.stop()
      }
      let result = try await FanClient.live.perform(operation)
      report = await Task.detached { Report.read() }.value
      return result
    }
  }
  private func battery(_ tool: DeviceTool, _ request: ChargeReading.Request? = nil, cap: Int = 80) {
    let identity = report?.batteryID
    let prior = charge
    charge = nil
    perform {
      let next = try await Task.detached {
        let current = Report.read()
        guard DeviceTool.batt == tool, current.battery == true,
          request == nil || (identity != nil && identity == current.batteryID) else {
          throw DeviceFailure("Battery or Batt unavailable. Refresh first.")
        }
        if let request {
          guard let prior else { throw DeviceFailure("Read the policy first.") }
          return try ChargeReading.apply(request, expected: prior, cap: cap, run: { args in
            guard DeviceTool.batt == tool else { throw DeviceFailure(localized("Unavailable")) }
            if args.first != "status", Report.read().batteryID != identity {
              throw DeviceFailure(localized("Unavailable"))
            }
            return try tool.run(args)
          })
        }
        return try ChargeReading.parse(tool.run(["status", "--json"]))
      }.value
      charge = next
      return "Batt policy read back · " + next.backend
    }
  }
  private func monitor(_ tool: DeviceTool, _ id: MonitorID, _ wanted: MonitorPower.State? = nil) {
    let prior = powers[id]
    let reviewed = layout
    let tracker = epoch
    let generation = tracker.current
    powers = [:]
    layout = nil
    perform {
      let value = try await Task.detached { () throws -> (MonitorPower.State, DisplayReview?) in
        let initial = try MonitorPower.inventory()
        let control = MonitorPower(
          devices: MonitorPower.inventory,
          run: { args in
            guard DeviceTool.display == tool else {
              throw DeviceFailure("Display tool changed or stopped. Refresh and read power again.")
            }
            if args.contains("set") {
              guard let reviewed else { throw DeviceFailure(localized("Unavailable")) }
              try reviewed.check(MonitorPower.inventory(), generation: tracker.current)
            }
            return try tool.run(args)
          }, backend: tool.displayBackend)
        if let wanted {
          guard let prior, let reviewed else { throw DeviceFailure("Read power first.") }
          try reviewed.check(initial, generation: tracker.current)
          try control.change(id, from: prior, to: wanted)
          return (wanted, nil)
        }
        let power = try control.read(id)
        let snapshot = DisplayReview(initial, generation: generation)
        try snapshot.check(MonitorPower.inventory(), generation: tracker.current)
        return (power, snapshot)
      }.value
      if let snapshot = value.1, tracker.current == generation {
        powers[id] = value.0
        layout = snapshot
        eligibleForOff = MonitorPower.canPowerOff(id, in: snapshot.devices) ? [id] : []
      }
      return displayName(id) + " · Display power read back · \(value.0)"
    }
  }
  @ViewBuilder private func helper(_ report: Report) -> some View {
    LabeledContent("Fan control", value: fanSession.requiresCheckAtQuit ? fanSession.status : report.control)
    if report.fans == 1 {
      LabeledContent(localized("Fan speed"), value: telemetry.map {
        "\($0.rpm) / \($0.maximum) RPM"
      } ?? localized("Fan reading unavailable"))
    }
    if !fanSession.error.isEmpty {
      Text(fanSession.error).foregroundStyle(.red)
    }
    if fanSession.needsVerification && fanSession.mode == nil {
      Button(localized("Verify automatic control")) { Task { await fanSession.verifyRestoration() } }
    }
    if registration == .unsupported && PersonalEdition.active {
      PersonalServiceNotice(service: "FanService")
      Text(PersonalEdition.explanation).font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    } else {
      serviceControls(report)
    }
  }
  @ViewBuilder private func serviceControls(_ report: Report) -> some View {
    Text(registration.rawValue)
    if registration == .pending {
      Text("Approve the service before requesting restoration or removal.")
    }
    Text(
      "Optional system service for a single fan. Installation needs administrator approval. Status and restoration use the signed Stats utility."
    ).foregroundStyle(.secondary)
    ForEach(
      [[FanClient.Action.install, .status, .boost], [.restore, .repair, .remove]], id: \.self
    ) { row in
      HStack {
        ForEach(row, id: \.self) { op in
          Button(op == .status ? op.rawValue : DryRun.title(op.rawValue)) {
            if op == .status {
              service(op)
            } else {
              confirm(op.rawValue, op.warning) { service(op) }
            }
          }.disabled(
            !registration.permits(op) || (op == .boost && (fanSession.requiresCheckAtQuit || telemetry == nil))
              || ((op == .boost || op == .install) && report.automatic != true))
        }
      }
    }
  }
  @ViewBuilder private func charging(_ report: Report) -> some View {
    LabeledContent(localized("Charging"), value: report.charging)
    if report.battery == true {
      LabeledContent(localized("Estimated battery health"),
        value: report.health?.percent.map { "\($0)%" } ?? localized("Unknown"))
      LabeledContent(localized("Cycle count"),
        value: report.health?.cycles.map(String.init) ?? localized("Unknown"))
    }
    #if arch(arm64)
      if report.battery == true, let batt {
        Button("Read Batt policy") { battery(batt) }
        if let charge {
          Text(charge.title)
          ForEach(charge.limits, id: \.self) { cap in
            let title = localized("Limit to {value}%", String(cap))
            Button(DryRun.title(title)) {
              confirm(title, localized("This charging limit remains until changed.") + " " + charge.title) {
                battery(batt, .limit, cap: cap)
              }
            }.disabled(report.batteryID == nil || !charge.permits(.limit, cap: cap))
          }
          ForEach(ChargeReading.Request.allCases.filter { $0 != .limit }, id: \.self) { request in
            Button(DryRun.title(request.label(charge))) {
              confirm(
                request.label(charge),
                "Change the system charging policy through Batt. Current policy: " + charge.title
                  + ". Limits persist until changed. A one-time charge preserves the current limit. Native mode may restart the power service."
              ) {
                battery(batt, request)
              }
            }.disabled(report.batteryID == nil || !charge.permits(request))
          }
        }
      } else {
        Text(
          "Direct control requires a compatible battery and a running Batt service with user access."
        ).foregroundStyle(.secondary)
      }
    #else
      Text("Direct charging control requires Apple silicon.")
    #endif
    if let details = report.capability.details, let settings = report.capability.settings {
      Divider()
      Text(details).font(.callout)
      Button("Open Battery settings") { settingsError = !NSWorkspace.shared.open(settings) }
      if settingsError { Text("Open System Settings → Battery.") }
    }
  }
  private func displayName(_ id: MonitorID) -> String {
    let name = monitorNames[id] ?? "Model " + String(id.model)
    return name + " · …" + String(id.uuid.uuidString.suffix(6))
  }
  @ViewBuilder private var displays: some View {
    Text("External display power").font(.headline)
    Text(
      "Requires DDC/CI, a unique display identity and another active screen for power off. Some displays need their physical button to wake."
    ).foregroundStyle(.secondary)
    if let display {
      Text("Power control via " + display.displayBackend.rawValue)
      if !monitors.isEmpty && eligibleForOff.isEmpty {
        Text("Keep another active display on before turning one off.")
      }
    } else {
      #if arch(arm64)
        Text("BetterDisplay unavailable. No m1ddc command found.")
      #else
        Text("BetterDisplay unavailable.")
      #endif
    }
    if monitors.isEmpty { Text("No eligible external display detected.") }
    ForEach(monitors, id: \.self) { id in
      HStack {
        Text(displayName(id))
        Spacer()
        if let display {
          Button("Read power") { monitor(display, id) }
          if let state = powers[id] {
            let wanted: MonitorPower.State = state == .on ? .off : .on
            let name = state == .on ? "Power off" : "Wake"
            Button(DryRun.title(name)) {
              confirm(
                name + " · " + displayName(id),
                "Send a DDC power command to this display. The connection may disappear until you use its physical power button."
              ) {
                monitor(display, id, wanted)
              }
            }.disabled(wanted == .off && !eligibleForOff.contains(id))
          }
        }
      }
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(localized("Fan & charging helper")).font(.title3.bold())
      HStack {
        ForEach(["Helper", "Charging", "Displays"], id: \.self) { name in
          Button(localized(name)) {
            tab = name
            message = ""
          }.buttonStyle(.bordered)
            .tint(tab == name ? Color.accentColor : Color.secondary)
        }
      }.disabled(busy)
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let report {
            switch tab {
            case "Helper": helper(report)
            case "Charging": charging(report)
            default: displays
            }
          }
          if !message.isEmpty { Text(message).fontWeight(.medium) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
      }.disabled(busy)
      HStack {
        Button("Refresh") { refresh() }
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }.disabled(busy)
    }.padding(24).frame(width: 540, height: 455)
      .onAppear { refresh() }
      .task(id: tab) {
        guard tab == "Helper" else { return }
        while !Task.isCancelled {
          telemetry = await Task.detached(priority: .utility) { FanTelemetry.read() }.value
          try? await Task.sleep(for: .seconds(3))
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
        invalidateDevices()
      }
      .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
        invalidateDevices()
      }
      .interactiveDismissDisabled(busy)
      .alert(title, isPresented: $confirmation) {
        Button("Cancel", role: .cancel) { action = nil }
        Button("Confirm") {
          action?()
          action = nil
        }
      } message: {
        Text(warning)
      }
  }
}
