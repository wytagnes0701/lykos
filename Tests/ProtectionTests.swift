import IOKit.ps
import SwiftUI

enum ProtectionTests {
  @MainActor static func run() throws {
    checkProcessEvidence()
    checkAwake()
    print("PASS Awake mock — hot switch, countdown, termination, stale callbacks and low battery")
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    defer { try? fm.removeItem(at: root) }
    let file = root.appendingPathComponent(".config/mole/whitelist")
    let source = MoleWhitelist(root: root)
    let local = ["/Local Only", "/Both"]
    let before = Exclusions.localPaths
    precondition(source.merged(with: local) == local)
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let text = """
    # saved paths
    ~/Library/Caches/My App/
    $HOME/Library/Caches/My App
    ${HOME}/Library/Logs/*.log
    /Both
    /Both
    /Absolute/Folder
    /Applications/Project?/Cache[12]
    FINDER_METADATA
    ../ignored
    /bad/../escape
    relative
    """
    try Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8).write(to: file, options: .atomic)
    try checkExclusionActions(source, file: file, local: local)
    let paths = source.merged(with: local)
    precondition(paths.count == 6 && paths.contains("/Local Only") && paths.contains("/Both"))
    for path in [root.path + "/Library/Caches/My App/entry", root.path + "/Library/Logs/a.log",
                 root.path + "/Library/Caches", "/Absolute", "/Applications/ProjectA/Cache1/test",
                 "/Applications/ProjectA", "/Both", "/Local Only"] {
      precondition(Exclusions.covers(path, in: paths), path)
    }
    precondition(!Exclusions.covers("/Absolute/Folder2", in: paths))
    precondition(!Exclusions.covers(root.path + "/Library/Logs/a.txt", in: paths))
    precondition(!Exclusions.covers("/Applications/ProjectA/Cache3", in: paths))
    precondition(Exclusions.covers("/private/var/folders/demo", in: ["/var/folders/demo"]))
    precondition(before == Exclusions.localPaths)
    print("PASS Whitelist mock — comments, aliases, duplicate paths, glob, ancestors and local preferences")

    try Data("/Replacement".utf8).write(to: file, options: .atomic)
    precondition(source.read() == ["/Replacement"])
    try Data().write(to: file)
    precondition(source.read().isEmpty)
    try Data([255]).write(to: file)
    precondition(source.read() == ["/"])
    try fm.removeItem(at: file)
    precondition(source.merged(with: local) == local)
    try fm.createDirectory(at: file, withIntermediateDirectories: false)
    precondition(source.read() == ["/"])
    print("PASS Reload mock — replacement, empty, malformed, removed and non-regular whitelist")

    let url = root.appendingPathComponent("sample")
    try Data("test".utf8).write(to: url)
    let cache = Item(url, "Application caches")!
    let system = Item(url, SystemClean.group)!
    func plan(_ item: Item, permanent: Bool) -> CleanupApproval {
      CleanupApproval(reviewed: [Store.ReviewedTarget(item)], permanent: permanent ? [item.id] : [],
        system: item.systemCleanup ? [item.id] : [], runtimes: [])
    }
    let trash = plan(cache, permanent: false)
    precondition(!trash.required)
    for operation in [plan(cache, permanent: true), plan(system, permanent: false)] {
      precondition(operation.required && operation.count == 1)
      precondition(!operation.permits(operation, acknowledged: false, exclusions: []))
      precondition(!operation.permits(trash, acknowledged: true, exclusions: []))
      precondition(!operation.permits(operation, acknowledged: true, exclusions: [root.path]))
      precondition(operation.permits(operation, acknowledged: true, exclusions: []))
    }
    let old = plan(cache, permanent: true)
    try Data("changed".utf8).write(to: url, options: .atomic)
    precondition(!old.permits(plan(Item(url, cache.group)!, permanent: true), acknowledged: true, exclusions: []))
    print("PASS Approval mock — Trash, cache, system, missing acknowledgement, new exclusions and stale file")
  }

  // Interactive acceptance fixture, never uses a real cleanup target.
  @MainActor static func dialog(system: Bool) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data("fixture".utf8).write(to: url)
    defer { try? fm.removeItem(at: url) }
    let item = Item(url, system ? SystemClean.group : "Application caches")!
    let model = Store(summaryKind: .clean)
    model.rows = [item]
    model.selection = [item.id]
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 540),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "Lykos isolated confirmation"
    var visible = true
    window.contentView = NSHostingView(rootView: Confirmation(store: model,
      visible: Binding(get: { visible }, set: { visible = $0 }), permanent: system ? [] : [item.id]))
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    let deadline = Date().addingTimeInterval(60)
    let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
      MainActor.assumeIsolated {
        if !visible || Date() > deadline {
          NSApp.stop(nil)
          if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(wake, atStart: true) }
        }
      }
    }
    app.run()
    timer.invalidate()
    precondition(!visible && !model.removing && item.matchesScan)
    window.orderOut(nil)
    print("PASS Confirmation UI fixture closed without removal")
  }
}

