import SceneKit
import SwiftUI

// SceneKit renders the planet, but SwiftUI owns the surrounding button.
private final class PlanetSurface: SCNView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
    center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    if let window {
      for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
        center.addObserver(self, selector: #selector(activityChanged), name: name, object: window)
      }
    }
    activityChanged()
  }
  @objc private func activityChanged() {
    scene?.isPaused = window?.isKeyWindow != true
  }
}
struct Globe: NSViewRepresentable {
  @Environment(\.accessibilityReduceMotion) private var reduced
  let name: String
  let hero: Bool
  let still: Bool
  init(_ name: String, hero: Bool = false, still: Bool = false) {
    self.name = name
    self.hero = hero
    self.still = still
  }
  // Use the same longitude for the terrain and cloud layers. The emission channel
  // carries the cloud mask into the surface shader, not a light source.
  private static let atmosphere = """
    #pragma body
    float3 land = _surface.diffuse.rgb;
    float cloud = clamp(float(_surface.emission.r), 0.0, 1.0);
    _surface.emission.rgb = float3(0.0);
    float ocean = smoothstep(0.01, 0.12, land.b - max(land.g, land.r));
    float3 surface = land * mix(float3(0.90, 0.94, 0.86), float3(0.87, 1.02, 1.06), ocean);
    _surface.diffuse.rgb = surface + (1.0 - surface) * (0.14 * cloud);
    """

