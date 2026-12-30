import ServiceManagement
import SwiftUI

enum Utility: String, CaseIterable {
  case awake = "Keep Screen On"
  case screen = "Clean Screen"
  case fan = "Fan Cooling"
  case desktop = "Hide Desktop"
  case network = "Network & Speed Test"
  case ai = "AI Tool Cleanup"
  case doctor = "Run Doctor"
  case settings = "Settings"
  case updates = "Check for Updates"
  case about = "About Lykos"
  var icon: String {
    switch self {
    case .awake: "cup.and.saucer"
    case .screen: "display.and.arrow.down"
    case .fan: "fanblades"
    case .desktop: "desktopcomputer"
    case .network: "gauge.with.dots.needle.67percent"
    case .ai: "moon"
    case .doctor: "stethoscope"
    case .settings: "gearshape"
    case .updates: "arrow.clockwise"
    case .about: "info.circle"
    }
  }
}

@MainActor final class ToolState: ObservableObject {
  @Published var more = false
  @Published var settingsTab = "General"
  var doctorOffset: CGFloat = 0
  @Published var panel: Utility?
  @Published var route: String?
  @Published var inspection: ProcessInspection?
  private var coffee: NSStatusItem?
  func updateCoffee() {
    if awake != nil && awakeRuntime.defaults.bool(forKey: "coffeeIcon") {
      guard coffee == nil else { return }
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      item.button?.image = NSImage(
        systemSymbolName: "cup.and.saucer.fill",
        accessibilityDescription: localized("Stop Keep Screen On"))
      item.button?.target = self
      item.button?.action = #selector(stopAwake)
      coffee = item
    } else if let coffee {
      NSStatusBar.system.removeStatusItem(coffee)
      self.coffee = nil
    }
  }
  private let awakeRuntime: AwakeRuntime
  init(awakeRuntime: AwakeRuntime = AwakeRuntime()) {
    self.awakeRuntime = awakeRuntime
  }

  private(set) var awakeUntil: TimeInterval?
  @Published private(set) var awake: Process? {
    didSet { updateCoffee() }
  }
  private var runningMode: AwakeMode?
  private var stopping = false
  private var restartMode: AwakeMode?
  private var batteryWatch: Task<Void, Never>?
  @Published var covers: [NSWindow] = []
  @Published var failure = ""
  private var screens: [NSWindow] = []
  private var keyMonitor: Any?
  private var timer: Timer?
  private var endTime: Date?
  func close() {
    more = false
    panel = nil
  }
  func startAwake(seconds: Int) {
    if DryRun.preview("Awake", "\(seconds) s") { return }
    guard awake == nil, AwakeDuration.options.contains(seconds) else { return }
    launchAwake(AwakeMode.read(awakeRuntime.defaults),
      until: seconds == 0 ? nil : awakeRuntime.now() + Double(seconds))
  }