private extension ProtectionTests {
  static func checkProcessEvidence() {
    typealias Probe = SafetyValidator.Probe
    // Expected sets describe the historical Boolean return, including inverted gradleBusy.
    let idle: Set<Probe> = [.cleanRules, .simulator, .repairs, .ai, .cleanService, .noProcesses]
    let warning = Data("warning".utf8)
    let cases: [(ProcessEvidence, Set<Probe>)] = [
      (.init(.exit(1)), idle),
      (.init(.exit(0)), [.gradle]),
      (.init(.exit(2)), [.gradle]),
      (.init(.signal(1)), [.cleanRules, .simulator, .repairs]),
      (.init(.signal(9)), [.gradle]),
      (.init(.exit(1), output: Data("p123".utf8)), [.cleanService, .noProcesses]),
      (.init(.exit(1), diagnostics: warning), [.noProcesses]),
      (.init(.exit(1), output: Data([0xff]), diagnostics: warning), [.noProcesses]),
      (.init(.exit(1), complete: false), [.gradle]),
      (.init(.launchFailed("missing")), [.gradle]),
      (.init(.cancelled), [.gradle]),
      (.init(.timedOut), [.gradle])
    ]
    for (evidence, expected) in cases {
      for probe in Probe.allCases {
        precondition(SafetyValidator.legacyResult(probe, evidence) == expected.contains(probe))
      }
    }
    for probe in Probe.allCases {
      precondition(SafetyValidator.observe(probe, .init(.exit(0))) == .busy)
      precondition(SafetyValidator.observe(probe, .init(.exit(1))) == .idle)
      precondition(SafetyValidator.observe(probe, .init(.exit(2))) == .indeterminate)
    }
    print("PASS Evidence mock — five lsof and two pgrep policies, signal 1, stderr, incomplete and failed probes")
  }
}

private extension ProtectionTests {
  static func checkExclusionActions(_ source: MoleWhitelist, file: URL, local: [String]) throws {
    let imported = try Data(contentsOf: file)
    let before = Exclusions.localPaths
    let suite = "LykosExclusions-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("sentinel", forKey: "unrelated")
    defaults.set(local, forKey: "cleanupExclusions")

    let removed = ExclusionActions.toggling("/Both", in: local + ["/Both"])
    precondition(removed == ["/Local Only"])
    precondition(source.merged(with: removed).contains("/Both"))
    precondition(ExclusionActions.toggling("/Both", in: removed) == local)
    let paths: Set<String> = ["/Both", "/New"]
    let added = ExclusionActions.setting(paths, excluded: true, in: Set(local))
    precondition(added == ["/Both", "/New", "/Local Only"])
    precondition(ExclusionActions.setting([], excluded: false, in: added) == added)
    let cleared = ExclusionActions.setting(paths, excluded: false, in: added)
    precondition(cleared == Set(removed))
    precondition(defaults.stringArray(forKey: "cleanupExclusions") == local)
    defaults.set(cleared.sorted(), forKey: "cleanupExclusions")
    precondition(defaults.stringArray(forKey: "cleanupExclusions") == removed)
    precondition(defaults.string(forKey: "unrelated") == "sentinel")
    let after = try Data(contentsOf: file)
    precondition(imported == after && Exclusions.localPaths == before)
    print("PASS Exclusions mock — single, duplicate, partial group, removal, imported rules and isolated defaults")
  }
}