  func makeNSView(context: Context) -> SCNView {
    let view = PlanetSurface()
    let scene = SCNScene()
    view.backgroundColor = .clear
    scene.background.contents = NSColor.clear
    let ball = SCNSphere(radius: 1)
    // The 87-point Status sun moves under two points per second at its equator.
    // Keep its rendering cost low while measuring GPU usage.
    ball.segmentCount = name == "sun" ? 64 : 128
    ball.firstMaterial?.diffuse.contents = Bundle.main.url(forResource: name, withExtension: "jpg")
    ball.firstMaterial?.lightingModel = name == "sun" ? .constant : .lambert
    if name == "earth_daymap" && (hero || still) {
      if let clouds = Bundle.main.url(forResource: "earth_clouds", withExtension: "jpg") {
        ball.firstMaterial?.emission.contents = clouds
        ball.firstMaterial?.shaderModifiers = [.surface: Self.atmosphere]
      }
    }
    if hero && name == "mercury" {
      // Accentuate local relief in our map under grazing light.
      ball.firstMaterial?.shaderModifiers = [
        .surface: """
        #pragma body
        float albedo = _surface.diffuse.g;
        float slope = dfdx(albedo) * 1.45 + dfdy(albedo) * 0.5;
        _surface.diffuse.rgb *= clamp(1.0 + 1.65 * slope, 0.70, 1.38);
        """
      ]
    }
    if name == "mercury" || name == "mars" {
      ball.firstMaterial?.multiply.contents =
        name == "mars"
        ? NSColor(red: 0.95, green: 0.65, blue: 0.48, alpha: 1)
        : NSColor(red: 1, green: 0.97, blue: 0.94, alpha: 1)
    }
    let globe = SCNNode(geometry: ball)
    globe.eulerAngles.y = name == "earth_daymap" ? (still ? 0.15 : 0.30) : 0
    if name == "earth_daymap" { globe.eulerAngles.z = -0.15 }
    if name == "moon" {
      globe.eulerAngles.z = 0.21
      ball.firstMaterial?.multiply.contents = NSColor(red: 1, green: 0.98, blue: 0.91, alpha: 1)
    }
    scene.rootNode.addChildNode(globe)
    globe.name = "planet"
    globe.isPaused = !InterfaceMotion(reduced: reduced).rotating(still: still)
    let period: TimeInterval
    switch (hero, name) {
    case (true, "earth_daymap"): period = 18
    case (true, "moon"): period = 37
    case (true, "mercury"): period = 36
    default: period = 145
    }
    globe.runAction(.repeatForever(.rotateBy(x: 0, y: 2 * .pi, z: 0, duration: period)))
    let camera = SCNNode()
    camera.camera = SCNCamera()
    if (hero || still) && ["earth_daymap", "moon", "mercury"].contains(name) {
      // Match the apparent disk diameter while bringing the near hemisphere forward.
      let distance = name == "earth_daymap" ? 3.35 : 4.6
      camera.position.z = distance
      camera.camera?.fieldOfView = 360 / .pi * atan(1.02 / sqrt(distance * distance - 1))
    } else {
      camera.camera?.usesOrthographicProjection = true
      camera.camera?.orthographicScale = 1.02
      camera.position.z = 4
    }
    scene.rootNode.addChildNode(camera)
    for type in [SCNLight.LightType.ambient, .directional] {
      let node = SCNNode()
      let light = SCNLight()
      node.light = light
      light.type = type
      if name == "moon" || name == "mercury" {
        light.intensity = type == .ambient ? 610 : (name == "moon" ? 1180 : 935)
      } else {
        light.intensity =
          name == "earth_daymap" ? (type == .ambient ? 1210 : 1150) : (type == .ambient ? 790 : 600)
      }
      node.eulerAngles = SCNVector3(-0.22, -0.62, 0)
      scene.rootNode.addChildNode(node)
    }
    view.setAccessibilityElement(false)
    view.scene = scene
    view.pointOfView = camera
    view.preferredFramesPerSecond = name == "sun" ? 12 : hero ? 30 : 24
    view.antialiasingMode = .multisampling4X
    return view
  }
  func updateNSView(_ view: SCNView, context: Context) {
    view.scene?.rootNode.childNode(withName: "planet", recursively: false)?.isPaused = !InterfaceMotion(reduced: reduced).rotating(still: still)
  }
}
struct Pill: ButtonStyle {
  var hero = false
  var compact = false
  var height: CGFloat = 46
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 15, weight: .semibold)).foregroundStyle(.black).frame(
      minWidth: 196, minHeight: compact ? 40 : height
    ).padding(.horizontal, 20).background(.white, in: Capsule()).opacity(
      configuration.isPressed ? 0.65 : 1
    ).shadow(color: .white.opacity(hero || compact ? 0 : 0.08), radius: 18)
  }
}
extension Color {
  init(rgb: Int) {
    self.init(
      red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }
}
// Keep the native title stable for window lifecycle and menu-bar commands.
// VoiceOver and the window chooser should identify the active section.
private struct SectionWindowTitle: NSViewRepresentable {
  let title: String
  final class Anchor: NSView {
    var section = "" {
      didSet { if section != oldValue { applyTitle() } }
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      applyTitle()
    }
    private func applyTitle() {
      guard let window, !section.isEmpty else { return }
      window.setAccessibilityTitle(section)
      NSAccessibility.post(element: window, notification: .titleChanged)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  func makeNSView(context: Context) -> Anchor { Anchor() }
  func updateNSView(_ view: Anchor, context: Context) { view.section = title }
}

let appWindowName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Lykos"
let tabs = ["Clean", "Apps", "Optimize", "Analyze", "Status"]
// Multiple windows can have independent operations. Ending one must not
// allow the app to quit while another is still applying changes.
@MainActor enum ActiveOperations {
  private static var active = Set<UUID>()
  static var isBusy: Bool { !active.isEmpty }
  static func begin() -> UUID {
    let token = UUID()
    active.insert(token)
    return token
  }
  private static var packageOperation: UUID?
  static func beginPackageChange() -> UUID? {
    guard packageOperation == nil else { return nil }
    let token = begin()
    packageOperation = token
    return token
  }
  static func finish(_ token: UUID) {
    if packageOperation == token { packageOperation = nil }
    active.remove(token)
  }
}

class Delegate: NSObject, NSApplicationDelegate {
  func applicationWillFinishLaunching(_ notification: Notification) {
    ActivityAlerts.shared.configureNotifications()
    UserDefaults.standard.register(defaults: MetricLayout.launchDefaults)
    UserDefaults.standard.register(defaults: ["menuBar": true, "cleanMinutes": 2])
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    Task { @MainActor in
      for session in [ControlSession.fan, ControlSession.wifi] where session.needsVerification {
        await session.verifyRestoration()
      }
    }
    RemnantAlerts.shared.startIfEnabled()
    ActivityAlerts.shared.refresh()
    FinderCut.shared.configure(UserDefaults.standard.bool(forKey: "finderCut"))
    DisplayTools.shared.setMedia(UserDefaults.standard.bool(forKey: "displayKeys"))
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshDesktopAccess),
      name: NSApplication.didBecomeActiveNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(windowClosing(_:)), name: NSWindow.willCloseNotification,
      object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(windowOpening(_:)), name: NSWindow.didBecomeMainNotification,
      object: nil)
    NSApp.activate(ignoringOtherApps: true)
    for w in NSApp.windows where w.canBecomeMain { w.isMovableByWindowBackground = true }
  }
  @MainActor @objc func refreshDesktopAccess() {
    FinderCut.shared.configure(UserDefaults.standard.bool(forKey: "finderCut"))
    DisplayTools.shared.setMedia(UserDefaults.standard.bool(forKey: "displayKeys"))
  }
  func applicationWillTerminate(_ notification: Notification) {
    MenuController.shared.stopAwake()
    SpeedCheck.shared.cancel()
    TrafficModel.shared.finishSaving()
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if ActiveOperations.isBusy {
      let alert = NSAlert()
      alert.messageText = localized("Wait for the current operation to finish before quitting.")
      alert.addButton(withTitle: localized("OK"))
      alert.runModal()
      return .terminateCancel
    }
    let sessions = [ControlSession.fan, ControlSession.wifi].filter { $0.requiresCheckAtQuit }
    SpeedCheck.shared.cancel()
    guard !sessions.isEmpty || SpeedCheck.shared.awaitingExit else { return .terminateNow }
    sessions.forEach { $0.stop() }
    Task { @MainActor in
      for _ in 0..<60 {
        if !SpeedCheck.shared.awaitingExit && sessions.allSatisfy({ $0.mode == nil }) { break }
        try? await Task.sleep(for: .milliseconds(200))
      }
      for session in sessions { await session.verifyRestoration() }
      let safe = sessions.allSatisfy { !$0.requiresCheckAtQuit }
      if !safe {
        let alert = NSAlert()
        alert.messageText = "Restoration unconfirmed"
        alert.informativeText = "Check automatic fan mode and Wi-Fi before quitting."
        alert.addButton(withTitle: "Stay open")
        alert.addButton(withTitle: "Quit anyway")
        sender.reply(toApplicationShouldTerminate: alert.runModal() == .alertSecondButtonReturn)
      } else {
        sender.reply(toApplicationShouldTerminate: true)
      }
    }
    return .terminateLater
  }
  @objc func windowClosing(_ notification: Notification) {
    guard let window = notification.object as? NSWindow, window.canBecomeMain,
      window.title == appWindowName, UserDefaults.standard.bool(forKey: "menuBar"),
      UserDefaults.standard.bool(forKey: "hideDock")
    else { return }
    NSApp.setActivationPolicy(.accessory)
  }
  @objc func windowOpening(_ notification: Notification) {
    guard let window = notification.object as? NSWindow, window.title == appWindowName,
      NSApp.activationPolicy() == .accessory
    else { return }
    NSApp.setActivationPolicy(.regular)
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    !UserDefaults.standard.bool(forKey: "menuBar")
  }
}
#if !TESTING
  @main struct Lykos: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject var tools = ToolState()
    var body: some Scene {
      Window(Text(verbatim: appWindowName), id: "main") {
        Root(tools: tools).focusEffectDisabled().preferredColorScheme(.dark).environment(\.locale, Language.locale)
      }
      .windowStyle(.hiddenTitleBar).defaultSize(width: 1200, height: 772)
      .commands {
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .appInfo) {
          Button(localized("About Lykos")) { MenuController.shared.perform(.about) }
          Button(localized("Check for Updates")) { MenuController.shared.perform(.updates) }
        }
        CommandGroup(replacing: .appTermination) {
          Button(localized("Quit Lykos")) {
            if UserDefaults.standard.bool(forKey: "menuBar")
              && UserDefaults.standard.bool(forKey: "closeOnQuit"),
              let window = NSApp.windows.first(where: { $0.title == appWindowName && $0.isVisible })
            {
              window.performClose(nil)
            } else {
              NSApp.terminate(nil)
            }
          }.keyboardShortcut("q")
        }
        CommandGroup(replacing: .appSettings) {
          Button(localized("Settings") + "…") {
            if tools.more { tools.panel = .settings } else { tools.run(.settings) }
          }.keyboardShortcut(",")
        }
        CommandGroup(after: .toolbar) {
          Button(localized("Refresh")) {
            if !tools.more && tools.panel == nil { tools.route = "Refresh" }
          }.keyboardShortcut("r")
          Divider()
          ForEach(tabs.indices, id: \.self) { n in
            Button(localized(tabs[n])) {
              if !tools.more && tools.panel == nil { tools.route = tabs[n] }
            }.keyboardShortcut(
              KeyEquivalent(Character(String(n + 1))))
          }
          Button(localized("Show Previous Tab")) {
            if !tools.more && tools.panel == nil { tools.route = "Previous" }
          }
          .keyboardShortcut("[", modifiers: [.command, .shift])
          Button(localized("Show Next Tab")) {
            if !tools.more && tools.panel == nil { tools.route = "Next" }
          }
          .keyboardShortcut("]", modifiers: [.command, .shift])
        }
        CommandMenu(localized("Tools")) {
          ForEach(Utility.allCases.prefix(7), id: \.self) { item in
            Button(localized(item.rawValue)) { tools.run(item) }
          }
        }
      }
    }
  }