  private func launchAwake(_ mode: AwakeMode, until deadline: TimeInterval?) {
    let remaining = deadline.map { Int(ceil($0 - awakeRuntime.now())) } ?? 0
    guard deadline == nil || remaining > 0 else { return }
    if batteryProtection && awakeRuntime.lowBattery() {
      awakeRuntime.notify()
      return
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
    task.arguments = mode.arguments(seconds: remaining)
    do {
      try awakeRuntime.launch(task) { [weak self] process in
        self?.awakeExited(process)
      }
      awakeUntil = deadline
      runningMode = mode
      awake = task
      watchBattery()
    } catch { failure = error.localizedDescription }
  }

  // A replacement can only start once the previous child has actually exited.
  private func awakeExited(_ process: Process) {
    guard awake === process else { return }
    let next = restartMode, deadline = awakeUntil
    batteryWatch?.cancel()
    batteryWatch = nil
    stopping = false
    restartMode = nil
    runningMode = nil
    awakeUntil = nil
    awake = nil
    if let next { launchAwake(next, until: deadline) }
  }

  func setAwakeMode(_ mode: AwakeMode) {
    guard !DryRun.active else { return }
    awakeRuntime.defaults.set(mode.rawValue, forKey: "awakeMode")
    guard let process = awake else { return }
    if stopping {
      if restartMode != nil { restartMode = mode }
      return
    }
    guard runningMode != mode else { return }
    restartMode = mode
    stopping = true
    awakeRuntime.terminate(process)
  }

  @objc func stopAwake() {
    restartMode = nil
    batteryWatch?.cancel()
    batteryWatch = nil
    guard let process = awake, !stopping else { return }
    stopping = true
    awakeRuntime.terminate(process)
  }

  private var batteryProtection: Bool {
    awakeRuntime.defaults.bool(forKey: "awakeLowBattery")
  }

  func setBatteryProtection(_ enabled: Bool) {
    guard !DryRun.active else { return }
    awakeRuntime.defaults.set(enabled, forKey: "awakeLowBattery")
    checkAwakeBattery()
    watchBattery()
  }

  func checkAwakeBattery() {
    guard awake != nil, !stopping, batteryProtection, awakeRuntime.lowBattery() else { return }
    stopAwake()
    awakeRuntime.notify()
  }

  private func watchBattery() {
    batteryWatch?.cancel()
    guard awake != nil, !stopping, batteryProtection else { return }
    batteryWatch = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        guard let self, !Task.isCancelled else { return }
        self.checkAwakeBattery()
      }
    }
  }

  func run(_ tool: Utility) {
    if [.awake, .desktop, .screen].contains(tool), DryRun.preview("Tools", tool.rawValue) { return }
    close()
    switch tool {
    case .network: NetworkWindow.shared.show()
    case .ai: route = "AI"
    case .awake:
      if awake != nil { stopAwake() }
      else { startAwake(seconds: AwakeDuration.preferred(awakeRuntime.defaults)) }
    case .desktop:
      if !covers.isEmpty {
        covers.forEach { $0.orderOut(nil) }
        covers = []
      } else {
        covers = overlays(cleaning: false)
      }
    case .screen:
      if !screens.isEmpty {
        stopCleaning()
        return
      }
      NSApp.activate(ignoringOtherApps: true)
      let minutes = ScreenCover.duration(
        UserDefaults.standard.object(forKey: "cleanMinutes") as? Int)
      endTime = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
      DisplayTools.shared.setCleaning(true)
      screens = overlays(cleaning: true)
      screens.first?.makeKey()
      keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        if event.keyCode == 53 { self?.stopCleaning() }
        return nil
      }
      if let endTime {
        timer = Timer.scheduledTimer(
          withTimeInterval: max(1, endTime.timeIntervalSinceNow), repeats: false
        ) { [weak self] _ in
          Task { @MainActor in self?.stopCleaning() }
        }
      }
    default: panel = tool
    }
  }
  func stopCleaning() {
    DisplayTools.shared.setCleaning(false)
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    keyMonitor = nil
    timer?.invalidate()
    timer = nil
    endTime = nil
    screens.forEach { $0.orderOut(nil) }
    screens = []
  }
  private func overlays(cleaning: Bool) -> [NSWindow] {
    NSScreen.screens.map { screen in
      let window =
        cleaning
        ? CleaningWindow(
          contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        : NSWindow(
          contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.backgroundColor = cleaning ? .black : NSColor(calibratedWhite: 0.12, alpha: 1)
      if !cleaning, let wallpaper = NSWorkspace.shared.desktopImageURL(for: screen),
        let image = NSImage(contentsOf: wallpaper)
      {
        window.contentView = NSHostingView(
          rootView: GeometryReader { geo in
            Image(nsImage: image).resizable().scaledToFill().frame(
              width: geo.size.width, height: geo.size.height
            ).clipped()
          })
      }
      window.level =
        cleaning
        ? .screenSaver : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
      window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
      window.ignoresMouseEvents = !cleaning
      if cleaning {
        window.contentView = NSHostingView(
          rootView: ScreenCover(end: endTime, exit: { [weak self] in self?.stopCleaning() }))
      }
      window.orderFrontRegardless()
      return window
    }
  }
}

final class CleaningWindow: NSWindow {
  override var canBecomeKey: Bool { true }
}
struct ScreenCover: View {
  let end: Date?
  let exit: () -> Void
  static func choices(current: Int) -> [Int] {
    current == 10 ? [1, 2, 5, 10, 0] : [1, 2, 5, 0]
  }
  static func duration(_ minutes: Int?) -> Int? {
    guard let minutes else { return 2 }
    if minutes == 0 { return nil }
    return [1, 2, 5, 10].contains(minutes) ? minutes : 2
  }
  static func countdown(_ seconds: TimeInterval) -> String {
    let n = max(0, Int(seconds.rounded(.up)))
    return String(format: "%d:%02d", n / 60, n % 60)
  }
  var body: some View {
    ZStack(alignment: .bottom) {
      Color.black.contentShape(Rectangle()).onTapGesture(count: 2, perform: exit)
      HStack(spacing: 12) {
        if let end {
          TimelineView(.periodic(from: .now, by: 1)) { tick in
            Text(localized("{value} left", Self.countdown(end.timeIntervalSince(tick.date))))
              .monospacedDigit()
          }
        }
        Text(localized("Press Esc or double-click to exit"))
        Button(localized("Exit"), action: exit).buttonStyle(.bordered)
      }.padding(24).foregroundStyle(.gray)
    }.focusEffectDisabled().preferredColorScheme(.dark)
  }
}

struct UtilityMenuLabel: View {
  let item: Utility
  let active: Bool
  let highlighted: Bool

  var body: some View {
    HStack(spacing: 12) {
      MoreGlyph(item: item).accessibilityHidden(true).foregroundStyle(.white.opacity(0.74)).frame(width: 18, height: 16)
      Text(localized(item.rawValue)).lineLimit(1).minimumScaleFactor(0.8)
      Spacer()
      if active {
        Image(systemName: "checkmark").foregroundStyle(.mint).accessibilityHidden(true)
      }
    }.padding(.horizontal, 12).frame(height: 28).contentShape(Rectangle())
      .background {
        RoundedRectangle(cornerRadius: 9).fill(.white.opacity(highlighted ? 0.11 : 0))
          .padding(.horizontal, 6)
      }
  }
}

struct UtilityMenu: View {
  @ObservedObject var tools: ToolState
  @State private var hover: Utility?
  @FocusState private var focused: Utility?
  @Environment(\.accessibilityReduceMotion) private var reduced
  var body: some View {
    VStack(spacing: 0) {
      ForEach(Utility.allCases, id: \.self) { item in
        if item == .network || item == .settings {
          Rectangle().fill(.white.opacity(0.055)).frame(height: 1).padding(.vertical, 6).padding(
            .horizontal, 6)
        }
        let active = (item == .awake && tools.awake != nil) || (item == .desktop && !tools.covers.isEmpty)
        Button {
          tools.run(item)
        } label: {
          UtilityMenuLabel(item: item, active: active, highlighted: (hover ?? focused) == item)
        }.focusable().focusEffectDisabled().focused($focused, equals: item)
        .accessibilityLabel(localized(item.rawValue))
        .accessibilityAddTraits(active ? .isSelected : [])
        .onHover { over in
          if over { hover = item } else if hover == item { hover = nil }
        }.padding(.vertical, 2)
      }
    }.font(.system(size: 13, weight: .medium)).padding(.vertical, 4).frame(
      width: Language.current == "en" ? 220 : 264
    )
    .background(
      .regularMaterial, in: RoundedRectangle(cornerRadius: 15)
    )
    .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.075))).shadow(
      radius: 15
    )
    .accessibilityElement(children: .contain).accessibilityLabel(localized("More"))
    .accessibilityAddTraits(.isModal)
    .onAppear { focused = Utility.allCases.first }
    .onExitCommand { tools.more = false }
    .onKeyPress(keys: [.upArrow, .downArrow, .home, .end], phases: [.down, .repeat]) { press in
      guard let next = InterfaceNavigation.utility(from: focused, key: press.key,
        modifiers: press.modifiers) else { return .ignored }
      hover = nil
      focused = next
      return .handled
    }
    .onKeyPress(keys: [.return, .space], phases: .down) { press in
      guard tools.more, InterfaceNavigation.plain(press.modifiers), let focused else { return .ignored }
      tools.run(focused)
      return .handled
    }
    .animation(reduced ? nil : .easeOut(duration: 0.09), value: hover)
  }
}