extension ProtectionTests {
  @MainActor static func checkAwake() {
    let suite = "AwakeTests-" + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    var now = 100.0, low = false, notices = 0, fail = false
    var started = [Process](), stopped = [Process]()
    var exits = [@MainActor (Process) -> Void]()
    let runtime = AwakeRuntime(defaults: prefs, now: { now }, launch: { task, exit in
      if fail { throw CocoaError(.fileNoSuchFile) }
      precondition(task.executableURL?.path == "/usr/bin/caffeinate")
      started.append(task)
      exits.append(exit)
    }, terminate: { stopped.append($0) }, lowBattery: { low }, notify: { notices += 1 })
    let tools = ToolState(awakeRuntime: runtime)
    let pid = String(getpid())
    precondition(AwakeDuration.options == [900, 1800, 3600, 7200, 14400, 28800, 43200, 0])
    prefs.set(900, forKey: "awakeSeconds")
    tools.run(.awake)
    precondition(started[0].arguments == ["-di", "-w", pid, "-t", "900"])
    tools.startAwake(seconds: 1800)
    tools.setAwakeMode(.both)
    precondition(started.count == 1 && stopped.isEmpty)
    now = 120
    tools.setAwakeMode(.screen)
    tools.setAwakeMode(.tasks)
    precondition(stopped.count == 1 && stopped[0] === started[0] && started.count == 1)
    now = 124
    exits[0](started[0])
    precondition(started[1].arguments == ["-i", "-w", pid, "-t", "876"])
    exits[0](started[0])
    precondition(tools.awake === started[1] && tools.awakeUntil == 1000)
    now = 999.5
    tools.setAwakeMode(.screen)
    exits[1](started[1])
    precondition(started[2].arguments == ["-d", "-w", pid, "-t", "1"])
    tools.setAwakeMode(.both)
    now = 1000
    exits[2](started[2])
    precondition(tools.awake == nil && tools.awakeUntil == nil && started.count == 3)
    tools.startAwake(seconds: 1800)
    precondition(started[3].arguments == ["-di", "-w", pid, "-t", "1800"])
    precondition(AwakeDuration.preferred(prefs) == 900)
    tools.setAwakeMode(.tasks)
    tools.stopAwake()
    tools.stopAwake()
    exits[3](started[3])
    precondition(stopped.count == 4 && started.count == 4 && tools.awake == nil)
    tools.startAwake(seconds: 0)
    tools.setAwakeMode(.both)
    exits[4](started[4])
    precondition(started[5].arguments == ["-di", "-w", pid] && tools.awakeUntil == nil)
    low = true
    tools.checkAwakeBattery()
    precondition(stopped.count == 5 && notices == 0)
    tools.setBatteryProtection(true)
    tools.checkAwakeBattery()
    precondition(stopped.count == 6 && stopped[5] === started[5] && notices == 1)
    exits[5](started[5])
    tools.run(.awake)
    precondition(started.count == 6 && notices == 2)
    low = false
    tools.run(.awake)
    precondition(started[6].arguments?.last == "900")
    low = true
    tools.checkAwakeBattery()
    exits[6](started[6])
    precondition(notices == 3 && stopped.count == 7 && tools.awake == nil)
    tools.setBatteryProtection(false)
    tools.startAwake(seconds: 0)
    tools.stopAwake()
    precondition(stopped.last === started[7])
    exits[7](started[7])
    fail = true
    tools.run(.awake)
    precondition(!tools.failure.isEmpty && tools.awake == nil && tools.awakeUntil == nil)

    var info: [String: Any] = [kIOPSTypeKey: kIOPSInternalBatteryType,
      kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue, kIOPSMaxCapacityKey: 200,
      kIOPSCurrentCapacityKey: 30]
    precondition(!InternalBattery.lowForAwake(info))
    info[kIOPSCurrentCapacityKey] = 29
    precondition(InternalBattery.lowForAwake(info))
    info[kIOPSPowerSourceStateKey] = kIOPSACPowerValue
    precondition(!InternalBattery.lowForAwake(info) && !InternalBattery.lowForAwake([:]))
  }
}