#endif
struct Root: View {
  @ObservedObject private var simulation = DryRun.shared
  private var scanning: Bool {
    [clean, ai, disk, uninstallStore, startupStore, updateStore].contains { $0.busy || $0.removing }
      || jobs.running || tools.awake != nil
  }
  @Environment(\.accessibilityReduceMotion) private var reduced
  @FocusState private var navigationFocus: Int?
  private var motion: InterfaceMotion { InterfaceMotion(reduced: reduced) }
  private var obstructed: Bool {
    appFilter != nil || tools.inspection != nil || tools.more || tools.panel != nil
      || !tools.failure.isEmpty || NSApp.keyWindow?.attachedSheet != nil
  }
  private var reviewing: Bool {
    maintenance || (tab == 0 && (showAI ? ai.review : clean.review))
  }
  @Environment(\.openWindow) private var openWindow
  @SessionSetting("menuBar") var menuBar = true
  @State private var tab = 0
  @SessionSetting("diskBannerDismissed") var dismissed = false
  @State private var accessState = DiskAccess.probe()
  @ObservedObject var tools: ToolState
  @State private var statusRevision = 0
  @StateObject private var statusCache = DashboardCache()
  @StateObject var clean = Store(summaryKind: .clean)
  @StateObject private var uninstallStore = Store()
  @StateObject private var startupStore = Store()
  @StateObject private var updateStore = Store()
  var apps: Store {
    appMode == "Startup" ? startupStore : appMode == "Updates" ? updateStore : uninstallStore
  }
  @StateObject var disk = Store()
  @State private var enteredAnalyze = false
  @State private var diskExitRequest = 0
  @StateObject var ai = Store(summaryKind: .ai)
  @SessionSetting("lastCleanWasAI") private var preferAI = false
  var showAI: Bool { tab == 0 && preferAI }
  @State private var hasUpdateSelection = false
  @State private var appFilter: SettingsMenu?
  // The search belongs to this window. Each Apps section retains its own filter.
  @State private var appsQuery = ""
  @State private var appsSearching = false
  @State private var appsFilters = [String: String]()
  @SessionSetting("lastAppsSection") private var appMode = "Uninstall"
  @State private var maintenance = false
  @StateObject var jobs = MaintenanceState()
  private func permissionBar(_ i: Int) -> some View {
    HStack {
      Text("Enable disk access so Lykos can clean more thoroughly and free up more space.")
      Spacer()
      Button("Dismiss") { dismissed = true }.padding(.trailing, 12)
      Button(action: openDiskSettings) {
        Text("Open System Settings").fontWeight(.semibold)
          .padding(.horizontal, 16).frame(minHeight: 28)
          .background(.white.opacity(0.07), in: Capsule()).contentShape(Capsule())
      }
    }
    .font(.system(size: 12, weight: .regular)).padding(.horizontal, 16).frame(height: 44)
    .foregroundStyle(.white.opacity(0.82))
    .background(
      Color(rgb: [0x212838, 0x2e1e21, 0x2b2729, 0x36221c, 0x392e22, 0x1e282d][i])
        .opacity(i == 3 || i == 4 ? 0.74 : 0.94), in: RoundedRectangle(cornerRadius: 12)
    )
    .background {
      if i == 1 || i == 3 || i == 4 {
        RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial)
      }
    }
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.045)))
    .padding(
      .horizontal, 24
    ).padding(.bottom, 16)
  }
  private var appsResults: some View {
    let section = appMode
    let selectedFilter = Binding<String>(
      get: { appsFilters[section] ?? "All" },
      set: { appsFilters[section] = $0 })
    return Results(
      store: apps, mode: $appMode, banner: !dismissed && accessState.suggestSettings,
      hasUpdateSelection: $hasUpdateSelection, query: $appsQuery, searching: $appsSearching,
      filter: selectedFilter, appFilter: $appFilter
    ).id(section).task(id: section) {
      if !apps.busy && !apps.scanned { apps.scan(section) }
    }
  }
  private var headerColor: Color {
    Color(rgb: [0x263354, 0x401d1c, 0x3c3735, 0x502e18, 0x4e3d16, 0x1d353b][showAI ? 5 : tab])
  }
  @ViewBuilder private var workspace: some View {
    let bottom = [0x1e2337, 0x2b191b, 0x292628, 0x352119, 0x302617, 0x1a252b]
    let i = showAI ? 5 : tab
    VStack(spacing: 12) {
      if maintenance && tab == 2 && !showAI {
        Maintenance(state: jobs, back: { maintenance = false })
      } else if (showAI && ai.review) || (!showAI && tab == 0 && clean.review) {
        if showAI { AIReview(store: ai) } else { CleanupReview(store: clean) }
      } else {
        NavigationStrip(tab: $tab, navigationFocus: $navigationFocus, obstructed: obstructed) {
          tools.more.toggle()
        }
        Group {
          switch tab {
          case 0:
            Hero(
              store: showAI ? ai : clean, kind: showAI ? 5 : 0,
              action: {
                if showAI { ai.openCleanup(.ai) } else { clean.openCleanup(.clean) }
              }, secondary: { preferAI.toggle() })
          case 1:
            appsResults
          case 2:
            Hero(
              store: clean, kind: 2, action: { maintenance = true }, secondary: {},
              completed: jobs.report.count, needsReview: jobs.needsReview, running: jobs.running,
              interrupted: jobs.interrupted)
          case 3:
            if disk.busy || disk.scanned {
              Explorer(
                store: disk, bannerVisible: !dismissed && accessState.suggestSettings, exitRequest: diskExitRequest,
                reviewClean: {
                  guard !clean.busy, !clean.removing else { return }
                  navigate("Cleaned")
                  clean.reviewState.sections.insert("Developer Tools")
                },
                outerEscape: {
                  if tools.more {
                    tools.more = false
                    return true
                  }
                  if tools.panel != nil || appFilter != nil || !tools.failure.isEmpty {
                    return false
                  }
                  return nil
                }
              )
            } else {
              Hero(
                store: disk, kind: 3, action: { disk.scan("Analyze", URL(fileURLWithPath: "/")) },
                secondary: { chooseFolder(disk) }
              )
              .onAppear {
                guard !enteredAnalyze else { return }
                enteredAnalyze = true
                if UserDefaults.standard.bool(forKey: "resumeAnalyzeApplications") {
                  disk.scan("Analyze", URL(fileURLWithPath: "/Applications"))
                }
              }
            }
          default:
            Dashboard(
              bannerVisible: !dismissed && accessState.suggestSettings, cache: statusCache,
              inspected: $tools.inspection
            ).id(
              statusRevision)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(
            .bottom,
            (!dismissed && accessState.suggestSettings && tab == 3 && disk.mapView && disk.selection.isEmpty)
              ? 52 : 0)
      }
    }.overlay(alignment: .bottom) {
      if !dismissed && accessState.suggestSettings
        && !(tab == 1 && (!apps.selection.isEmpty || hasUpdateSelection))
        && !(tab == 0 && (showAI ? ai.review : clean.review)) && !(tab == 2 && maintenance)
        && !(tab == 3 && !disk.selection.isEmpty)
      {
        permissionBar(i)
      }
    }.frame(minWidth: 960, minHeight: 620)
      .background(
        LinearGradient(
          colors: [headerColor, Color(rgb: bottom[i]), Color(rgb: bottom[i])],
          startPoint: .top, endPoint: .bottom
        ).ignoresSafeArea()
      )
      .ignoresSafeArea(.container, edges: .top).buttonStyle(.plain).foregroundStyle(.white)
      .modifier(ProcessInspectorOverlay(inspection: $tools.inspection))
      .modifier(SettingsOverlay(menu: $appFilter))
      .disabled(tools.panel != nil || tools.more)
      .allowsHitTesting(tools.panel == nil && !tools.more)
      .accessibilityHidden(tools.panel != nil || tools.more)
      // Keep the full-window blur out of the animated transaction.
      .blur(radius: tools.panel == nil || reduced ? 0 : 75)
      .animation(nil, value: tools.panel)
      .opacity(tools.panel == nil ? 1 : 0.25)
      .background {
        if tools.panel != nil {
          LinearGradient(
            colors: [headerColor, Color(rgb: bottom[i])],
            startPoint: .top, endPoint: .bottom
          ).ignoresSafeArea()
        }
      }
  }
  @ViewBuilder private var toolOverlay: some View {
    if let tool = tools.panel {
      ZStack {
        Color.black.opacity(0.03).onTapGesture { tools.close() }
        if tool == .about {
          AboutPanel(tools: tools)
        } else if tool == .doctor {
          DoctorPanel(tools: tools)
        } else {
          ToolPanel(tool: tool, tools: tools).id(tool).padding(.vertical, 20)
        }
      }.ignoresSafeArea().disabled(tools.more).allowsHitTesting(!tools.more).accessibilityHidden(tools.more)
    }
  }
  @ViewBuilder private var moreOverlay: some View {
    if tools.more {
      GeometryReader { g in
        Button {
          tools.more = false
        } label: {
          Color.black.opacity(0.001).contentShape(Rectangle())
        }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityHidden(true)
          .focusable(false)
        UtilityMenu(tools: tools).position(x: g.size.width / 2 - 134.5, y: 226.5)
      }.ignoresSafeArea()
    }
  }
  private var layeredContent: some View {
    workspace.overlay { toolOverlay }.overlay { moreOverlay }.buttonStyle(.plain)
      .animation(reduced ? nil : .easeOut(duration: motion.menu), value: tools.more)
      .animation(reduced ? nil : .easeOut(duration: motion.panel), value: tools.panel)
      .alert(
        "Lykos",
        isPresented: Binding(get: { !tools.failure.isEmpty }, set: { _ in tools.failure = "" })
      ) {
        Button("OK") {}
      } message: {
        Text(tools.failure)
      }
  }
  var body: some View {
    VStack(spacing: 0) {
      DryRunHeader(enabled: simulation.enabled, busy: scanning).background(headerColor)
      layeredContent
    }
    .ignoresSafeArea(.container, edges: .top)
    .background(SectionWindowTitle(title: localized(tabs[tab])))
    .environment(\.dryRunBusy, scanning)
    .environment(\.diskAccess, accessState)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      accessState = DiskAccess.probe()
    }
    .onChange(of: menuBar, initial: true) {
      MenuController.shared.configure(tools, enabled: menuBar)
    }
    .onAppear {
      if Shortcut.shared.show == nil {
        let open = openWindow
        Shortcut.shared.show = {
          NSApp.setActivationPolicy(.regular)
          open(id: "main")
          NSApp.activate(ignoringOtherApps: true)
        }
        for action in HotAction.allCases
        where !Shortcut.shared.change(
          UserDefaults.standard.string(forKey: action.preference) ?? "Off", action: action)
        {
          if !DryRun.active { UserDefaults.standard.set("Off", forKey: action.preference) }
          tools.failure = localized(
            "The saved shortcut is unavailable. Choose another in Settings.")
        }
      }
    }
    .onChange(of: tools.more) { _, open in
      if !open && !obstructed && !reviewing && tools.route == nil && NSApp.keyWindow?.title == appWindowName {
        navigationFocus = -1
      }
    }
    .onChange(of: tab) {
      if let focus = navigationFocus, focus >= 0 { navigationFocus = tab }
      appFilter = nil
      if tab != 4 { tools.inspection = nil }
    }
    .onChange(of: tools.route) { _, route in navigate(route) }
    .onExitCommand(perform: dismissOverlay)
    .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
      guard let next = InterfaceNavigation.tab(from: tab, key: press.key, modifiers: press.modifiers,
        obstructed: obstructed, editing: NSApp.keyWindow?.firstResponder is NSTextView,
        reviewing: reviewing) else { return .ignored }
      tab = next
      return .handled
    }
  }
  private func navigate(_ route: String?) {
    guard let route else { return }
    tools.route = nil
    if tabs.contains(route) || ["Refresh", "Next", "Previous"].contains(route) {
      guard !obstructed else { return }
    }
    tools.close()
    if route == "Refresh" {
      switch tab {
      case 0: if showAI { ai.scan("AI") } else { clean.scan("Clean", openReview: true) }
      case 1: apps.scan(appMode)
      case 3: disk.scan("Analyze", disk.folder)
      case 4: statusRevision += 1
      default: break
      }
      return
    }
    clean.review = false
    ai.review = false
    maintenance = false
    if route == "Cleaned" {
      preferAI = false
      tab = 0
      if !clean.busy && !clean.removing { clean.openCleanup(.clean) }
      return
    }
    if route == "Uninstalled" {
      appMode = "Uninstall"
      tab = 1
      return
    }
    if route == "AI" {
      openAI()
      return
    }
    tab = tabs.firstIndex(of: route) ?? (tab + (route == "Next" ? 1 : 4)) % 5
  }
  private func dismissOverlay() {
    if appFilter != nil {
      appFilter = nil
    } else if tools.more {
      tools.more = false
    } else if tools.panel != nil {
      tools.close()
    } else if tab == 3 {
      diskExitRequest &+= 1
    } else if showAI && ai.review {
      ai.review = false
    } else if tab == 0 && clean.review {
      clean.review = false
    } else if showAI {
      preferAI = false
    } else if !jobs.running {
      maintenance = false
    }
  }
  func openAI() {
    preferAI = true
    tab = 0
  }
}
struct Hero: View {
  @Environment(\.diskAccess) private var diskAccess
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var motion: InterfaceMotion { InterfaceMotion(reduced: reduceMotion) }
  @State private var swapping = false
  @State private var transitionID = 0