extension View {
  fileprivate func settingsChoice() -> some View {
    self.font(.system(size: 11.5, weight: .medium)).controlSize(.small)
      .buttonStyle(.plain).foregroundStyle(.white.opacity(0.9)).tint(.white)
      .padding(.trailing, 10).overlay(alignment: .trailing) {
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .medium))
          .opacity(0.65).allowsHitTesting(false).accessibilityHidden(true)
      }.padding(.horizontal, 9).frame(minHeight: 24).background(.white.opacity(0.09), in: Capsule())
  }
}

private struct PreferenceSwitch: ToggleStyle {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      Capsule().fill(configuration.isOn ? Color(rgb: 0x3eb89a) : Color.white.opacity(0.12))
        .frame(width: 32, height: 18)
        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
          Circle().fill(.white.opacity(0.93)).frame(width: 14, height: 14).shadow(radius: 1)
            .padding(2)
        }.animation(reduceMotion ? nil : .easeInOut(duration: 0.13), value: configuration.isOn)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).opacity(enabled ? 1 : 0.5)
      .accessibilityRepresentation {
        Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
      }
  }
}
struct ToolPanelFill: View {
  var body: some View {
    RoundedRectangle(cornerRadius: 22).fill(
      LinearGradient(
        colors: [Color(rgb: 0x71918b).opacity(0.30), Color.white.opacity(0.022)],
        startPoint: .topLeading, endPoint: .bottomTrailing))
  }
}

struct ToolPanel: View {
  @Environment(\.diskAccess) private var diskAccess
  let tool: Utility
  @ObservedObject var tools: ToolState
  @ObservedObject private var displayTools = DisplayTools.shared
  @ObservedObject private var finderControl = FinderCut.shared
  @SessionSetting("finderCut") var finderCut = false
  @SessionSetting("displayKeys") var displayKeys = false
  @State private var trusted = AXIsProcessTrusted()
  @ObservedObject private var cooling = ControlSession.fan
  @State private var sensors = SensorValues()
  private var tab: String { tools.settingsTab }
  @State private var choice: SettingsMenu?
  @State private var hardware = false
  @SessionSetting("stackMetrics") private var stacked = false
  @SessionSetting("metricNetwork") private var network = false
  @SessionSetting("flipIcon") private var flipIcon = false
  @SessionSetting("burrowLanguage") var language = "system"
  @SessionSetting("menuAnimal") private var animal = MenuCharacter.wolfMask
  @State private var manage = false
  @State private var hoveredTab: String?
  @SessionSetting("coffeeIcon") var coffeeIcon = false
  @SessionSetting("menuContent") var menuContent = "Icon"
  @SessionSetting("hideDock") var hideDock = false
  @SessionSetting("closeOnQuit") var closeOnQuit = false
  @ObservedObject private var remnants = RemnantAlerts.shared
  @SessionSetting("quickUninstall") var quickUninstall = false
  @SessionSetting("eraseCaches") var eraseCaches = false
  @SessionSetting("animatedIcon") var animated = false
  @SessionSetting("swapMenuClicks") var swapClicks = false
  @SessionSetting("trashCount") var trashCount = 0
  @SessionSetting("trashBytes") var trashBytes = 0
  @SessionSetting("cleanedBytes") var cleanedBytes = 0
  @SessionSetting("uninstalledCount") var uninstalledCount = 0
  @SessionSetting("optimizedCount") var optimizedCount = 0
  @SessionSetting("cleanupRevision") var revision = 0
  @SessionSetting("menuBar") var menuBar = true
  @SessionSetting("extendedScan") var extendedScan = false
  @SessionSetting("previewUpdates") private var previewUpdates = false
  @SessionSetting("appleLookup") var appleLookup = false
  @SessionSetting("showMoon") var moon = true
  @SessionSetting("awakeSeconds") var awakeSeconds = 0
  @SessionSetting("awakeLowBattery") var awakeLowBattery = false
  @SessionSetting("awakeMode") var awakeMode = AwakeMode.current.rawValue
  @SessionSetting("stopFanWhenCool") var stopFanWhenCool = true
  @SessionSetting("cleanMinutes") var minutes = 2
  @SessionSetting("showProcesses") var processes = true
  @SessionSetting("showTools") var showTools = true
  @State private var login = SMAppService.mainApp.status == .enabled
  var body: some View {
    panel.frame(maxWidth: .infinity, maxHeight: .infinity)
      .modifier(SettingsOverlay(menu: $choice))
      .sheet(isPresented: $hardware) { HardwareStatus() }
  }
  @ViewBuilder private var panel: some View {
    let _ = revision
    VStack(spacing: 18) {
      ZStack(alignment: .trailing) {
        if tool == .settings && !manage {
          HStack(spacing: 0) {
            ForEach(["General", "Tools", "Menu Bar"], id: \.self) { name in
              Button {
                tools.settingsTab = name
              } label: {
                Text(localized(name)).font(.system(size: 12, weight: .semibold))
                  .foregroundStyle(tab == name ? Color.black : Color.white.opacity(0.7))
                  .padding(.horizontal, 16).frame(height: 26)
                  .background(
                    tab == name ? Color.white : Color.white.opacity(hoveredTab == name ? 0.08 : 0),
                    in: Capsule()
                  )
                  .contentShape(Capsule())
              }
              .onHover { inside in
                if inside { hoveredTab = name } else if hoveredTab == name { hoveredTab = nil }
              }
              .accessibilityAddTraits(tab == name ? .isSelected : [])
            }
          }.padding(3).background(.white.opacity(0.07), in: Capsule()).frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain).accessibilityLabel(localized("Settings"))
        } else if manage {
          HStack(spacing: 12) {
            Button {
              manage = false
            } label: {
              panelIcon("chevron.left")
            }
            .accessibilityLabel(localized("Back"))
            Text(localized("Items excluded from cleaning")).font(
              .system(size: 18, weight: .semibold)
            )
            .lineLimit(1).minimumScaleFactor(0.75)
            Spacer()
            Button(action: addExclusions) { panelIcon("plus") }
              .accessibilityLabel(localized("Add")).help(localized("Add files or folders…"))
          }.padding(.trailing, 40)
        } else {
          Text(localized(tool.rawValue)).font(
            .title3.bold()
          ).frame(
            maxWidth: .infinity)
        }
        Button {
          if manage { manage = false } else { tools.close() }
        } label: {
          panelIcon("xmark")
        }.accessibilityLabel(localized("Close"))
          .keyboardShortcut(
            tool == .settings && choice == nil && !tools.more && !hardware ? .cancelAction : nil)
      }
      if manage && Exclusions.paths.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: "checkmark.shield").font(.system(size: 24)).foregroundStyle(
            Color(rgb: 0x3eb89a))
          Text(localized("No cleaning exclusions yet")).font(.system(size: 14, weight: .semibold))
          Text(localized("Mark items in cleaning details, or click + to add one"))
            .font(.system(size: 12)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: tool == .settings ? 0 : 14) {
            if tool == .settings {
              if manage {
                exclusions
              } else if tab == "General" {
                general
              } else if tab == "Tools" {
                preferences
              } else {
                menuPreferences
              }
            } else {
              details
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(
            .horizontal, tool == .settings ? 0 : 2)
        }
        .id(tab + (manage ? "-manage" : ""))
      }
    }.padding(.horizontal, tool == .settings ? 32 : 30).padding(.top, 32).padding(.bottom, 20)
      .toggleStyle(PreferenceSwitch()).controlSize(.small).tint(Color(rgb: 0x3eb89a))
      .accentColor(Color(rgb: 0x3eb89a))
      .frame(width: 568).frame(maxHeight: tool == .settings ? 660 : 410)
      .background(ToolPanelFill()).overlay(
        RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.045))
      ).shadow(radius: 30)
      .offset(y: tool == .settings ? 2 : 0)
  }
  func heading(_ text: String) -> some View {
    Text(localized(text.localizedCapitalized)).font(.system(size: 11.5, weight: .semibold))
      .foregroundStyle(.white.opacity(0.83)).padding(
        .top, ["APP PREFERENCES", "KEEP SCREEN ON", "DISPLAY"].contains(text) ? 2 : 23.5
      )
      .accessibilityAddTraits(.isHeader)
  }
  func row<V: View>(_ name: String, _ description: String = "", @ViewBuilder control: () -> V)
    -> some View
  {
    HStack {
      VStack(alignment: .leading, spacing: 4) {
        Text(localized(name)).font(.system(size: 14, weight: .medium))
        if !description.isEmpty {
          Text(localized(description)).foregroundStyle(.white.opacity(0.72)).font(.system(size: 12))
            .fixedSize(
              horizontal: false, vertical: true)
        }
      }
      Spacer()
      control()
    }.padding(.vertical, 7).frame(minHeight: tool == .settings ? 60.5 : 42)
      .overlay(alignment: .bottom) {
        if tool == .settings { Rectangle().fill(.white.opacity(0.045)).frame(height: 1) }
      }
  }
  @ViewBuilder var general: some View {
    DryRunSwitch()
    heading("APP PREFERENCES")
    row(
      "Language",
      (language == "system"
        ? (Language.choices.first { $0.0 == Language.resolve(nil) }?.1 ?? "") + " · " : "")
        + localized("Restart Lykos to apply the language.")
    ) {
      SettingsChoice(
        title: "Language", values: Language.choices.map { $0.0 }, selection: $language,
        menu: $choice
      ) { code in
        let name = Language.choices.first { $0.0 == code }?.1 ?? code
        return code == "system" ? localized(name) : name
      }
    }
    row("Launch at login", "Menu bar tools are ready when you reach the desktop") {
      Toggle(
        localized("Launch at login"),
        isOn: Binding(
          get: { login },
          set: { value in
            if DryRun.preview("Launch at login", value ? "Enable" : "Disable") { return }
            do {
              if value {
                try SMAppService.mainApp.register()
              } else {
                try SMAppService.mainApp.unregister()
              }
              login = SMAppService.mainApp.status == .enabled
              if SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
              }
            } catch { tools.failure = error.localizedDescription }
          })
      ).labelsHidden()
    }
    row("Hide Dock icon", "Hide Lykos in the Dock while its window is closed.") {
      Toggle(localized("Hide Dock icon"), isOn: $hideDock).labelsHidden().disabled(!menuBar)
    }
    row("Cmd+Q closes the window", "Lykos stays in the menu bar, quit it from there") {
      Toggle(localized("Cmd+Q closes the window"), isOn: $closeOnQuit).labelsHidden().disabled(
        !menuBar)
    }
    row("Main window shortcut", "Bring the main window forward from any app.") {
      ShortcutPicker(action: .open, tools: tools, menu: $choice)
    }
    heading("CLEANING")
    row(
      "Show AI Tool Cleanup & Care", "Find AI tool caches, old versions and unused data in Clean."
    ) {
      Toggle(localized("Show AI Tool Cleanup & Care"), isOn: $moon).labelsHidden()
    }
    row(
      "Cache removal",
      "Only caches and old app logs qualify. Apps always use Trash."
    ) {
      SettingsChoice(
        title: "Cache removal", values: [true, false], selection: $eraseCaches, menu: $choice,
        hints: [
          localized("Delete directly, cannot restore from Trash"),
          localized("Restorable until the Trash is emptied"),
        ]
      ) { localized($0 ? "Delete permanently" : "Move to Trash") }
    }
    row("Quick uninstall", "Skip the completion animation and view results and details in the list")
    {
      Toggle(localized("Quick uninstall"), isOn: $quickUninstall).labelsHidden()
    }
    row(
      "Items excluded from cleaning", "Protect files, folders and their containing cleanup items."
    ) { Button(localized("Manage")) { manage = true }.buttonStyle(.bordered) }
    row(
      "App leftover alerts",
      "While Lykos runs, watch for installed apps moved to your Trash. Review older settings and support data before removal."
    ) {
      Toggle(
        localized("App leftover alerts"),
        isOn: Binding(get: { remnants.enabled }, set: remnants.configure)
      )
      .labelsHidden()
    }
    if !remnants.warning.isEmpty {
      Text(localized(remnants.warning)).font(.caption).foregroundStyle(.orange)
    }
    if !remnants.muted.isEmpty {
      Text(localized("Apps with leftover alerts turned off"))
        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.83))
        .padding(.top, 22).accessibilityAddTraits(.isHeader)
      ForEach(remnants.muted.sorted(), id: \.self) { id in
        row(id) {
          Button(localized("Re-enable")) { remnants.unmute(id) }.buttonStyle(.bordered)
            .accessibilityLabel(localized("Re-enable leftover alerts for {value}", id))
        }
      }
    }
    heading("SYSTEM PERMISSIONS")
    CleanServiceControl()
    row("Full Disk Access", "Allow Lykos to scan more folders.") {
      if diskAccess == .readable {
        Label(localized("Granted"), systemImage: "checkmark.seal.fill")
          .foregroundStyle(Color(rgb: 0x48d5b6)).font(.system(size: 11, weight: .semibold))
      } else {
        Button(localized("Open System Settings")) { openDiskSettings() }.buttonStyle(.bordered)
      }
    }
    row(
      "Extended Clean scan",
      "Include Downloads installers, older JetBrains caches and additional caches."
    ) {
      Toggle(localized("Extended Clean scan"), isOn: $extendedScan).labelsHidden()
    }
    heading("UPDATES")
    row("Lykos", "Check for newer local releases.") {
      Button(localized("Check for Updates")) { tools.run(.updates) }.settingsChoice()
    }
    row("Receive beta updates", "Include less stable preview builds when checking local releases.")
    {
      Toggle(localized("Receive beta updates"), isOn: $previewUpdates).labelsHidden()
    }
    row(
      "Check Mac App Store versions",
      "When you scan Updates, send Store apps’ bundle identifiers to Apple for version checks. Receipts stay on your Mac."
    ) {
      Toggle(localized("Check Mac App Store versions"), isOn: $appleLookup).labelsHidden()
    }
    heading("HISTORY")
    row(
      "Moved to Trash",
      localized("{value} items", String(trashCount)) + " · "
        + localized(
          "{value} estimated. Space is reclaimed when Trash is emptied.", size(Int64(trashBytes)))
    ) {
      Button(localized("Reset totals")) {
        trashCount = 0
        trashBytes = 0
        cleanedBytes = 0
        uninstalledCount = 0
        optimizedCount = 0
      }.buttonStyle(.bordered).disabled(
        trashCount == 0 && trashBytes == 0 && cleanedBytes == 0 && uninstalledCount == 0
          && optimizedCount == 0)
    }
    heading("ABOUT")
    row("Lykos", "Standalone local build") {
      Button(localized("About Lykos")) { tools.run(.about) }.buttonStyle(.bordered)
    }
  }
  var accessButton: some View {
    Group {
      if trusted {
        Label(localized("Granted"), systemImage: "checkmark.seal.fill")
          .foregroundStyle(Color(rgb: 0x48d5b6)).font(.system(size: 11, weight: .semibold))
      } else {
        Button(localized("Open System Settings")) {
          NSWorkspace.shared.open(
            URL(
              string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }.buttonStyle(.bordered)
      }
    }.onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in trusted = AXIsProcessTrusted() }
  }
  @ViewBuilder var preferences: some View {
    heading("KEEP SCREEN ON")
    row("Keep Screen On mode", (AwakeMode(rawValue: awakeMode) ?? .both).explanation) {
      SettingsChoice(
        title: "Keep Screen On mode", values: AwakeMode.allCases.map { $0.rawValue },
        selection: Binding(get: { awakeMode }, set: { value in
          if let mode = AwakeMode(rawValue: value) { tools.setAwakeMode(mode) }
        }), menu: $choice,
        hints: AwakeMode.allCases.map { localized($0.explanation) }
      ) { localized($0) }
    }
    row("Default Awake duration", "") {
      SettingsChoice(title: "Default Awake duration", values: AwakeDuration.options,
        selection: $awakeSeconds, menu: $choice, label: AwakeDuration.label)
    }
    row("Stop on low battery", "Stop below 15% when unplugged.") {
      Toggle(localized("Stop on low battery"), isOn: Binding(get: { awakeLowBattery }, set: { enabled in
        if DryRun.preview("Awake", "Stop on low battery") { return }
        tools.setBatteryProtection(enabled)
        guard enabled else { return }
        Task { @MainActor in
          do {
            let granted = try await AlertPermission.shared.check()
            if !granted && awakeLowBattery {
              tools.failure = localized("Allow Lykos notifications in System Settings.")
            }
          } catch { tools.failure = error.localizedDescription }
        }
      })).labelsHidden()
    }
    row("Show Keep Screen On icon", "Show a coffee cup in the menu bar while active") {
      Toggle(localized("Show Keep Screen On icon"), isOn: $coffeeIcon).labelsHidden().onChange(
        of: coffeeIcon
      ) { tools.updateCoffee() }
    }
    row("Keep Screen On shortcut", "Toggle Keep Screen On from any app.") {
      ShortcutPicker(action: .awake, tools: tools, menu: $choice)
    }
    heading("CLEAN SCREEN")
    row("Clean Screen duration", "Choose an end time, or use the shortcut to finish sooner") {
      SettingsChoice(
        title: "Clean Screen duration", values: ScreenCover.choices(current: minutes),
        selection: $minutes, menu: $choice
      ) { $0 == 0 ? localized("Exit manually") : localized("{value} min", String($0)) }
    }
    row("Clean Screen shortcut", "Toggle Clean Screen from any app.") {
      ShortcutPicker(action: .screen, tools: tools, menu: $choice)
    }
    row("Accessibility for Clean Screen", "Block brightness and volume keys, restore on exit") {
      accessButton
    }
    heading("DESKTOP & FINDER")
    row("Hide desktop shortcut", "Hide or show desktop files and widgets from any app") {
      ShortcutPicker(action: .desktop, tools: tools, menu: $choice)
    }
    row(
      "External display shortcut",
      "Blank external displays without cutting power. Double-click to restore."
    ) {
      ShortcutPicker(action: .external, tools: tools, menu: $choice)
    }
    row("Cut in Finder", "Lets your Mac cut with ⌘X, then move files with ⌘V") {
      Toggle(localized("Cut in Finder"), isOn: $finderCut).labelsHidden().onChange(of: finderCut) {
        if !DryRun.active { finderControl.configure(finderCut) }
      }
    }
    if finderCut && !trusted {
      row("Accessibility for Cut in Finder", "Only the Finder shortcuts are registered.") {
        accessButton
      }
    }
    if finderCut && !finderControl.problem.isEmpty {
      Text(finderControl.problem).foregroundStyle(.orange)
    }
    row(
      "External Display Keyboard Control",
      "Brightness follows the pointer, volume follows external audio"
    ) {
      Toggle(localized("External Display Keyboard Control"), isOn: $displayKeys).labelsHidden()
        .onChange(
          of: displayKeys
        ) { if !DryRun.active { displayTools.setMedia(displayKeys) } }
    }
    if displayKeys && !trusted {
      row(
        "Accessibility for external display keys",
        "Only brightness, volume and mute keys are handled."
      ) { accessButton }
    }
    if displayKeys && !displayTools.problem.isEmpty {
      Text(displayTools.problem).foregroundStyle(.orange)
    }
    heading("HARDWARE ACCESS")
    row(
      "End fan boost after cooling",
      "Return Cool mode to automatic control once both sensors fall below 50°C. All sessions end within ten minutes."
    ) {
      Toggle(localized("End fan boost after cooling"), isOn: $stopFanWhenCool).labelsHidden()
    }
    row("Fan cooling shortcut", "Open fan controls or end an active cooling session.") {
      ShortcutPicker(action: .fan, tools: tools, menu: $choice)
    }
    row("Fan & charging helper", "Check fan control and battery support on this Mac") {
      Button(localized("Check")) { hardware = true }.buttonStyle(.bordered).accessibilityLabel(
        localized("Check hardware support"))
    }
  }
  @ViewBuilder var menuPreferences: some View {
    heading("DISPLAY")
    row("Show Lykos in menu bar", "See Mac status, access Keep Screen On and Clean Screen") {
      Toggle(localized("Show Lykos in menu bar"), isOn: $menuBar).labelsHidden().onChange(
        of: menuBar
      ) {
        MenuController.shared.configure(tools, enabled: menuBar)
      }
    }
    row("Menu bar content", "Choose an icon, network speed, live data, or both") {
      SettingsChoice(
        title: "Menu bar content", values: LiveMenuLabel.modes, selection: $menuContent,
        menu: $choice
      ) { localized($0) }.onChange(of: menuContent) {
        MenuController.shared.configure(tools, enabled: menuBar)
      }
    }
    if menuContent == "Icon" || menuContent == "Icon and data" {
      row("Menu bar character", "Preview animation and direction here.") {
        Button {
          animated.toggle()
        } label: {
          Image(systemName: animated ? "pause.fill" : "play.fill")
            .font(.system(size: 11)).frame(width: 24, height: 24).background(
              .white.opacity(0.08), in: Circle())
        }.accessibilityLabel(localized(animated ? "Pause Animation" : "Start Animation"))
          .accessibilityValue(
            localized(animated ? "Animated" : "Paused")
          ).help(localized(animated ? "Pause Animation" : "Start Animation")).buttonStyle(.plain)
        Button {
          flipIcon.toggle()
        } label: {
          Image(systemName: "arrow.left.and.right")
            .font(.system(size: 11)).frame(width: 24, height: 24).background(
              .white.opacity(0.08), in: Circle())
        }.accessibilityLabel(localized("Flip direction")).accessibilityValue(
          localized(flipIcon ? "Facing right" : "Facing left")
        ).help(localized("Flip direction")).buttonStyle(.plain)
        SettingsChoice(
          title: "Menu bar character", values: MenuCharacter.choices,
          selection: Binding(get: { MenuCharacter.selection(animal) }, set: { animal = $0 }),
          menu: $choice, characters: MenuCharacter.choices
        ) { MenuCharacter.displayName($0) }
      }
    }
    if menuContent == "Icon and data" || menuContent == "Live data" {
      row("Data layout", "Columns or a compact stack") {
        SettingsChoice(
          title: "Data layout", values: [false, true], selection: $stacked, menu: $choice
        ) { localized($0 ? "Stacked" : "Columns") }
      }.onChange(of: stacked) { MenuController.shared.configure(tools, enabled: menuBar) }
      row("Show live network speed", "Show current upload and download speed.") {
        Toggle(localized("Show live network speed"), isOn: $network).labelsHidden()
      }.onChange(of: network) { MenuController.shared.configure(tools, enabled: menuBar) }
      row("Status metrics", stacked
        ? "Choose up to 4 metrics in a 2×2 grid."
        : "Choose up to 4 metrics, arranged left to right.") { EmptyView() }
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
        ForEach(0..<4, id: \.self) { index in
          MetricPicker(index: index, tools: tools, enabled: menuBar, menu: $choice)
        }
      }.padding(.bottom, 12)
    }
    heading("INTERACTION")
    row(
      "Swap left and right clicks",
      swapClicks
        ? "Left-click opens status, right-click opens tools."
        : "Left-click opens tools, right-click opens status."
    ) {
      Toggle(localized("Swap left and right clicks"), isOn: $swapClicks).labelsHidden().disabled(
        !menuBar)
    }
    row("Menu bar panel shortcut", "Show or hide the status panel from any app.") {
      ShortcutPicker(action: .panel, tools: tools, menu: $choice)
    }
    heading("NOTIFICATIONS")
    if #available(macOS 14.2, *) {
      ActivityPreference(
        label: "Camera and microphone alerts", key: "cameraAlerts", companion: "micAlerts",
        detail: "Notify when input use starts. No audio or video is recorded.")
    } else {
      ActivityPreference(label: "Notify when camera use starts", key: "cameraAlerts")
    }
    ActivityPreference(
      label: "Bluetooth accessory low battery alert", key: "batteryAlerts",
      detail: "Notify when a connected accessory drops below 20%.")
    ActivityPreference(
      label: "Low disk space alert", key: "diskAlerts",
      detail: "Notify once when free space falls below both 10% and 30 GB.")
    heading("PANEL")
    row("Top processes") { Toggle(localized("Top processes"), isOn: $processes).labelsHidden() }
    row("Quick tools") { Toggle(localized("Quick tools"), isOn: $showTools).labelsHidden() }
  }
  private func panelIcon(_ icon: String) -> some View {
    Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(
      .white.opacity(0.82)
    ).frame(width: 28, height: 28).background(.white.opacity(0.1), in: Circle()).contentShape(
      Circle())
  }
  private func addExclusions() {
    let chooser = NSOpenPanel()
    chooser.canChooseDirectories = true
    chooser.allowsMultipleSelection = true
    if chooser.runModal() == .OK {
      Exclusions.localPaths += chooser.urls.map { $0.resolvingSymlinksInPath().path }
      revision += 1
    }
  }
  @ViewBuilder var exclusions: some View {
    let _ = revision
    ForEach(Exclusions.whitelist.read(), id: \.self) { path in
      row(path == "/" ? localized("Cleanup blocked") : (path as NSString).abbreviatingWithTildeInPath) {
        Label("Mole", systemImage: "lock.fill").help("~/.config/mole/whitelist")
      }
    }
    ForEach(Exclusions.localPaths, id: \.self) { path in
      row((path as NSString).abbreviatingWithTildeInPath) {
        Button {
          Exclusions.localPaths.removeAll { $0 == path }
          revision += 1
        } label: {
          Image(systemName: "minus.circle")
        }.help(localized("Remove exclusion")).accessibilityLabel(localized("Remove exclusion"))
          .accessibilityValue((path as NSString).abbreviatingWithTildeInPath)
      }
    }
  }
  @ViewBuilder var details: some View {
    switch tool {
    case .updates: LocalUpdateCheck()
    case .fan:
      row("Fan Cooling", cooling.status.isEmpty ? "Managed by macOS" : cooling.status) {
        SessionControls(session: cooling, wifi: false)
      }
      Text(PersonalEdition.active ? PersonalEdition.explanation : localized(SessionMode.cool.description)).font(.caption).foregroundStyle(.secondary)
      row("Fan") {
        Text(sensors.rpm > 0 ? "\(Int(sensors.rpm)) RPM" : localized("No speed reported"))
      }
      row("CPU") { Text(sensors.cpu > 0 ? "\(Int(sensors.cpu)) °C" : "—") }
      row("GPU") { Text(sensors.gpu > 0 ? "\(Int(sensors.gpu)) °C" : "—") }
        .task {
          while !Task.isCancelled {
            sensors = await Task.detached { readSensors() }.value
            try? await Task.sleep(for: .seconds(2))
          }
        }
    default: EmptyView()
    }
  }
}