  private var scanTitle: String {
    guard kind == 0 else { return localized("Scanning your Mac") }
    let bytes = store.cleanBytes
    return localized("Scanning") + (bytes > 0 ? " · " + cleanSize(bytes) : "")
  }

  private func orbit(_ name: String, primary: Bool, diameter: CGFloat, size: CGSize) -> some View {
    let earth = name == "earth_daymap"
    let x = primary ? 0.5 : (earth ? 0.217 : 0.783)
    let y = primary ? 0.364 : (earth ? 0.675 : 0.12)
    return Globe(name, hero: true, still: !primary)
      .frame(width: diameter, height: diameter)
      .contrast(earth ? 1 : 1.12).saturation(earth ? 1.06 : 1)
      .scaleEffect(primary ? 1 : (moonHovered && !earth ? 42 : 40) / diameter)
      .position(x: size.width * x, y: size.height * y)
      .animation(reduceMotion ? nil : .easeInOut(duration: motion.orbit), value: primary)
      .allowsHitTesting(false).accessibilityHidden(true)
  }

  @State private var moonHovered = false
  @SessionSetting("showMoon") var moon = true
  @ObservedObject var store: Store
  let kind: Int, action: () -> Void, secondary: () -> Void
  var completed = 0
  var needsReview = false
  var running = false
  var interrupted = false
  var body: some View {
    GeometryReader { geo in
      let d = min(248, geo.size.height * 0.368)
      let scanning = (kind == 0 || kind == 5) && store.busy
      let saved = (kind == 0 || kind == 5) && !store.scanned ? store.previousScan : nil
      let ready = (kind == 0 || kind == 5) && (store.scanned || saved != nil)
      ZStack {
        if kind == 0 || kind == 5 {
          orbit("earth_daymap", primary: kind == 0, diameter: d, size: geo.size)
            .opacity(kind == 5 && scanning ? 0 : 1)
          if moon || kind == 5 {
            orbit("moon", primary: kind == 5, diameter: d, size: geo.size)
              .opacity(kind == 0 && scanning ? 0 : 1)
          }
        } else {
          Globe(kind == 2 ? "mercury" : "jupiter", hero: true)
            .id(kind).frame(width: d, height: d).contrast(kind == 2 ? 1.45 : 1)
            .position(x: geo.size.width / 2, y: geo.size.height * 0.364)
        }
        if !scanning && ((kind == 0 && moon) || kind == 5) {
          Button {
            moonHovered = false
            if !reduceMotion {
              swapping = true
              transitionID += 1
            }
            secondary()
          } label: {
            Color.clear.frame(width: 52, height: 52).contentShape(Rectangle())
          }.accessibilityLabel(Text(localized(kind == 0 ? "AI tool data, open AI Tool Cleanup & Care" : "Back to Clean")))
            .keyboardShortcut(kind == 5 ? .cancelAction : nil)
            .focusEffectDisabled()
            .onHover { moonHovered = $0 }
            .overlay(alignment: .top) {
              if kind == 0 {
                Text(localized("AI Tool Cleanup & Care"))
                  .font(.system(size: 11, weight: .regular)).fixedSize()
                  .offset(y: 54).allowsHitTesting(false).opacity(moonHovered ? 0.82 : 0)
              }
            }.position(
              x: geo.size.width * (kind == 0 ? 0.783 : 0.217),
              y: geo.size.height * (kind == 0 ? 0.12 : 0.675))
        }
        VStack(spacing: ready ? 4 : 20) {
          if kind == 2 && completed > 0 {
            Text(
              localized(
                running
                  ? "Running maintenance"
                  : interrupted
                    ? "Maintenance stopped"
                    : needsReview ? "Maintenance needs attention" : "Maintenance complete"
              )
            ).font(.system(size: 28, weight: .bold))
            Button(
              completed == 1
                ? localized("Review 1 maintenance task")
                : localized("Review {value} maintenance tasks", String(completed)),
              action: action
            ).foregroundStyle(
              .secondary)
          } else if scanning || ready {
            VStack(spacing: 12) {
              Text(
                scanning
                  ? scanTitle
                  : localized(
                    "{value} found",
                    size(
                      saved?.bytes ?? ScanSummary(kind == 5 ? .ai : .clean, rows: store.rows).bytes)
                  )
              ).font(
                .system(size: 28, weight: .bold, design: .rounded)
              ).foregroundStyle(.white.opacity(0.93)).accessibilityAddTraits(.isHeader)
              if scanning {
                if kind == 0 {
                  HStack(spacing: 5) {
                    Circle().fill(.blue).frame(width: 4, height: 4)
                    Text(verbatim: store.progress).lineLimit(1).truncationMode(.middle)
                  }.font(.system(size: 12)).foregroundStyle(.white.opacity(0.76))
                    .frame(maxWidth: 350)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(localized("Scanning your Mac") + ", " + store.progress)
                } else {
                  Text(store.progress).lineLimit(1).truncationMode(.middle).frame(width: 520)
                    .foregroundStyle(.secondary)
                }
              } else {
                HStack(spacing: kind == 0 ? 3 : 5) {
                  if let sources = saved?.aiSources, kind == 5 {
                    Text(sources.label).foregroundStyle(.white.opacity(0.75))
                  } else if kind == 0
                    && (store.rows.contains(where: { $0.partial })
                      || diskAccess.suggestSettings)
                  {
                    Text("Some caches were skipped").fontWeight(.regular).foregroundStyle(
                      .white.opacity(0.72)
                    ).padding(.trailing, 5)
                    Text("·").foregroundStyle(.secondary)
                  } else if let saved {
                    Text(
                      "Last scan " + saved.date.formatted(.relative(presentation: .named))
                        + " · Files rechecked on review ·"
                    )
                    .foregroundStyle(.secondary)
                  } else if kind == 5 {
                    Text(AIReviewGroup.summary(store.rows)).foregroundStyle(
                      .secondary)
                  } else {
                    Text(
                      "\(store.rows.count) items in \(Set(store.rows.map(\.category)).count) categories  ·"
                    ).foregroundStyle(.secondary)
                  }
                  Button("Scan again") { store.scan(kind == 5 ? "AI" : "Clean", openReview: true) }
                    .foregroundStyle(
                      kind == 5 ? Color.white.opacity(0.8) : Color(rgb: 0x80afd5))
                }.font(.system(size: kind == 0 ? 12 : 12.5, weight: .medium))
                  .offset(y: 1).opacity(0.91)
              }
            }
          } else {
            Text(
              localized(
                kind == 0
                  ? "Mountain rain washes old dust away.\nThe ebbing tide leaves all things new."
                  : kind == 5
                    ? "Moonlight spills across the tide.\nA quieter workspace waits."
                    : kind == 2
                      ? "Closest to the sun, swiftest in flight.\nThe lightest touch, and nothing stalls."
                      : "A giant turns beneath its clouds.\nSee what fills your disk."
              )
            ).font(.system(size: 15, design: .serif)).tracking(0.04).lineSpacing(4)
              .multilineTextAlignment(.center)
              .opacity(0.76).offset(y: -8)
          }
          let primary = Button(
            localized(
              scanning
                ? "Cancel"
                : ready
                  ? "Review results"
                  : completed > 0
                    ? "Optimize details"
                    : kind == 0
                      ? "Scan your Mac"
                      : kind == 5 ? "Scan AI data" : kind == 3 ? "Map your disk" : tabs[kind]
            )
          ) {
            if scanning { store.stop() } else { action() }
          }.buttonStyle(Pill(hero: true, height: kind == 2 || ready ? 47 : 46))
            .offset(y: ready ? 1 : 0)
            .help(
              saved.map {
                "Last scan " + $0.date.formatted(.relative(presentation: .named))
                  + " · Files rechecked on review"
              } ?? ""
            )
          if saved != nil && !scanning {
            primary.contextMenu { Button("Forget last scan") { store.forgetScan() } }
          } else {
            primary
          }
          if kind == 3 {
            HStack(spacing: 18) {
              Button("Applications") {
                store.scan("Analyze", URL(fileURLWithPath: "/Applications"))
              }
              Button("Choose folder…", action: secondary)
            }
          }
        }.position(x: geo.size.width / 2, y: geo.size.height * (ready ? 0.723 : 0.745))
          // Opacity and pointer hit testing alone leave invisible actions discoverable to AX.
          .opacity(swapping ? 0 : 1).allowsHitTesting(!swapping)
          .disabled(swapping).accessibilityHidden(swapping)
          .task(id: transitionID) {
            guard swapping else { return }
            try? await Task.sleep(for: .seconds(motion.delay))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: motion.reveal)) { swapping = false }
          }
          .onChange(of: reduceMotion) { _, reduced in
            if reduced { swapping = false; transitionID += 1 }
          }
      }
    }
  }
}

func openDiskSettings() {
  NSWorkspace.shared.open(
    URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
}