enum CleanupHistory {
  static func record(
    _ item: Item, cleanup: Bool = false, permanent: Bool = false, defaults: UserDefaults = .standard
  ) {
    guard !DryRun.active else { return }
    if cleanup {
      defaults.set(
        defaults.integer(forKey: "cleanedBytes") + Int(item.bytes), forKey: "cleanedBytes")
    }
    guard !permanent else { return }
    if item.group == "Applications" {
      defaults.set(defaults.integer(forKey: "uninstalledCount") + 1, forKey: "uninstalledCount")
    }
    defaults.set(defaults.integer(forKey: "trashCount") + 1, forKey: "trashCount")
    defaults.set(defaults.integer(forKey: "trashBytes") + Int(item.bytes), forKey: "trashBytes")
  }
}

struct MetricPicker: View {
  let index: Int
  let tools: ToolState
  let enabled: Bool
  @SessionSetting var value: String
  @Binding var menu: SettingsMenu?
  init(index: Int, tools: ToolState, enabled: Bool, menu: Binding<SettingsMenu?>) {
    _menu = menu
    self.index = index
    self.tools = tools
    self.enabled = enabled
    _value = SessionSetting(wrappedValue: MetricLayout.defaults[index], "metric\(index)")
  }
  var body: some View {
    SettingsChoice(
      title: localized("Status metric {value}", String(index + 1)), values: MetricLayout.options,
      selection: $value,
      menu: $menu, metric: index
    ) { localized($0) }
    .onChange(of: value) { MenuController.shared.configure(tools, enabled: enabled) }
  }
}
