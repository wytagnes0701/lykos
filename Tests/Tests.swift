import SwiftUI
import UserNotifications

@main struct Tests {
  @MainActor static func main() async throws {
    if CommandLine.arguments.contains("--dry-run-smoke") {
      precondition(DryRun.active && DryRun.shared.enabled)
      return
    }
    if CommandLine.arguments.dropFirst().first == "--mock-protection" {
      try ProtectionTests.run()
      return
    }
    if CommandLine.arguments.dropFirst().first == "--fixture-dialog" {
      try ProtectionTests.dialog(system: CommandLine.arguments.last == "system")
      return
    }
    if CommandLine.arguments.dropFirst().first == "--tab-appearance" {
      InterfaceTests.tabAppearance()
      return
    }
    if CommandLine.arguments.dropFirst().first == "--mock-interface" {
      InterfaceTests.run()
      return
    }
    if CommandLine.arguments.dropFirst().first == "--mock-network" {
      try await NetworkTests.run()
      return
    }
    if CommandLine.arguments.dropFirst().first == "--mock-hardware-startup" {
      try HardwareStartupTests.run()
      return
    }
    if CommandLine.arguments.dropFirst().first == "--mock-optimize-ai" {
      try OptimizeAITests.run()
      return
    }
    if CommandLine.arguments.dropFirst().first == "--mock-app-transactions" {
      try SyntheticHistory.run()
      try await AppTransactionTests.run()
      return
    }
    if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--package-acceptance" {
      try await SessionTests.packageAcceptance(URL(fileURLWithPath: CommandLine.arguments[2]))
      return
    }
    if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--interrupted-optimize" {
      guard let token = UUID(uuidString: CommandLine.arguments[2]) else { exit(2) }
      let defaults = UserDefaults(suiteName: "Lykos-Interrupted-" + token.uuidString)!
      let state = MaintenanceState(defaults: defaults)
      state.selected = [Job.startup, Job.windows, Job.images]
      await state.beginConfirmedRun(executable: { _ in true }) { job in
        if job.id == Job.startup { return (true, "fixture-only output") }
        if job.id == Job.windows { _exit(71) }
        preconditionFailure("No further jobs should be started")
      }?.value
      exit(3)
    }
    if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--read-traffic-fixture" {
      let archive = TrafficArchive(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
      let rows = try archive.load(now: Date().timeIntervalSince1970)
      if rows?.last?.apps["Relay"] != nil {
        for range in 1...4 {
          let summary = TrafficBucket.summary(rows!, range: range, now: Date().timeIntervalSince1970)
          precondition(summary.accounting.excess && !summary.accounting.partial)
          precondition(summary.apps.count == 3 && summary.accounting.measured ==
            Transfer(down: Double(range)*125, up: Double(range)*40))
        }
      } else {
        precondition(rows?.last?.apps["Example"] == Transfer(down: 300, up: 100))
        precondition(rows?.last?.accounting?.measured == Transfer(down: 355, up: 105))
      }
      return
    }
    if CommandLine.arguments == [CommandLine.arguments[0], "--release-local"] {
      try await SessionTests.localAcceptance()
      return
    }
    try await permissionChecks()
    try await systemCleanChecks()
    let firstOperation = ActiveOperations.begin()
    let secondOperation = ActiveOperations.begin()
    ActiveOperations.finish(firstOperation)
    ActiveOperations.finish(firstOperation)
    precondition(ActiveOperations.isBusy)
    ActiveOperations.finish(secondOperation)
    precondition(!ActiveOperations.isBusy)
    print("PASS — independent operations guard normal quit until all changes finish")
    let firstPackage = ActiveOperations.beginPackageChange()!
    precondition(ActiveOperations.beginPackageChange() == nil)
    ActiveOperations.finish(firstOperation)
    precondition(ActiveOperations.beginPackageChange() == nil && ActiveOperations.isBusy)
    ActiveOperations.finish(firstPackage)
    let replacement = ActiveOperations.beginPackageChange()!
    ActiveOperations.finish(firstPackage)
    precondition(ActiveOperations.beginPackageChange() == nil)
    ActiveOperations.finish(replacement)
    precondition(!ActiveOperations.isBusy)
    print("PASS — app and CLI package changes cannot overlap across windows")
    try await SessionTests.interruptedOptimize()
    try AITests.run()
    do {
      func menu(_ rows: [String], selected: Int = -1, disabled: Set<Int> = []) -> SettingsMenu {
        SettingsMenu(title: "Test", rows: rows, hints: [], selected: selected, characters: [],
          metric: false, disabledRows: disabled) { _ in preconditionFailure("navigation must not select") }
      }
      let options = ["A", "B", "C", "D"]
      let picker = menu(options, selected: 0, disabled: [1, 3])
      precondition(menu([]).nextEnabled(after: nil, step: 1) == nil)
      precondition(menu(options, disabled: [0, 1, 2, 3]).nextEnabled(after: nil, step: -1) == nil)
      precondition(menu(options).nextEnabled(after: nil, step: 1) == 0)
      precondition(menu(options).nextEnabled(after: nil, step: -1) == 3)
      precondition(picker.nextEnabled(after: nil, step: 1) == 2)
      precondition(picker.nextEnabled(after: 0, step: -1) == 2)
      precondition(picker.nextEnabled(after: 2, step: 1) == 0)
      print("PASS — Settings keyboard navigation wraps, skips disabled rows and tolerates empty menus")
    }
    do {
      let suite = UUID().uuidString
      let defaults = UserDefaults(suiteName: suite)!
      defer { defaults.removePersistentDomain(forName: suite) }
      let state = MaintenanceState(defaults: defaults)
      precondition(state.report.isEmpty && state.selected.isEmpty)
      precondition(Job.checks.isSubset(of: Set(Job.all.map(\.id))))
      precondition(
        Job.all.filter { Job.checks.contains($0.id) }.allSatisfy {
          $0.path != "/usr/bin/killall" && $0.id != Job.compact && $0.id != Job.purge
            && $0.id != Job.registrations
        })
      precondition(Job.checks.contains(Job.permissions) && !Job.checks.contains(Job.periodic))
      precondition(state.listed.contains { $0.id == Job.periodic })
      precondition(state.available.contains { $0.id == Job.periodic } == fm.isExecutableFile(atPath: "/usr/sbin/periodic"))
      let testHome = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try fm.createDirectory(at: testHome, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: testHome) }
      precondition(Job.checkPermissions(testHome).0)
      precondition(!Job.checkPermissions(testHome, uid: getuid() &+ 1).0)
      precondition(!Job.checkPermissions(testHome.appendingPathComponent("missing")).0)
      print("PASS — read-only home permission checks and periodic task availability")
      let grouped = Job.groupedForReview(Job.all)
      precondition(grouped.map(\.id).sorted() == Job.all.map(\.id).sorted())
      precondition(grouped.prefix(4).map(\.id) == Job.repairs.map(\.id))
      for group in Set(grouped.map(\.section)) {
        let indices = grouped.indices.filter { grouped[$0].section == group }
        precondition(indices.count == indices.last! - indices.first! + 1)
      }
      precondition(grouped.first { $0.title == "Rebuild file thumbnails" }?.args == ["-r", "cache"])
      precondition(grouped.first { $0.title == "Rebuild QuickLook cache" }?.args == ["-r"])
      precondition(Set(Repairs.Review.allCases.map(\.id)).isDisjoint(with: Job.checks))
      print("PASS — Optimize groups, stable task identity and separate manual reviews")
      let missing = "/Applications/" + UUID().uuidString + ".app"
      let snapshot = StartupSnapshot(
        checked: Date(), permissions: [missing: true, "/tmp/ignore.app": true])
      let result = Job.checkStartup(
        root: fm.temporaryDirectory.appendingPathComponent(suite), snapshot: snapshot)
      precondition(!result.0 && result.1.contains("1 missing") && !result.1.contains("ignore.app"))
      state.report = [
        Job.audit: "Completed\n/private/fixture", Job.startup: "Needs attention\n/private/fixture",
        "unknown": "Completed",
      ]
      state.interrupted = true
      state.saveSummary()
      let saved = MaintenanceState(defaults: defaults)
      precondition(
        saved.completed == 1 && saved.failed == 1 && saved.interrupted && saved.selected.isEmpty)
      precondition(saved.report[Job.audit] == "Completed" && saved.report.count == 2)
      precondition(
        !String(describing: defaults.persistentDomain(forName: suite)).contains("/private/fixture"))
      saved.clearSummary()
      precondition(MaintenanceState(defaults: defaults).report.isEmpty)
      print("PASS — saved Optimize summaries, diagnostic choices and missing startup records")
      let commandID = "Refresh Quick Look generators"
      let check = Job.all.first { $0.id == Job.audit }!
      let command = Job.all.first { $0.id == commandID }!
      precondition(check.outcome(success: false) == "Needs attention")
      precondition(command.outcome(success: false) == "Failed")
      state.running = true
      state.selected = [Job.audit, Job.startup, commandID, Job.images]
      state.report = [Job.audit: "Completed\nexample", Job.startup: "Running…"]
      precondition(state.progress == 0.25 && state.status(commandID) == "Pending")
      precondition(state.visible("Skipped").allSatisfy { !state.selected.contains($0.id) })
      state.report[Job.startup] = "Needs attention\nexample"
      state.report[commandID] = "Failed\nexample"
      state.report[Job.images] = "Skipped\nexample"
      precondition(state.progress == 1 && state.failed == 2)
      state.running = false
      precondition(state.operationSummary.contains("failed 1, needs attention 1, skipped 1"))
      let skippedOnly = MaintenanceState(defaults: defaults)
      skippedOnly.report = [Job.images: "Skipped"]
      precondition(skippedOnly.needsReview && skippedOnly.completed == 0)
      state.saveSummary()
      let restoredJobs = MaintenanceState(defaults: defaults)
      precondition(restoredJobs.visible("Failed").map(\.id) == [commandID])
      precondition(restoredJobs.visible("Needs attention").map(\.id) == [Job.startup])
      precondition(restoredJobs.visible("Skipped").contains { $0.id == Job.images })
      precondition(!state.summary.contains("example") && !restoredJobs.report.values.contains { $0.contains("example") })
      precondition(restoredJobs.retrySelection("All", executable: { _ in true })?.ids == [commandID])
      precondition(restoredJobs.retrySelection("Failed", executable: { _ in false })?.ids == [])
      precondition(restoredJobs.retrySelection("All", executable: { $0 != command.path })?.ids == [Job.startup])
      precondition(restoredJobs.retrySelection("Skipped") == nil)
      restoredJobs.clearSummary()
      let fixture = MaintenanceState(defaults: defaults)
      fixture.selected = [commandID, Job.purge, Job.audit, Job.startup]
      var visited = [String]()
      let task = fixture.beginConfirmedRun(executable: { _ in true }) { job in
        visited.append(job.id)
        precondition(fixture.running && fixture.status(job.id) == "Running…")
        let recovered = MaintenanceState(defaults: defaults)
        precondition(recovered.interrupted && !recovered.running && recovered.selected.isEmpty)
        precondition(recovered.status(job.id) == "Needs attention" && fixture.finishedAt == nil)
        precondition(recovered.report[Job.startup] == "Skipped")
        if job.id == Job.purge { precondition(recovered.report[commandID] == "Failed") }
        if job.id == commandID { return (false, "permission denied") }
        if job.id == Job.purge { return (false, "User canceled. (-128)") }
        preconditionFailure("task after a canceled authorization")
      }
      precondition(task != nil && fixture.beginConfirmedRun(perform: { _ in fatalError("overlapping run") }) == nil)
      await task?.value
      precondition(visited == [commandID, Job.purge] && fixture.interrupted && !fixture.running)
      precondition(fixture.operationSummary.contains("failed 1, needs attention 0, skipped 3"))
      precondition(fixture.failed == 1 && fixture.count("Skipped") == 3)
      let reloaded = MaintenanceState(defaults: defaults)
      precondition(reloaded.interrupted && reloaded.report[Job.purge] == "Skipped")
      precondition(reloaded.report[commandID] == "Failed" && reloaded.report.count == 4)
      precondition(!String(describing: defaults.persistentDomain(forName: suite)).contains("permission denied"))
      reloaded.selected = reloaded.retrySelection("Failed", executable: { _ in true })!.ids
      await reloaded.beginConfirmedRun(executable: { _ in true }) { job in
        precondition(job.id == commandID)
        return (true, "fixture recovery")
      }?.value
      precondition(!reloaded.interrupted && reloaded.completed == 1 && reloaded.failed == 0)
      precondition(reloaded.visible("Skipped").isEmpty)
      precondition(reloaded.summary == command.displayTitle + " — " + localized("Completed"))
      let oneResult = MaintenanceState(defaults: defaults)
      precondition(oneResult.summary == reloaded.summary && oneResult.visible("Skipped").isEmpty)
      precondition(oneResult.visible("All").contains { $0.id == Job.audit })
      precondition(defaults.integer(forKey: "optimizedCount") == 1)
      print("PASS — interrupted Optimize checkpoint restores uncertain and unstarted jobs without replay")
      print("PASS — Optimize denial, canceled authorization, no later jobs, redacted restore and retry")
      reloaded.selected = [commandID, Job.startup, Job.images]
      await reloaded.beginConfirmedRun(executable: { $0 != command.path }) { job in
        precondition(job.id == Job.startup && reloaded.status(Job.images) == "Pending")
        reloaded.stopping = true
        return (false, "fixture warning")
      }?.value
      precondition(reloaded.interrupted && !reloaded.stopping && reloaded.status(Job.startup) == "Needs attention")
      precondition(reloaded.count("Skipped") == 2 && reloaded.selected.isEmpty)
      reloaded.selected = [Job.images]
      let canceled = reloaded.beginConfirmedRun(executable: { _ in true }) { _ in
        preconditionFailure("canceled operation started")
      }
      canceled?.cancel()
      await canceled?.value
      precondition(reloaded.interrupted && MaintenanceState(defaults: defaults).report == [Job.images: "Skipped"])
      print("PASS — Optimize unavailable task, stop after current and cancellation before first job")

      print("PASS — pending Optimize work, command failures, findings and output-free reports")
      precondition(Set(MenuCharacter.names).count == 19)
      for name in MenuCharacter.names {
        precondition(MenuCharacter.canonical(name) == name)
        if !["Lifter", "Fan", "Flex"].contains(name) {
          precondition(MenuCharacter.rows(name).contains { $0 != 0 })
        }
      }
      precondition(MenuCharacter.canonical("Hare") == "Rabbit")
      precondition(MenuCharacter.canonical("Tortoise") == "Turtle")
      print("PASS — menu character choices and legacy preferences")
    }
    precondition(Language.resolve("system", preferred: ["zh-HK"]) == "zh-Hant")
    precondition(Language.resolve(nil, preferred: ["zh-CN"]) == "zh-Hans")
    precondition(Language.resolve("es", preferred: ["en-US"]) == "es")
    precondition(Language.resolve("invalid", preferred: ["fr-CA"]) == "fr")
    for choice in Language.choices.dropFirst() {
      let path = ".build/translations/" + choice.0 + ".lproj/Localizable.strings"
      let data = try Data(contentsOf: URL(fileURLWithPath: path))
      let labels =
        try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: String]
      for (normal, forced) in [
        ("Quit {value}?", "Force quit {value}?"), ("Terminate", "Force Quit"),
        ("The app will be asked to quit normally.", "Unsaved work will be lost."),
      ] {
        precondition(labels[normal] != nil && labels[forced] != nil && labels[normal] != labels[forced])
      }
      let diskLabels = DiskKind.allCases.map(\.rawValue) + [
        "Kind", "Modified", "Size", "Last 30 days", "Within a year", "Over a year ago",
        "over 1 GB", "from 100 MB to 1 GB", "smaller",
      ]
      for key in tabs + Utility.allCases.map(\.rawValue) + diskLabels + [
        "Search apps", "Search updates", "Search startup items", "Clear search", "Clear filter",
        "No startup items match “{value}”", "No apps under the {value} filter",
        "Language", "General", "Select All", "Move {value} items to Trash?",
      ] {
        precondition(labels[key]?.isEmpty == false, key)
      }
    }
    print("PASS — system language matching and all app language catalogs")
    do {
      let name = "Editor %1$@ (Test)"
      let normal = ProcessQuitPrompt(name: name, forced: false)
      let forced = ProcessQuitPrompt(name: name, forced: true)
      precondition(normal.title.contains(name) && forced.title.contains(name))
      precondition(normal.action == localized("Terminate") && forced.action == localized("Force Quit"))
      precondition(normal.explanation == localized("The app will be asked to quit normally."))
      precondition(forced.explanation == localized("Unsaved work will be lost."))
      print("PASS — process confirmations retain literal names and distinguish normal and forced quits")
    }
    do {
      var pending = FinderTransfer()
      pending.copied(before: 8, after: 8, files: true)
      precondition(!pending.ready(8, files: true))
      pending.copied(before: 8, after: 9, files: false)
      precondition(!pending.ready(9, files: false))
      pending.copied(before: 9, after: 10, files: true)
      precondition(pending.ready(10, files: true))
      precondition(!pending.ready(11, files: true))
      precondition(!pending.ready(10, files: true))
      pending.copied(before: 11, after: 12, files: true)
      pending.clear()
      precondition(!pending.ready(12, files: true))
      precondition(
        DisplayLevel.adjust(1, up: true) == 1 && DisplayLevel.adjust(0.0625, up: false) == 0.0625)
      precondition(DisplayLevel.adjust(0.5, up: false) == 0.4375)
      precondition(
        HotAction.external.preference == "externalShortcut" && HotAction.fan.rawValue == 6)
      print(
        "PASS — Finder cut state, clipboard replacement, display limits and shortcut compatibility")
    }
    do {
      let suite = "LykosMetricTests-" + UUID().uuidString
      let prefs = UserDefaults(suiteName: suite)!
      defer { prefs.removePersistentDomain(forName: suite) }
      func layout(_ mode: String = "Live data") -> MetricLayout {
        MetricLayout(mode: mode, preferences: prefs)
      }
      precondition(layout().slots == ["CPU usage", "Memory usage"])
      let width = layout().width
      precondition(width == 78 && layout("Icon and data").width == 102)
      precondition(layout().groups == [0..<1, 1..<2])
      prefs.set(true, forKey: "stackMetrics")
      precondition(layout().width == 66 && layout().groups == [0..<2])
      prefs.set("Chip temperature", forKey: "metric3")
      precondition(layout().groups == [0..<2, 2..<3] && layout().slots.last == "Chip temperature")
      prefs.set("Power draw", forKey: "metric2")
      prefs.set("Fan speed", forKey: "metric3")
      precondition(layout().slots.count == 4 && layout().groups == [0..<2, 2..<4] && layout().width == 130)
      prefs.set(true, forKey: "metricNetwork")
      precondition(layout().network && layout().width == 180)
      precondition(layout("Network only").width == 62)
      precondition(!layout("Icon").network && layout("Icon").slots.isEmpty)
      precondition(layout("Network only").network && layout("Network only").slots.isEmpty)
      for i in 0..<4 { prefs.set("Hidden", forKey: "metric\(i)") }
      prefs.set(false, forKey: "metricNetwork")
      precondition(layout().icon && layout().slots.isEmpty)
      let samples = MenuReadings.read(MetricLayout.options)
      precondition(samples["Memory usage"] != nil && samples["Disk space used"] != nil)
      print("Live metrics available:", samples.keys.sorted())
      precondition(KeyChoice("B")?.label == "⌥⌘B")
      precondition(KeyChoice("⌃⌥⌘M")?.label == "⌃⌥⌘M")
      precondition(KeyChoice("⌘X") == nil && KeyChoice("⇧⌘Q") == nil && KeyChoice("⌥⌘Bogus") == nil)
      for key in KeyChoice.labels.values {
        precondition(KeyChoice("⌃⌥" + key)?.label == "⌃⌥" + key)
      }
      let shortcuts = Shortcut()
      if shortcuts.change("⌃⌥⇧⌘F11", action: .open) {
        precondition(!shortcuts.change("⌃⌥⇧⌘F11", action: .desktop))
        precondition(shortcuts.change("Off", action: .open))
        precondition(shortcuts.change("⌃⌥⇧⌘F11", action: .desktop))
        precondition(shortcuts.change("Off", action: .desktop))
        print("Shortcut registration, conflict and release passed")
      }
    }
    let root = fm.temporaryDirectory.appendingPathComponent("Lykos-" + UUID().uuidString)
      .resolvingSymlinksInPath()
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    do {
      let folder = root.appendingPathComponent("DeniedReview")
      let library = folder.appendingPathComponent("Library")
      try fm.createDirectory(at: library, withIntermediateDirectories: true)
      let agents = library.appendingPathComponent("LaunchAgents")
      precondition((try? Repairs.entries(agents).isEmpty) == true)
      try fm.createSymbolicLink(at: agents, withDestinationURL: library)
      precondition((try? Repairs.candidates(.services, root: folder)) == nil)
      precondition(!Job.checkStartup(root: folder, snapshot: nil).0)
      try fm.removeItem(at: agents)
      try fm.createDirectory(at: agents, withIntermediateDirectories: false)
      let empty = try Repairs.candidates(.services, root: folder)
      precondition(empty.isEmpty)
      let plist = try PropertyListSerialization.data(
        fromPropertyList: ["images": [String]()], format: .xml, options: 0)
      precondition((try? DiskImage.parse(Data("invalid".utf8))) == nil)
      precondition((try? DiskImage.parse(plist).isEmpty) == true)
      print("PASS — inaccessible Optimize folders and malformed image inventories differ from empty results")
      var calls = [String]()
      func simulate(_ url: URL) -> (Bool, String) {
        calls.append(url.lastPathComponent)
        return (true, "fixture")
      }
      let denied = Repairs.messagesAndMail(root: folder, isRunning: { false },
        list: { _ in throw CocoaError(.fileReadNoPermission) }, process: simulate)
      precondition(!denied.0 && !denied.1.isEmpty && calls.isEmpty)
      let busy = Repairs.messagesAndMail(root: folder, isRunning: { true },
        list: { _ in fatalError("busy app") }, process: simulate)
      precondition(!busy.0 && calls.isEmpty)
      let version = library.appendingPathComponent("Mail/V10")
      try fm.createDirectory(at: version, withIntermediateDirectories: true)
      let interrupted = Repairs.messagesAndMail(root: folder, isRunning: { !calls.isEmpty }, process: simulate)
      precondition(!interrupted.0 && calls == ["chat.db"])
      calls.removeAll()
      let recovered = Repairs.messagesAndMail(root: folder, isRunning: { false }, process: simulate)
      precondition(recovered.0 && calls == ["chat.db", "Envelope Index"])
      print("PASS — Mail access denial, busy app, relaunch during work and retry without touching real databases")
    }
    let log = root.appendingPathComponent("History/Test.log")
    for index in 0..<22 { Operations.record("Mock \(index)", file: log) }
    let entries = Operations.lines(log)
    precondition(
      entries.count == 20 && entries.first!.hasSuffix("Mock 2")
        && entries.last!.hasSuffix("Mock 21"))
    try fm.removeItem(at: log.deletingLastPathComponent())
    var diagnosticSample = Sample()
    diagnosticSample.cpu = 97.1
    diagnosticSample.pressure = 2
    diagnosticSample.capacity = 494_380_000_000
    diagnosticSample.free = 48_150_000_000
    precondition(diagnosticSample.penalties.prefix(3).map { $0.1 } == [20, 10, 10])
    var diskSample = Sample()
    diskSample.capacity = 494_000_000_000
    diskSample.free = 83_000_000_000
    precondition(diskSample.healthNote == "Only 83 GB of disk space left")
    precondition(diskSample.penalties.first?.1 == 10)
    for (days, extra, cost) in [(7, 0.0, 0), (7, 0.1, 3), (14, 0.0, 3), (14, 0.1, 6)] {
      diskSample.uptimeSeconds = Double(days * 86400) + extra
      let penalty = diskSample.penalties.first { $0.0 == "Long time since restart" }
      precondition((penalty?.1 ?? 0) == cost)
    }
    print("PASS — restart deductions strictly above seven and fourteen days")
    for (load, cost) in [(50.0, 0), (50.01, 10), (85.0, 10), (85.01, 20)] {
      diagnosticSample.cpu = load
      let penalty = diagnosticSample.penalties.first { $0.0 == "CPU load high" }
      precondition((penalty?.1 ?? 0) == cost)
    }
    diagnosticSample.cpu = 97.1
    print("PASS — CPU deductions strictly above 50 and 85 percent")
    do {
      let absent = BatteryCondition.parse(installed: false, cycles: 1100, nominal: 3000, design: 5000)
      precondition(absent.cycles == nil && absent.percent == nil)
      var check = Sample()
      check.batteryCondition = BatteryCondition.parse(installed: true, cycles: 1000, nominal: 4000, design: 5000)
      precondition(!check.penalties.contains { $0.0.contains("battery") })
      check.batteryCondition = BatteryCondition.parse(installed: true, cycles: 1001, nominal: 3000, design: 5000)
      precondition(check.penalties.filter { $0.0.contains("battery") }.map { $0.1 } == [10,10])
      check.batteryCondition.percent = 59
      precondition(check.penalties.contains { $0.0 == "Reduced battery capacity" && $0.1 == 20 })
      let smart = try PropertyListSerialization.data(fromPropertyList: ["SMARTStatus": "Failing"], format: .xml, options: 0)
      precondition(DriveCondition.reportsFailure(smart) && !DriveCondition.reportsFailure(Data()))
      check.driveFailing = true
      precondition(check.score <= 44 && check.healthNote == "Drive reports a failure")
      check.cpu = 99
      check.pressure = 4
      check.highDiskActivity = true
      precondition(check.score == 0)
      let old = DiskTraffic(read: 1, written: 0)
      let limit = DiskTraffic(read: 157286401, written: 0)
      let over = DiskTraffic(read: 157286401, written: 1)
      precondition(!StatusReading.highDiskActivity(from: old, to: limit, elapsed: 1))
      precondition(StatusReading.highDiskActivity(from: old, to: over, elapsed: 1))
      precondition(!StatusReading.highDiskActivity(from: over, to: old, elapsed: 1))
      precondition(!StatusReading.highDiskActivity(from: old, to: over, elapsed: 0))
      print("PASS — battery condition, SMART failure cap and disk activity boundaries")
    }
    let beforeIO = DiskTraffic(read: 128, written: 512)
    let afterIO = DiskTraffic(read: 4_000_128, written: 2_000_512)
    let interval = StatusReading.diskRates(from: beforeIO, to: afterIO, elapsed: 2)
    precondition(interval?.read == "2 MB/s" && interval?.written == "1 MB/s")
    precondition(StatusReading.diskRates(from: afterIO, to: beforeIO, elapsed: 1) == nil)
    precondition(StatusReading.diskRates(from: beforeIO, to: afterIO, elapsed: 0) == nil)
    print("PASS — disk rates use the counter interval and reject resets")
    let rates = "Read 2 MB/s · Write 1 MB/s"
    func storage(_ elapsed: Double) -> String {
      StatusReading.storageDetail(
        capacity: diskSample.capacity, free: diskSample.free, rates: rates, elapsed: elapsed)
    }
    precondition(
      storage(0) == "411 GB used · 83%" && storage(6) == rates && storage(12) == storage(0))
    diskSample.free = diskSample.capacity / 5
    precondition(!diskSample.penalties.contains { $0.0 == "Disk space low" })
    diskSample.capacity = 100
    diskSample.free = 7
    precondition(diskSample.penalties.first { $0.0 == "Disk space low" }?.1 == 10)
    diskSample.free = 6
    precondition(diskSample.penalties.first { $0.0 == "Disk space low" }?.1 == 20)
    print("PASS — dashboard space warning and alternating storage readouts")
    diagnosticSample.sensors.rpm = 1706
    diagnosticSample.sensors.fanCount = 1
    precondition(DoctorReport.fans(diagnosticSample.sensors) == "1 fan detected · primary 1706 RPM")
    precondition(
      DoctorReport.sipSummary("System Integrity Protection status: enabled.\n") == "enabled")
    precondition(DoctorReport.sipSummary("custom configuration") == "custom configuration")
    print("PASS — Doctor health deductions, fan counts and system protection display")
    let doctorFixtureReport = DoctorReport.read(display: "Fixture")
    precondition(
      doctorFixtureReport.text.contains("Fixture")
        && doctorFixtureReport.text.contains("Health score")
        && doctorFixtureReport.text.contains("Apple lookup"))
    print("PASS — Doctor report and bounded operations log")
    func create(_ path: String) throws -> URL {
      let u = root.appendingPathComponent(path)
      try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(repeating: 42, count: 16384).write(to: u)
      return u
    }
    do {
      let prefix = root.appendingPathComponent("ToolFixture")
      defer { try? fm.removeItem(at: prefix) }
      func receipt(_ name: String, requested: Bool, deps: [String]) throws {
        let file = try create("ToolFixture/Cellar/" + name + "/1.0/INSTALL_RECEIPT.json")
        let data = try JSONSerialization.data(withJSONObject: [
          "installed_on_request": requested, "runtime_dependencies": deps.map { ["full_name": $0] },
        ])
        try data.write(to: file)
        _ = try create("ToolFixture/Cellar/" + name + "/1.0/bin/" + name)
      }
      try receipt("editor", requested: true, deps: ["shared", "extra"])
      try receipt("viewer", requested: true, deps: ["shared"])
      try receipt("shared", requested: false, deps: [])
      try receipt("extra", requested: false, deps: [])
      try receipt("mole", requested: true, deps: [])
      try receipt("-bad", requested: true, deps: [])
      let tools = InstalledTools.scan(prefix: prefix)
      precondition(tools.map(\.name) == ["editor", "viewer"])
      let extra = Item(prefix.appendingPathComponent("Cellar/extra"), "Disk")!
      let editor = Item(prefix.appendingPathComponent("Cellar/editor"), "Disk")!
      precondition(tools[0].bytes == editor.bytes + extra.bytes)
      let args = try InstalledTools.arguments(tools, current: tools)
      precondition(args == ["uninstall", "--formula", "editor", "viewer"])
      var stale = tools[0]
      stale.installedVersion = "0.9"
      precondition((try? InstalledTools.arguments([stale], current: tools)) == nil)
      precondition((try? InstalledTools.arguments([editor], current: tools)) == nil)
      precondition((try? tools[0].validateMove()) == nil)
      let vendor = try create("ToolFixture/Vendor.app/Contents/Info.plist")
      try PropertyListSerialization.data(
        fromPropertyList: ["CFBundleIdentifier": "com.teamviewer.TeamViewer"], format: .xml,
        options: 0
      ).write(to: vendor)
      let protected = Item(prefix.appendingPathComponent("Vendor.app"), "Applications")!
      precondition(protected.vendorUninstall && (try? protected.validateMove()) == nil)
      print(
        "PASS — Homebrew inventory, exclusive sizes, changed versions and vendor uninstall protections"
      )
    }
    do {
      let releases = root.appendingPathComponent("Releases")
      func makeBuild(
        _ name: String, _ version: String, _ number: String,
        _ identifier: String = "local.test.Next", channel: String? = nil
      ) throws -> URL {
        let base = "Releases/" + name + ".app/Contents/"
        let file = try create(base + "Info.plist")
        _ = try create(base + "MacOS/Lykos")
        var info = [
          "CFBundleIdentifier": identifier, "CFBundleVersion": number,
          "CFBundleShortVersionString": version, "CFBundleExecutable": "Lykos",
        ]
        info["LykosReleaseChannel"] = channel
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
          .write(to: file)
        return file.deletingLastPathComponent().deletingLastPathComponent()
      }
      let currentURL = try makeBuild("Current", "1.9", "3")
      let current = LykosBuild.read(currentURL)!
      _ = try makeBuild("Other", "4.0", "90", "local.test")
      _ = try makeBuild("Malformed", "1..4", "22")
      _ = try makeBuild("Old", "1.8", "66")
      let none = try current.newest(in: releases)
      precondition(none == nil)
      _ = try makeBuild("Revision", "1.9.0", "4")
      let revision = try current.newest(in: releases)
      precondition(revision?.build == "4")
      let newer = try makeBuild("New", "1.10", "1")
      let winner = try current.newest(in: releases)
      precondition(
        winner?.version == "1.10"
          && winner.map { Catalog.canonical($0.url) } == Catalog.canonical(newer))
      _ = try makeBuild("Preview", "2.0-beta.2", "10")
      _ = try makeBuild("Metadata", "1.11", "1", channel: "preview")
      _ = try makeBuild("Invalid", "4.0-beta.", "2")
      _ = try makeBuild("Conflict", "4.0-beta", "3", channel: "stable")
      let stable = try current.newest(in: releases)
      let preview = try current.newest(in: releases, includePreviews: true)
      precondition(stable == winner && preview?.version == "2.0-beta.2")
      _ = try makeBuild("Final", "2.0", "1")
      let final = try current.newest(in: releases, includePreviews: true)
      precondition(final?.version == "2.0" && final?.preview == false)
      print("PASS — local preview opt-in, malformed channels and stable promotion")
      try fm.removeItem(at: releases)
      print("PASS — local release comparison by edition, version and build")
    }
    let cache = try create("Library/Caches/example/Cache.db")
    let protectedItem = Item(cache, "System Data")!
    do {
      try protectedItem.trash { _ in fatalError("system item reached Trash") }
      fatalError("expected refusal")
    } catch {}
    let installer = try create("Downloads/example.dmg")
    let keep = try create("Downloads/keep.txt")
    _ = try create("Library/Caches/com.openai.chat/test")
    let link = cache.deletingLastPathComponent().appendingPathComponent("alias")
    try fm.createSymbolicLink(at: link, withDestinationURL: root)
    try fm.linkItem(
      at: cache, to: cache.deletingLastPathComponent().appendingPathComponent("second-link"))
    precondition(Item(link, "") == nil)
    precondition(Item(cache, "")!.bytes == Item(cache.deletingLastPathComponent(), "")!.bytes)
    let clean = await CleanPlan(root: root, extended: true).run(progress: CleanProgress { _, _ in })
    precondition(clean.count == 3 && !clean.contains { $0.id == keep.path })
    precondition(Scan.aiTargets(root).count == 1)
    try await cleanLaneChecks(root: root, cache: cache)
    let review = Store()
    review.scan("Clean", root)
    precondition(review.progress == localized("Looking for caches"))
    review.stop()
    await Task.yield()
    precondition(!review.busy && review.progress.isEmpty && review.rows.isEmpty)
    review.scan("Clean", root)
    while review.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(
      review.chosen.count == 1
        && review.chosen.first?.stamp == Stamp(cache.deletingLastPathComponent()))
    review.selection = []
    review.review = false
    review.review = true
    precondition(review.selection.isEmpty)
    review.scan("Clean", root)
    while review.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(review.selection.count == 1)
    precondition(CleanupSelection.recommended(clean, running: ["example"]).isEmpty)
    precondition(!CleanupSelection.eligible(protectedItem, running: []))
    print("PASS — cleanup defaults, exclusions, clearing, reopening and rescanning")
    let recommendedRow = review.chosen[0]
    let mixed = ReviewAmount([recommendedRow, protectedItem], selectedIDs: [recommendedRow.id])
    precondition(mixed.count == 2 && mixed.selected == recommendedRow.bytes)
    precondition(mixed.total == recommendedRow.bytes + protectedItem.bytes)
    precondition(mixed.label == cleanSize(mixed.selected) + " / " + cleanSize(mixed.total))
    precondition(
      ReviewAmount([recommendedRow], selectedIDs: [recommendedRow.id]).label
        == cleanSize(recommendedRow.bytes))
    print("PASS — partially locked cleanup categories show selected and total sizes")
    let summarySuite = "local.burrow.summary." + UUID().uuidString
    let summaryDefaults = UserDefaults(suiteName: summarySuite)!
    defer { summaryDefaults.removePersistentDomain(forName: summarySuite) }
    do {
      let base = root.appendingPathComponent("review-fixture")
      defer { try? fm.removeItem(at: base) }
      let db = try create("review-fixture/Library/Caches/com.google.GoogleUpdater/Cache.db")
      let updater = db.deletingLastPathComponent()
      precondition(CleanRules.cache(updater, extended: false).first?.1 == "Application caches")
      let folder = updater.appendingPathComponent("fsCachedData")
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      precondition(CleanRules.updaterDatabase(updater))
      let child = folder.appendingPathComponent(".hidden")
      try Data([1]).write(to: child)
      precondition(!CleanRules.updaterDatabase(updater))
      try fm.removeItem(at: child)
      try fm.removeItem(at: folder)
      try fm.createSymbolicLink(at: folder, withDestinationURL: base)
      precondition(!CleanRules.updaterDatabase(updater))
      try fm.removeItem(at: folder)
      print("PASS — only an empty, unlinked updater cache directory is accepted")
      let unfamiliar = try create("review-fixture/Library/Caches/com.google.GoogleUpdater/unknown")
      precondition(CleanRules.cache(updater, extended: false).isEmpty)
      try fm.removeItem(at: unfamiliar)
      try fm.createSymbolicLink(
        at: updater.appendingPathComponent("Cache.db-wal"), withDestinationURL: db)
      precondition(!CleanRules.updaterDatabase(updater))
      let smallLog = try create("review-fixture/logs/a.log")
      try Data(repeating: 42, count: 278).write(to: smallLog)
      let logRow = Item(smallLog, CleanRules.oldLog)!
      let logAmount = ReviewAmount([logRow], selectedIDs: [logRow.id])
      precondition(logAmount.selected == 278 && logAmount.label == "1 KB")
      precondition(logRow.cleanInventoryBytes == logRow.bytes && logRow.reviewBytes == 278)
      let g10 = Item(try create("review-fixture/10.0"), CleanRules.gradle, reportedBytes: 8192)!
      let g9 = Item(try create("review-fixture/9.0"), CleanRules.gradle, reportedBytes: 8192)!
      precondition([g10, g9].sorted(by: CleanCluster.before).map(\.id) == [g9.id, g10.id])
      print("PASS — logical log lengths, allocated recovery estimates and deterministic ties")
      let prefs = try create("review-fixture/org.example.old.plist")
      try Data(repeating: 7, count: 119).write(to: prefs)
      let leftover = Item(prefs, "Uninstalled App Leftovers")!
      precondition(leftover.bytes == 119 && leftover.reviewName == "org.example.old")
      let package = try create("review-fixture/.pub-cache/hosted/a")
      _ = try create("review-fixture/.pub-cache/global_packages/b")
      let dart = Item(package.deletingLastPathComponent(), "Developer caches")!
      precondition(dart.cleanInventoryBytes > dart.bytes && dart.name == "hosted")
      let measured = ReviewAmount([dart], selectedIDs: [dart.id])
      precondition(measured.selected == dart.bytes && measured.total == dart.cleanInventoryBytes)
      precondition(ScanSummary(.clean, rows: [dart]).bytes == measured.total)
      var rounded = Item(
        package.deletingLastPathComponent(), "Developer caches", reportedBytes: 17_280_000_000)!
      rounded.inventorySize = 17_299_000_000
      let roundedAmount = ReviewAmount([rounded], selectedIDs: [rounded.id])
      precondition(
        roundedAmount.label == cleanSize(rounded.bytes)
          && roundedAmount.total > roundedAmount.selected)
      print("PASS — equal rounded category amounts display once without changing selected bytes")
      print(
        "PASS — updater file boundaries, logical leftover sizes and separate Dart cleanup amounts")
    }
    let savedMeasurement = ScanSummary(.clean, rows: [protectedItem])
    savedMeasurement.save(to: summaryDefaults)
    let storedSummary = summaryDefaults.data(forKey: ScanSummary.Kind.clean.key)!
    let fields = try JSONSerialization.jsonObject(with: storedSummary) as! [String: Any]
    precondition(Set(fields.keys) == ["date", "kind", "bytes"])
    precondition(ScanSummary.read(.ai, from: summaryDefaults) == nil)
    precondition(
      ScanSummary.read(
        .clean, from: summaryDefaults, now: savedMeasurement.date.addingTimeInterval(604801))
        == nil)
    precondition(
      ScanSummary.read(
        .clean, from: summaryDefaults, now: savedMeasurement.date.addingTimeInterval(-1))
        == nil)
    let restored = Store(summaryKind: .clean, defaults: summaryDefaults)
    precondition(
      restored.previousScan?.bytes == protectedItem.bytes && restored.rows.isEmpty
        && restored.selection.isEmpty)
    restored.openCleanup(.clean, directory: root)
    while restored.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(
      restored.review && restored.chosen.count == 1
        && restored.chosen.first?.id == review.chosen.first?.id)
    restored.reviewState.sections.insert("Developer Tools")
    restored.reviewState.ages[.codex] = 30
    restored.review = false
    restored.openCleanup(.clean, directory: root)
    precondition(
      restored.review && restored.reviewState.ages[.codex] == 30
        && restored.reviewState.sections.contains("Developer Tools"))
    restored.stop()
    precondition(restored.reviewState.ages.isEmpty && restored.reviewState.sections.isEmpty)
    restored.forgetScan()
    precondition(ScanSummary.read(.clean, from: summaryDefaults) == nil)
    summaryDefaults.set(Data([255]), forKey: ScanSummary.Kind.ai.key)
    precondition(ScanSummary.read(.ai, from: summaryDefaults) == nil)
    print("PASS — saved totals, expiry, live review refresh and session state reset")
    for column in ["Name", "Last Used", "App Size", "Installed"] {
      precondition(
        AppOrder.descending(column, previous: "", descending: true)
          == ["App Size", "Installed"].contains(column))
      precondition(!AppOrder.descending(column, previous: column, descending: true))
      precondition(AppOrder.descending(column, previous: column, descending: false))
    }
    print("PASS — Apps sort defaults and direction toggling")
    let item = Item(installer, "")!
    try fm.removeItem(at: installer)
    try fm.createSymbolicLink(at: installer, withDestinationURL: keep)
    do {
      try item.trash { _ in fatalError("accepted replaced file") }
      fatalError("expected refusal")
    } catch {}
    let new = try create("Downloads/new.pkg")
    let trash = root.appendingPathComponent("TestTrash")
    try Item(new, "")!.trash { try fm.moveItem(at: $0, to: trash) }
    precondition(fm.fileExists(atPath: trash.path) && fm.fileExists(atPath: keep.path))
    let store = Store()
    store.scan("Analyze", root)
    while store.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(store.rows.count == 3 && store.total > 0)
    let initialIDs = store.rows.map(\.id)
    let firstScan = store.completedAt
    let emptyFolder = root.appendingPathComponent("Empty folder")
    try fm.createDirectory(at: emptyFolder, withIntermediateDirectories: false)
    let added = try create("Later.dat")
    store.expandedDiskFolders.insert(root.path)
    store.selection = [initialIDs[0]]
    store.scan("Analyze", root)
    precondition(store.busy && store.selection.isEmpty && store.rows.map(\.id) == initialIDs)
    precondition(!store.expandedDiskFolders.contains(root.path))
    store.cancelDiskScan()
    try await Task.sleep(for: .milliseconds(100))
    precondition(!store.busy && store.scanned && store.completedAt == firstScan)
    precondition(store.rows.map(\.id) == initialIDs)
    store.scan("Analyze", root)
    while store.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(
      store.rows.count == 4
        && store.rows.contains {
          $0.id == added.path || Catalog.canonical($0.url) == Catalog.canonical(added)
        })
    precondition(!store.rows.contains { $0.name == emptyFolder.lastPathComponent })
    try fm.removeItem(at: added)
    try fm.removeItem(at: emptyFolder)
    precondition(DiskCollector.share(498, total: 4196) == "11%")
    precondition(DiskCollector.share(1, total: 500) == "<1%")
    precondition(DiskCollector.share(0, total: 0) == "0%")
    print("PASS — Analyze refresh preserves prior rows on cancellation and omits empty folders")
    store.scan("Analyze", root)
    store.stop()
    try await Task.sleep(for: .milliseconds(100))
    precondition(store.rows.isEmpty)
    let packageRoot = ".codex/packages/standalone/"
    let releases = packageRoot + "releases/"
    let older = try create(releases + "0.9.0-aarch64-apple-darwin/bin").deletingLastPathComponent()
    let current = try create(releases + "0.10.0-aarch64-apple-darwin/bin")
      .deletingLastPathComponent()
    _ = try create(releases + "0.11.0-aarch64-apple-darwin/bin")
    let pointer = root.appendingPathComponent(packageRoot + "current")
    try fm.createSymbolicLink(at: pointer, withDestinationURL: current)
    _ = try create("Library/Caches/Codex/Default/Partitions/codex-browser-app/Code Cache/test")
    let ai = Catalog.codex(root)
    precondition(
      ai.count == 2 && ai.contains { Catalog.canonical($0.0) == Catalog.canonical(older) })
    let oldRelease = Item(older, "Codex Old Version")!
    let installers = try ["one", "two"].map { name in
      Item(
        try create(".cache/codex-runtimes/codex-runtime-install-" + name + "/fixture")
          .deletingLastPathComponent(), "Codex Runtime Install")!
    }
    let staged = installers[0].url
    let installerDate = Date(timeIntervalSince1970: Double(installers[0].stamp.seconds))
    precondition(!Catalog.runtimeInstaller(staged, root: root, now: installerDate.addingTimeInterval(7 * 86400)))
    precondition(Catalog.runtimeInstaller(staged, root: root, now: installerDate.addingTimeInterval(8 * 86400)))
    precondition(!Catalog.runtimeInstaller(staged, root: staged, now: installerDate.addingTimeInterval(8 * 86400)))
    precondition(Scan.otherOwner("missing.app", registered: [staged]))
    precondition(!Scan.otherOwner(staged.path, registered: [staged, root.appendingPathComponent("missing.app")]))
    print("PASS — alternate owner detection and runtime installer age and location")
    precondition(AIReviewGroup.caches.displayCount(installers) == 2)
    precondition(AIReviewGroup.caches.displayCount([]) == 0)
    precondition(CleanupSelection.recommended(installers, running: []).isEmpty)
    precondition(
      installers.allSatisfy { !CleanupSelection.eligible($0, running: ["com.openai.codex"]) })
    precondition(ScanSummary.AISources(installers) == .installers)
    precondition(ScanSummary.AISources([oldRelease]) == .codex)
    let combinedSummary = ScanSummary(.ai, rows: installers + [oldRelease])
    combinedSummary.save(to: summaryDefaults)
    let summaryData = summaryDefaults.data(forKey: ScanSummary.Kind.ai.key)!
    var legacy = try JSONSerialization.jsonObject(with: summaryData) as! [String: Any]
    precondition(Set(legacy.keys) == ["kind", "bytes", "date", "aiSources"])
    precondition(ScanSummary.read(.ai, from: summaryDefaults)?.aiSources == .both)
    legacy.removeValue(forKey: "aiSources")
    summaryDefaults.set(
      try JSONSerialization.data(withJSONObject: legacy), forKey: ScanSummary.Kind.ai.key)
    precondition(ScanSummary.read(.ai, from: summaryDefaults)?.bytes == combinedSummary.bytes)
    print(
      "PASS — grouped installer counts, running app protection and backward compatible AI summaries"
    )
    precondition(CleanupSelection.recommended([oldRelease], running: []) == [oldRelease.id])
    precondition(CleanupSelection.recommended([oldRelease], running: ["com.openai.codex"]).isEmpty)
    try fm.removeItem(at: pointer)
    try fm.createSymbolicLink(at: pointer, withDestinationURL: older)
    do {
      try oldRelease.trash { _ in fatalError("active release moved") }
      fatalError("expected changed release refusal")
    } catch {}
    precondition(Exclusions.covers("/cache", in: ["/cache/child"]))
    precondition(Exclusions.covers("/cache/child", in: ["/cache"]))
    precondition(!Exclusions.covers("/caches", in: ["/cache"]))
    let possible = try create("Library/Preferences/com.uninstalled.fixture.plist")
    try fm.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -86400 * 45)], ofItemAtPath: possible.path)
    precondition(Catalog.leftovers(root, installed: [], registered: { _ in false }).count == 1)
    precondition(
      Catalog.leftovers(root, installed: ["com.uninstalled.other"], registered: { _ in false })
        .isEmpty)
    precondition(Catalog.leftovers(root, installed: [], registered: { _ in true }).isEmpty)
    print(
      "PASS — Codex release rotation, nested partitions, exclusion boundaries and orphan filters")
    let leftover = Item(possible, "Uninstalled App Leftovers")!
    precondition(CleanupSelection.bulk([leftover], running: []) == [leftover.id])
    precondition(CleanupSelection.recommended([leftover], running: []).isEmpty)
    let tiles = Tile.layout([10, 20, 30, 40], in: CGRect(x: 0, y: 0, width: 100, height: 100))
    for (i, t) in tiles.enumerated() {
      precondition(abs(t.rect.width * t.rect.height - Double(i + 1) * 1000) < 0.1)
    }
    let plist = try create("Example.app/Contents/Info.plist")
    let metadata = [
      "CFBundleIdentifier": "org.example.test", "CFBundlePackageType": "APPL",
      "CFBundleName": "Example", "CFBundleShortVersionString": "Build 2", "CFBundleVersion": "101",
    ]
    try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0).write(
      to: plist)
    do {
      let id = "com.apple.dt.Xcode"
      let plugin = "com.apple.dt.ExampleExtension"
      for (path, identifier) in [
        ("Xcode.app", id), ("Xcode.app/Contents/PlugIns/Example.appex", plugin),
      ] {
        var info = metadata
        info["CFBundleIdentifier"] = identifier
        let target = try create(path + "/Contents/Info.plist")
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(
          to: target)
      }
      let app = Item(root.appendingPathComponent("Xcode.app"), "Applications")!
      let prefs = try create("Library/Preferences/" + id + ".plist")
      let service = try create("Library/Caches/" + id + ".ITunesSoftwareService/data")
      let script = try create("Library/Application Scripts/" + plugin + "/data")
      let link = root.appendingPathComponent("Library/Caches/" + id)
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: prefs)
      let rows = Scan.extras(app, root: root)
      precondition(
        Set(rows.map(\.id)) == [
          prefs.path, service.deletingLastPathComponent().path,
          script.deletingLastPathComponent().path,
        ])
      precondition(rows.allSatisfy { $0.reviewOnly && !$0.canIncludeRelated })
      for row in rows { precondition((try? row.validateMove()) == nil) }
      print("PASS — Apple preferences, companion services and extensions are review-only")
    }
    do {
      let sample = root.appendingPathComponent("AppLocationFixture")
      defer { try? fm.removeItem(at: sample) }
      for path in [
        "Library/Group Containers/group.example.shared/Documents/private",
        "Library/Application Scripts/group.example.shared/test",
        "Library/Application Support/Code/Cache/entry",
        "Library/Application Support/Code/User/settings", ".vscode/extensions/test",
        "Library/Caches/JetBrains/IdeaIC2025.1/a", "Library/Caches/JetBrains/IdeaIC2025.1-old/b",
        "Library/Caches/JetBrains/Toolbox/c",
      ] {
        _ = try create("AppLocationFixture/" + path)
      }
      let groups = AppLocations.sharedLocations(
        ["group.example.shared", "group.example.shared", "../Code", "group..bad"], root: sample)
      precondition(groups.map(\.relatedKind) == ["Group Container", "App Scripts"])
      precondition(groups[0].bytes == 0 && groups[0].relatedCounts == nil)
      precondition(groups.allSatisfy { $0.reviewOnly && (try? $0.validateMove()) == nil })
      let cacheLink = sample.appendingPathComponent("Library/Application Support/Code/GPUCache")
      try fm.createSymbolicLink(
        at: cacheLink, withDestinationURL: sample.appendingPathComponent(".vscode"))
      let editor = AppLocations.developerFiles(
        "com.microsoft.VSCode", root: sample, temporaryCache: nil)
      let cache = editor.first { $0.relatedKind == "Electron Cache" }!
      let total = editor.filter(\.reviewOnly).reduce(Int64(0)) { $0 + $1.bytes }
      precondition(editor.count == 3 && cache.canIncludeRelated && cache.bytes > 0)
      let support = editor.first { $0.relatedKind == "App Support" }!
      precondition(support.relatedCounts?.files == 3 && support.relatedCounts?.folders == 3)
      let classified = RelatedReview([cache, support], exclusions: [])
      precondition(classified.ready.map(\.id) == [cache.id] && classified.optional.isEmpty
        && classified.protected.map(\.id) == [support.id])
      let excluded = RelatedReview([cache, support], exclusions: [cache.id])
      precondition(excluded.ready.isEmpty && excluded.optional.isEmpty && excluded.protected.count == 2)
      print("PASS — protected and excluded uninstall paths stay out of bulk review")
      let withoutLink = support.bytes
      let socketPath = support.url.appendingPathComponent("test.pipe")
      precondition(mkfifo(socketPath.path, 0o600) == 0)
      let special = Item(support.url, "Developer data")!
      precondition(special.relatedCounts?.files == 4 && special.bytes == withoutLink)
      precondition(editor.allSatisfy { $0.url != cacheLink })
      print("PASS — related counts include links and special entries without following them or charging bytes")
      precondition(AppLocations.remaining(editor, selection: []) == total)
      precondition(AppLocations.remaining(editor, selection: [cache.id]) == total - cache.bytes)
      let extensions = editor.first { $0.name == ".vscode" }!
      let partialSupport = Item(support.url, "Developer data", reportedBytes: 0, incomplete: true)!
      precondition(AppLocations.remaining([partialSupport, cache, extensions], selection: [cache.id])
        == extensions.bytes)
      precondition(AppLocations.remaining(editor + [cache], selection: [cache.id])
        == total - cache.bytes)
      precondition(AppLocations.remaining(editor, selection: [cache.id, support.id])
        == extensions.bytes)
      let idea = AppLocations.developerFiles(
        "com.jetbrains.intellij.ce", root: sample, temporaryCache: nil)
      precondition(idea.count == 1 && idea[0].name == "IdeaIC2025.1" && idea[0].reviewOnly)
      let toolbox = AppLocations.developerFiles(
        "com.jetbrains.toolbox", root: sample, temporaryCache: nil)
      precondition(toolbox.count == 1 && toolbox[0].name == "Toolbox")
      print("PASS — shared app groups, nested editor caches, symlinks and versioned IDE data")
    }
    let extra = try create("Library/Preferences/org.example.test.plist")
    let application = Item(root.appendingPathComponent("Example.app"), "Applications")!
    do {
      precondition(AppOrder.matches(application, terms: ["example", "org."]))
      precondition(AppOrder.matches(application, terms: ["test", "EXAMPLE"]))
      precondition(!AppOrder.matches(application, terms: ["example.app"]))
      precondition(AppOrder.matches(application, terms: ["example.app"], startup: true))
      precondition(!AppOrder.matches(application, terms: ["example", "unrelated"]))
      precondition(AppOrder.matches(application, terms: []))
      print("PASS — multiword Apps search combines name and identifier and limits paths to Startup")
      let fixture = root.appendingPathComponent("UninstallLocations")
      defer { try? fm.removeItem(at: fixture) }
      for path in ["Library/Caches/Google/AndroidStudio2026.2.1/a",
        "Library/Caches/Google/AndroidStudio2026.2.1-old/b", "Library/Android/sdk/test",
        ".android/build-cache/empty", "Library/Application Support/Slack/logs/log",
        "Library/Application Support/Sublime Text/test", "Library/Caches/Sublime Text/empty",
        "Library/Preferences/ByHost/com.tinyspeck.slackmacgap.ShipIt.12345678-1234-5678-9876-123456789012.plist",
        "Library/Caches/Google/Chrome/Default/test", "Library/Google/Google Chrome Brand.plist",
        "Library/Application Support/BraveSoftware/Brave-Browser/neverWalk",
        "Library/Application Support/Microsoft/Teams/Cache/a",
        "Library/Containers/com.microsoft.teams2.agent/Documents/neverWalk",
        "Library/Application Support/Microsoft Word/a",
        "var/C/com.google.Chrome.helper/a", "var/T/com.google.Chrome.123aBc/a",
        "var/T/com.google.Chrome.123aBc-old/a", "var/X/com.google.Chrome.code_sign_clone/test"] {
        _ = try create("UninstallLocations/" + path)
      }
      func extras(_ id: String) -> [Item] {
        AppLocations.developerFiles(id, root: fixture, temporaryCache: fixture.appendingPathComponent("var/C"))
      }
      let android = extras("com.google.android.studio")
      precondition(android.count == 4 && android.filter { $0.relatedKind == "Vendor Data" }.count == 1)
      let chrome = extras("com.google.Chrome")
      precondition(chrome.count == 5 && chrome.contains { $0.relatedCounts == nil && $0.bytes == 0 })
      let brave = extras("com.brave.Browser")
      precondition(brave.count == 1 && brave[0].relatedCounts == nil && brave[0].bytes == 0)
      precondition(brave[0].sensitiveRelatedData && !brave[0].canIncludeRelated)
      precondition(!chrome.contains(where: \.sensitiveRelatedData))
      let slack = extras("com.tinyspeck.slackmacgap")
      precondition(slack.count == 2 && AppLocations.remaining(slack, selection: []) == slack[0].bytes)
      let teams = extras("com.microsoft.teams2")
      precondition(teams.count == 3 && teams.contains { $0.relatedKind == "Container" && $0.relatedCounts == nil })
      precondition(AppLocations.appSpecificGroups(["UBF8T346G9.Office", "org.example.group"],
        for: "com.microsoft.Word") == ["org.example.group"])
      let supplemental = android + chrome + brave + slack + teams
        + extras("com.microsoft.Word") + extras("com.sublimetext.4")
      let review = Store()
      review.rows = [application]
      review.selection = [application.id]
      review.applyRelatedDefaults(supplemental, owner: application)
      for item in supplemental {
        precondition(item.reviewOnly && !item.canIncludeRelated && (try? item.validateMove()) == nil)
        review.selectRelated(item, selected: true)
      }
      precondition(review.chosen.count == 1 && review.selection == [application.id])
      review.rows.append(supplemental[0])
      review.selection.insert(supplemental[0].id)
      precondition(review.hasProtectedSelection)
      print("PASS — read-only vendor paths, protected profiles, nested totals and confirmation guards")
    }
    let related = Scan.extras(application, root: root)
    precondition(related.count == 1 && related[0].id == extra.path)
    do {
      for (plugin, identifier) in [
        ("Share", "org.example.test.Share"), ("Other", "org.unrelated.test"),
        ("Bad", "org.example.test../bad"),
      ] {
        let info = try create(
          "Example.app/Contents/PlugIns/" + plugin + ".appex/Contents/Info.plist")
        try PropertyListSerialization.data(
          fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0
        ).write(to: info)
      }
      for identifier in ["org.example.test", "org.example.test.Share", "org.unrelated.test"] {
        _ = try create("Library/Containers/" + identifier + "/Documents/private")
        _ = try create("Library/Application Scripts/" + identifier + "/test")
      }
      let locations = Scan.extras(application, root: root)
      precondition(locations.count == 5 && !locations.contains { $0.id.contains("unrelated") })
      let containers = locations.filter { $0.relatedKind == "Container" }
      precondition(
        containers.count == 2 && containers.allSatisfy { !$0.canIncludeRelated && $0.bytes == 0 })
      for entry in containers {
        do {
          try entry.trash { _ in fatalError("container moved") }
          fatalError("container accepted")
        } catch {}
      }
      precondition(
        locations.filter { $0.relatedKind == "App Scripts" && $0.canIncludeRelated }.count == 2)
      print("PASS — extension identifiers, protected containers and related script locations")
    }
    do {
      let earlier = try create("Library/Preferences/org.example.earlier.plist")
      let later = try create("Library/Preferences/org.example.later.plist")
      for (file, time) in [(earlier, 1234567890.1), (later, 1234567890.7)] {
        try fm.setAttributes(
          [.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: file.path)
      }
      let first = AppActivity.date("org.example.earlier", lastLaunch: .distantPast, root: root)
      let last = AppActivity.date("org.example.later", lastLaunch: .distantPast, root: root)
      precondition(first < last && last.timeIntervalSince(first) < 1)
      print("PASS — subsecond ordering of app activity")
    }
    let activity = AppActivity.date(application.bundleID, lastLaunch: .distantPast, root: root)
    precondition(activity > .distantPast && activity <= Date())
    precondition(
      AppActivity.date("../invalid", lastLaunch: .distantPast, root: root) == .distantPast)
    _ = try create("Library/Application Support/Example/marker")
    precondition(
      AppActivity.date("org.other.app", lastLaunch: .distantPast, root: root, name: "Example")
        > .distantPast)
    precondition(
      AppActivity.date(
        "org.other.app", lastLaunch: .distantPast, root: root, name: "../Preferences")
        == .distantPast)
    do {
      let marker = try create("Library/Application Support/Editor/CachedExtensionVSIXs/marker")
      let folder = marker.deletingLastPathComponent()
      let observed = Date(timeIntervalSince1970: 1_700_000_000)
      try fm.setAttributes([.modificationDate: observed], ofItemAtPath: folder.path)
      precondition(AppActivity.cacheDate(names: ["Editor Pro", "Editor"], root: root) == observed)
      precondition(
        AppActivity.cacheDate(names: ["Editor"], root: root, now: observed.addingTimeInterval(-1))
          == nil)
      precondition(AppActivity.cacheDate(names: ["Example", "../Editor"], root: root) == nil)
      let alias = root.appendingPathComponent("Library/Application Support/EditorLink")
      try fm.createSymbolicLink(at: alias, withDestinationURL: folder.deletingLastPathComponent())
      precondition(AppActivity.cacheDate(names: ["EditorLink"], root: root) == nil)
      print("PASS — cache activity fallback, alternate bundle name, future dates and symlinks")
    }
    precondition(AppActivity.intelOnly(["x86_64"]))
    precondition(!AppActivity.intelOnly(["x86_64", "arm64"]) && !AppActivity.intelOnly([]))
    let systemRoot = root.appendingPathComponent("Shared")
    let _ = try create("Shared/Example/fixture")
    let support = Scan.systemSupport(application, base: systemRoot)
    precondition(support.count == 1 && !support[0].canIncludeRelated)
    do {
      try support[0].validateMove()
      fatalError("Shared system data must remain read-only")
    } catch {}
    do {
      let target = try create("Sound.app/Contents/Info.plist")
      try PropertyListSerialization.data(
        fromPropertyList: [
          "CFBundleIdentifier": "com.apple.soundfixture", "CFBundlePackageType": "APPL",
        ], format: .xml, options: 0
      ).write(to: target)
      _ = try create("Shared/Sound/Presets/instrument")
      _ = try create("Shared/Sound/info")
      let sound = Item(root.appendingPathComponent("Sound.app"), "Applications")!
      let data = Scan.extras(sound, root: root, systemBase: systemRoot)
      precondition(data.count == 1 && data[0].reviewOnly && !data[0].canIncludeRelated)
      precondition(data[0].relatedSummary == "2 files · 2 folders")
      precondition(related[0].relatedSummary == "1 file · 0 folders")
      precondition(AppOrder.selectionLabel(["A", "B"]) == "A and B")
      precondition(AppOrder.selectionLabel(["A", "B", "C", "D"]) == "A, B and 2 more")
      let now = Date(timeIntervalSince1970: 50)
      precondition(AppActivity.validLaunch(now, now: now) == now)
      precondition(AppActivity.validLaunch(now.addingTimeInterval(1), now: now) == .distantPast)
      precondition(AppActivity.validLaunch(nil, now: now) == .distantPast)
      print("PASS — ignore future Spotlight dates for Last Used sorting")
      var background = sound
      background.spotlightLaunch = Date(timeIntervalSince1970: 100)
      background.sandboxActivity = Date(timeIntervalSince1970: 400)
      background.lastUsed = background.sandboxActivity!
      var unknown = sound
      unknown.lastUsed = .distantPast
      precondition(AppOrder.activityDate(background) == background.spotlightLaunch)
      precondition(AppOrder.lastUsedBefore(background, unknown) == true)
      precondition(AppOrder.lastUsedBefore(unknown, background) == false)
      precondition(AppOrder.lastUsedBefore(unknown, unknown) == nil)
      print(
        "PASS — protected Apple support data, related counts, selection names and Last Used ordering"
      )
    }
    do {
      let cacheURL = try create("Library/Caches/org.example.test/tmp")
      let cache = Item(cacheURL.deletingLastPathComponent(), "Related data")!
      let locked = Item(cache.url, "Shared app data")!
      let incomplete = Item(cache.url, "Related data", incomplete: true)!
      precondition(cache.recommendedForUninstall(exclusions: []))
      precondition(!cache.recommendedForUninstall(exclusions: [cacheURL.path]))
      precondition(!locked.recommendedForUninstall(exclusions: []))
      precondition(!incomplete.recommendedForUninstall(exclusions: []))
      precondition(!related[0].recommendedForUninstall(exclusions: []))
      let review = Store()
      review.rows = [application]
      review.selection.insert(application.id)
      precondition(review.sizingSelection)
      review.applyRelatedDefaults(related + [cache], owner: application)
      precondition(!review.sizingSelection && review.chosen.count == 2)
      precondition(review.selection == [application.id, cache.id])
      review.selectRelated(cache, selected: false)
      review.setUninstallSelection(application, selected: true)
      precondition(review.selection == [application.id])
      review.setUninstallSelection(application, selected: false)
      review.applyRelatedDefaults([cache], owner: application)
      precondition(review.selection.isEmpty)
      review.setUninstallSelection(application, selected: true)
      precondition(review.chosen.count == 2 && review.rows.count == 2)
      review.setUninstallSelection(application, selected: false)
      precondition(review.selection.isEmpty)
      review.related = [:]
      review.setUninstallSelection(application, selected: true)
      review.setUninstallSelection(application, selected: false)
      precondition(review.relatedScans.isEmpty && review.selection.isEmpty)
      try fm.removeItem(at: cache.url)
      print(
        "PASS — uninstall cache defaults, exclusions, cancellation, manual choices and reselection")
    }
    let preview = Store()
    preview.rows = [application]
    preview.related = [application.id: related]
    preview.selectRelated(related[0], selected: true)
    precondition(preview.selection.isEmpty)
    preview.selection = [application.id]
    preview.selectRelated(related[0], selected: true)
    preview.selectRelated(related[0], selected: true)
    precondition(preview.chosen.count == 2)
    preview.selectRelated(related[0], selected: false)
    precondition(preview.selection == [application.id])
    let preferences = UpdateReminders(Data())
    let muted = UpdateReminders(preferences.setting(application, ignored: true))
    precondition(muted.hides(application) && !preferences.hides(application))
    precondition(!UpdateReminders(muted.setting(application, ignored: false)).hides(application))
    print("PASS — app activity estimates, architectures, related data review and update reminders")
    var partial: Int32 = 0
    _ = footprint(root.path, &partial, { 1 })
    precondition(partial == 1)
    let background = BackgroundApp.parse(
      """
      Records for UID 42 : examples
      Type: app (0x2)
      Disposition: [disabled, allowed, not notified]
      URL: file:///Applications/Example.app/
      Records for UID 100 : different
      Type: app (0x2)
      URL: file:///Applications/Other.app/
      """, uid: 42)
    precondition(background.count == 1 && background.first?.allowed == true)
    let catalog = try Release.catalog(
      Data(
        """
        [{"token":"example","version":"3.0,25","homepage":"https://example.com/","artifacts":[{"app":["Example.app"],"target":"/Applications/Example.app"}]}]
        """.utf8))
    precondition(catalog["/Applications/Example.app"]?.version == "3.0")
    let cask = root.appendingPathComponent("Caskroom/example/2")
    try fm.createDirectory(at: cask, withIntermediateDirectories: true)
    try fm.createSymbolicLink(
      at: cask.appendingPathComponent("Example.app"), withDestinationURL: application.url)
    var candidate = application
    candidate.applyCatalog(nil)
    precondition(candidate.updateStatus == "Unknown")
    candidate.applyCatalog(catalog["/Applications/Example.app"])
    precondition(candidate.updateStatus == "Outdated")
    candidate.applyCatalog(Release(version: "2", homepage: URL(string: "https://example.com")!))
    precondition(candidate.updateStatus == "Up to Date" && candidate.release == nil)
    precondition(Item.versionNumber("v10.9") == "10.9" && Item.versionNumber("preview") == nil)
    var suggestion = application
    suggestion.resolveUpdate(catalog["/Applications/Example.app"])
    precondition(suggestion.suggestion?.version == "3.0" && suggestion.updateStatus == "Unknown")
    var bulk = UpdateSelection()
    bulk.set([suggestion], selected: true)
    precondition(bulk.ids.isEmpty)
    var identified = catalog["/Applications/Example.app"]!
    identified.requiredBundleID = "org.example.wrong"
    suggestion.resolveUpdate(identified)
    precondition(suggestion.release == nil && suggestion.suggestion == nil)
    identified.requiredBundleID = application.bundleID
    suggestion.resolveUpdate(identified)
    precondition(suggestion.release != nil && suggestion.updateStatus == "Outdated")
    identified.cask = "sublime-text"
    suggestion.resolveUpdate(identified)
    precondition(suggestion.inAppUpdate && suggestion.externalUpdate && suggestion.installer == nil)
    print("PASS — update identity, optional filename matches and in-app routing")
    var managed = application
    managed.release = catalog["/Applications/Example.app"]
    precondition(ManagedUpgrade.match(managed, prefix: root)?.token == "example")
    do {
      // Only the disposable app is changed. Exercise the actual upgrade verifier.
      let plan = ManagedUpgrade.match(managed, prefix: root)!
      let savedInfo = try Data(contentsOf: plist)
      try await SessionTests.managedBatch(managed, plan: plan, root: root)
      defer { try? savedInfo.write(to: plist) }
      func changeVersion(_ version: String, id: String = "org.example.test") -> (Bool, String) {
        var info = metadata
        info["CFBundleIdentifier"] = id
        info["CFBundleShortVersionString"] = version
        try! PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
        return (true, "")
      }
      // Run the real process adapter with a disposable package manager. The
      // first attempt restores the original directory after a failed swap.
      let tool = try create("bin/brew")
      let fixture = """
        #!/bin/sh
        set -eu
        cd "$(dirname "$0")/.."
        test "$*" = "upgrade --cask example"
        test -d Example.app && test -d staged
        mv Example.app previous
        mv staged Example.app
        if test -f fail-once; then
          mv Example.app staged
          mv previous Example.app
          rm fail-once
          exit 1
        fi
        """
      try fixture.write(to: tool, atomically: true, encoding: .utf8)
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
      let staged = root.appendingPathComponent("staged")
      try fm.copyItem(at: managed.url, to: staged)
      var next = metadata
      next["CFBundleShortVersionString"] = "3.0"
      try PropertyListSerialization.data(fromPropertyList: next, format: .xml, options: 0)
        .write(to: staged.appendingPathComponent("Contents/Info.plist"))
      _ = try create("fail-once")
      precondition(!plan.run(managed).0)
      let restoredInfo = try Data(contentsOf: plist)
      precondition(restoredInfo == savedInfo && Stamp(managed.url) == managed.stamp)
      precondition(plan.run(managed).0)
      try fm.moveItem(at: managed.url, to: staged)
      try fm.moveItem(at: root.appendingPathComponent("previous"), to: managed.url)
      print("PASS — disposable app swap, package manager rollback and verified retry")
      let failed = plan.run(managed) { _, _ in (false, "") }
      precondition(!failed.0 && !failed.1.isEmpty)
      precondition(!plan.run(managed) { _, _ in changeVersion("Build 2") }.0)
      precondition(!plan.run(managed) { _, _ in changeVersion("preview") }.0)
      try savedInfo.write(to: plist)
      precondition(!plan.run(managed) { _, _ in changeVersion("4", id: "org.example.other") }.0)
      try savedInfo.write(to: plist)
      let result = plan.run(managed) { _, args in
        precondition(args == ["upgrade", "--cask", "example"])
        return changeVersion("v3.0")
      }
      precondition(result.0)
      print("PASS — managed update rejects unchanged, nonnumeric and replaced apps and verifies retry")
    }
    managed.release?.cask = "../example"
    precondition(ManagedUpgrade.match(managed, prefix: root) == nil)
    let agent = try create("Library/LaunchAgents/org.example.test.plist")
    let agentData = try PropertyListSerialization.data(
      fromPropertyList: ["Label": "org.example.test"], format: .xml, options: 0)
    try agentData.write(to: agent)
    let map = LaunchAgent.overrides(
      "disabled services = {\n    \"org.example.test\" => disabled\n    \"another\" => enabled\n}")
    precondition(LaunchAgent.read(agent, overrides: map, root: root)?.disabled == true)
    precondition(LaunchAgent.read(agent, overrides: [:], root: root)?.disabled == false)
    precondition(LaunchAgent.read(plist, overrides: map, root: root) == nil)
    do {
      let url = try create("Library/LaunchAgents/org.example.control.plist")
      let data = try PropertyListSerialization.data(
        fromPropertyList: ["Label": "org.example.control", "Program": "/usr/bin/true"],
        format: .xml, options: 0)
      try data.write(to: url)
      func editable() -> Bool {
        ServiceInfo.inspect(url, system: false, overrides: [:], root: root)?.editable == true
      }
      precondition(editable())
      var serviceRow = Item(url, "Background services")!
      do {
        let unread = ServiceInfo.inspect(url, system: false, overrides: nil, root: root)!
        var unavailable = serviceRow
        unavailable.service = unread
        unavailable.allowed = unread.allowed
        precondition(!unavailable.startupEditable && unavailable.startupPermission == nil)
        precondition(!unavailable.matchesEnabledFilter)
        let defaults = ServiceInfo.inspect(url, system: false, overrides: [:], root: root)!
        precondition(defaults.known && defaults.allowed && defaults.editable)
      }
      let invocation = try PropertyListSerialization.data(
        fromPropertyList: ["Label": "org.example.control",
          "ProgramArguments": ["/Applications/VirtualBox.app/Contents/MacOS/VirtualBox", "ignored-token"]],
        format: .xml, options: 0)
      try invocation.write(to: url)
      serviceRow.service = ServiceInfo.inspect(url, system: false, overrides: [:], root: root)
      serviceRow.service?.lastExit = 1
      precondition(AppOrder.matches(serviceRow, terms: ["/applications", "macos"], startup: true))
      precondition(!AppOrder.matches(serviceRow, terms: ["ignored-token"], startup: true))
      precondition(!AppOrder.matches(serviceRow, terms: ["code"], startup: true))
      precondition(!AppOrder.matches(serviceRow, terms: ["/applications"]))
      precondition(AppOrder.search([serviceRow], terms: ["VrtlBx", "cntrl"], startup: true).count == 1)
      precondition(AppOrder.search([serviceRow], terms: ["xbltrv"], startup: true).isEmpty)
      precondition(!AppOrder.matches(application, terms: ["exampleorg"], fuzzy: true))
      precondition(!AppOrder.matches(serviceRow, terms: ["background"], startup: true))
      serviceRow.service?.registrationPath = "/Library/LaunchAgents/org.example.alias.plist"
      precondition(AppOrder.matches(serviceRow, terms: ["alias.plist"], startup: true))
      precondition(!AppOrder.matches(serviceRow, terms: ["control.plist"], startup: true))
      let nested = "Contents/Library/LoginItems/Example.app/Contents/MacOS/Example"
      let bundleData = try PropertyListSerialization.data(
        fromPropertyList: ["Label": "org.example.nested", "BundleProgram": nested],
        format: .xml, options: 0)
      try bundleData.write(to: url)
      serviceRow.service = ServiceInfo.inspect(url, system: false, overrides: [:], root: root, embedded: true)
      precondition(!serviceRow.startupEditable && serviceRow.service?.registrationPath == nil)
      precondition(AppOrder.matches(serviceRow, terms: ["loginitems/example.app"], startup: true))
      precondition(!AppOrder.matches(serviceRow, terms: ["launchagents"], startup: true))
      precondition(ServiceInfo.embeddedProgram("Contents/../bad") == nil)
      precondition(ServiceInfo.embeddedProgram("/Applications/Example.app") == nil)
      precondition(ServiceInfo.legacyAgent("com.google.keystone.agent", root: root) == nil)
      serviceRow.service?.known = false
      serviceRow.allowed = true
      precondition(serviceRow.matchesEnabledFilter && serviceRow.startupPermission == nil)
      print("PASS — original registration names, scoped bundled agents and default-enabled filter")
      var literal = serviceRow
      let sharedAgent = ServiceInfo(label: "org.z", name: "Shared", detail: "", allowed: true,
        editable: true, registrationPath: "/Library/LaunchAgents/org.z.plist")
      let personalAgent = ServiceInfo(label: "org.a", name: "Shared", detail: "", allowed: false,
        editable: true, registrationPath: "/Users/test/Library/LaunchAgents/org.a.plist")
      precondition(sharedAgent.precedes(personalAgent) && !personalAgent.precedes(sharedAgent))
      literal.service = ServiceInfo(label: "org.literal", name: "vrtlbx", detail: "", allowed: false, editable: false)
      precondition(AppOrder.search([serviceRow, literal], terms: ["vrtlbx"], startup: false).count == 1)
      try data.write(to: url)
      print("PASS — ordered Apps fallback, direct match priority and Startup executable without arguments")
      precondition(ServiceInfo.executable("/usr/bin/true", system: true))
      precondition(!ServiceInfo.executable("/usr/bin", system: true))
      precondition(!ServiceInfo.executable("relative", system: false))
      precondition(!ServiceInfo.executable(url.path, system: true))
      precondition(
        ServiceInfo.inspect(url, system: true, overrides: [:], root: root)?.editable == false)
      try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: url.path)
      precondition(!editable())
      try fm.removeItem(at: url)
      for label in [
        "com.apple.test", "com.teamviewer.test", "bad/label", "test\n", "name; echo", "test app",
        "-other",
      ] {
        precondition(LaunchAgent.systemCommand(label, enabled: false) == nil)
      }
      precondition(
        LaunchAgent.systemCommand("org.example.control", enabled: true)
          == "/bin/launchctl enable system/org.example.control")
      print("PASS — Startup validates file ownership, location, permissions and launch labels")
    }
    do {
      let nested = application.url.appendingPathComponent("Contents/PlugIns/CalendarWidget.appex")
      precondition(AppActivity.running(application.url, id: nil, bundle: nested, identifier: nil))
      precondition(
        !AppActivity.running(
          application.url, id: nil,
          bundle: root.appendingPathComponent("Example.app.old/Contents/A.appex"), identifier: nil))
      let data = Data(
        """
        [{"token":"domzilla-caffeine","version":"1.6.4","homepage":"https://example.com","artifacts":[{"target":"/Applications/Caffeine.app","app":["Caffeine.app"]}]},{"token":"caffeine","version":"1.1.4","homepage":"https://example.com","artifacts":[{"target":"/Applications/Caffeine.app","app":["Caffeine.app"]}]}]
        """.utf8)
      let match = try Release.catalog(data)["/Applications/Caffeine.app"]
      precondition(match?.requiredBundleID == "net.domzilla.caffeine" && match?.version == "1.6.4")
      var copy = application
      copy.installedVersion = "4.2.1"
      let build = Release(
        version: "4.2.1.100", homepage: URL(string: "https://example.com")!, cask: "wechat",
        requiredBundleID: copy.bundleID, build: "101")
      copy.resolveUpdate(build)
      precondition(
        copy.updateStatus == "Up to Date" && copy.suggestion == nil && copy.release == nil)
      print("PASS — active widgets, overlapping app filenames and verified packaging builds")
    }
    do {
      let data = Data(
        """
        [{"token":"arc","disabled":true,"disable_reason":"discontinued","version":"9.1,55","homepage":"https://example.org","artifacts":[{"target":"/Applications/Arc.app","app":["Arc.app"]}]},
          {"token":"utm","version":"5.0.9-2","homepage":"https://example.org","artifacts":[{"target":"/Applications/UTM.app","app":["UTM.app"]}]}]
        """.utf8)
      let catalog = try Release.inventory(data)
      precondition(
        catalog.releases.count == 1
          && catalog.discontinued == ["company.thebrowser.Browser": "9.1"])
      for (name, id) in [("Arc", "company.thebrowser.Browser"), ("UTM", "com.utmapp.UTM")] {
        let path = name + ".app"
        var info = metadata
        info["CFBundleIdentifier"] = id
        let target = try create(path + "/Contents/Info.plist")
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
          .write(to: target)
        var row = Item(root.appendingPathComponent(path), "Applications")!
        row.installedVersion = "5.0.9"
        row.resolveUpdate(
          catalog.releases["/Applications/" + path], discontinued: catalog.discontinued)
        precondition(
          row.updateFilter == "Up to Date" && row.release == nil && row.installer == nil)
        precondition(
          name == "Arc" ? row.retiredVersion == "9.1" : row.suggestion?.version == "5.0.9-2")
        var selection = UpdateSelection()
        selection.set([row], selected: true)
        precondition(selection.ids.isEmpty)
        row.resolveUpdate(nil)
        precondition(row.updateFilter == "Unknown" && row.retiredVersion == nil)
      }
      let nested = application.url.appendingPathComponent("Contents/Applications/Child.app")
      precondition(BackgroundApp.iconPath(nested) == application.id)
      precondition(BackgroundApp.iconPath(application.url) == application.id)
      print("PASS — discontinued apps, UTM revisions, bulk selection and nested startup icons")
    }
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    CleanupHistory.record(application, defaults: defaults)
    precondition(
      defaults.integer(forKey: "trashCount") == 1
        && defaults.integer(forKey: "trashBytes") == application.bytes)
    precondition(
      defaults.integer(forKey: "uninstalledCount") == 1
        && defaults.integer(forKey: "cleanedBytes") == 0)
    CleanupHistory.record(protectedItem, cleanup: true, defaults: defaults)
    CleanupHistory.record(protectedItem, cleanup: true, permanent: true, defaults: defaults)
    precondition(
      defaults.integer(forKey: "cleanedBytes") == 2 * protectedItem.bytes
        && defaults.integer(forKey: "trashCount") == 2
        && defaults.integer(forKey: "trashBytes") == application.bytes + protectedItem.bytes)
    precondition(
      StatusReading.panelMemory(3_400_000_000) == "3.17 GB"
        && StatusReading.panelMemory(1 << 30) == "1 GB")
    print("PASS — separate cleanup, Trash and uninstall totals and menu memory precision")
    defaults.removePersistentDomain(forName: suite)
    let refused = Store()
    refused.rows = [related[0]]
    refused.related = [application.id: related]
    refused.selection = [related[0].id]
    await refused.remove(quit: false)
    precondition(refused.message.contains("Kept related data") && fm.fileExists(atPath: extra.path))
    print(
      "PASS — managed cask matching, startup overrides, cleanup counters and orphaned selection refusal"
    )
    let apple = Data(
      #"{"results":[{"bundleId":"org.example.test","version":"3.2","releaseNotes":" Test notes ","trackViewUrl":"https://apps.apple.com/app/id123"}]}"#
        .utf8)
    let appleMatch = try Release.appleCatalog(apple, id: "org.example.test")
    let appleMiss = try Release.appleCatalog(apple, id: "org.example.other")
    precondition(appleMatch?.notes == "Test notes")
    do {
      let originals = ["org.example.test": appleMatch!]
      let sample = """
        <script type="application/json" id="serialized-server-data">{"data":[
          {"intent":{"$kind":"ProductPageIntent","platform":"mac","storefront":"hk","id":"123"},
          "data":{"lockup":{"adamId":"123","bundleId":"org.example.test"},
          "shelfMapping":{"mostRecentVersion":{"items":[{"primarySubtitle":"Version 3.10","text":"Current"}]},
          "history":{"items":[{"primarySubtitle":"Version 99.0"}]}}}}]}</script>
        """
      func page(_ text: String) -> Release? {
        Release.macPageUpdate(Data(text.utf8), bundle: "org.example.test", country: "hk", original: appleMatch!)
      }
      let latest = page(sample)
      precondition(latest?.version == "3.10" && latest?.homepage == appleMatch?.homepage && latest?.notes == "Current")
      for (value, replacement) in [("mac","phone"), ("hk","us"), ("123","456"),
        ("org.example.test","other"), ("3.10","3.1"), ("3.10","4.1 beta"),
        ("mostRecentVersion","older"), ("</script>","")] {
        precondition(page(sample.replacingOccurrences(of: value, with: replacement)) == nil)
      }
      print("PASS — Mac product version validates platform, storefront, product, bundle and current shelf")
      func updated(
        _ version: String, _ product: String = "123", _ bundle: String = "org.example.test"
      ) -> Release? {
        let json =
          #"{"results":[{"bundleId":"\#(bundle)","version":"\#(version)","trackViewUrl":"https://apps.apple.com/app/id\#(product)"}]}"#
        return Release.newerAppleRecords(Data(json.utf8), originals: originals)["org.example.test"]
      }
      precondition(updated("3.10")?.version == "3.10")
      precondition(updated("3.1") == nil && updated("3.2") == nil)
      precondition(updated("4.0", "456") == nil && updated("4.0", "123", "other.bundle") == nil)
      precondition(Release.newerAppleRecords(Data(), originals: originals).isEmpty)
      let editions = Data("""
        {"results":[
          {"trackName":"Extractor Pro","bundleId":"org.example.test.pro","version":"6.6.5","trackViewUrl":"https://apps.apple.com/app/id456"},
          {"trackName":"Extractor","bundleId":"org.example.test","version":"6.4.4","trackViewUrl":"https://apps.apple.com/app/id123"}
        ]}
        """.utf8)
      let mixed = Data("""
        {"results":[{"version":"bad"},
          {"bundleId":"org.example.test","trackId":456,"version":"9","trackViewUrl":"https://apps.apple.com/app/id123"},
          {"bundleId":"org.example.test","trackId":123,"version":"4.1","trackViewUrl":"https://apps.apple.com/app/id123"}]}
        """.utf8)
      precondition(Release.newerAppleRecords(mixed, originals: originals)["org.example.test"]?.version == "4.1")
      let batches = Release.productBatches((1...101).map(String.init) + ["1"])
      precondition(batches.map(\.count) == [50,50,1] && Set(batches.joined()).count == 101)
      print("PASS — mixed App Store entries, conflicting product ID and catalog batches above 50")
      let matching = Release.newerAppleRecords(editions, originals: originals)
      precondition(matching.count == 1 && matching["org.example.test"]?.version == "6.4.4")
      print("PASS — a newer Pro edition in the same response cannot substitute for the installed edition")
      print("PASS — App Store product and bundle agreement, newer version and lookup fallback")
    }
    precondition(appleMatch?.version == "3.2" && appleMatch?.installer == nil && appleMiss == nil)
    precondition(
      appleMatch?.storeProductPage?.absoluteString == "macappstore://apps.apple.com/app/id123")
    for bad in [
      "https://example.com/id123", "https://apps.apple.com/idFake",
      "https://apps.apple.com:8080/id123",
    ] {
      precondition(Release(version: "3", homepage: URL(string: bad)!).storeProductPage == nil)
    }
    let storePlist = try create("StoreExample.app/Contents/Info.plist")
    _ = try create("StoreExample.app/Contents/_MASReceipt/receipt")
    var storeMetadata = metadata
    storeMetadata["CFBundleShortVersionString"] = "2.0"
    func saveVersion() throws {
      try PropertyListSerialization.data(fromPropertyList: storeMetadata, format: .xml, options: 0)
        .write(to: storePlist)
    }
    try saveVersion()
    var example = Item(root.appendingPathComponent("StoreExample.app"), "Updates Available")!
    precondition(AppOrder.visible("com.tw93.MoleApp", includeMole: true))
    precondition(!AppOrder.visible("com.tw93.MoleApp", includeMole: false))
    precondition(AppOrder.visible("org.example.MoleApp", includeMole: false))
    precondition(AppActivity.menuBarOnly("1") && AppActivity.menuBarOnly(true))
    precondition(!AppActivity.menuBarOnly("0") && !AppActivity.menuBarOnly(nil))
    let duplicateApps = [application.url, example.url]
    precondition(Scan.sharesIdentifier(application, with: duplicateApps))
    precondition(!Scan.sharesIdentifier(application, with: [application.url]))
    let protectedData = Scan.extras(application, root: root, inventory: duplicateApps)
    precondition(protectedData.contains { $0.group == "Shared app data" })
    precondition(!protectedData.contains(where: \.canIncludeRelated))
    for shared in protectedData where shared.group == "Shared app data" {
      precondition(shared.relatedCounts != nil)
      do {
        try shared.validateMove()
        fatalError("shared app data accepted")
      } catch {}
    }
    print(
      "PASS — duplicate app identifiers protect shared files and text menu bar flags are recognized"
    )
    var menuBarFixture = example
    menuBarFixture.spotlightLaunch = .distantPast
    menuBarFixture.sandboxActivity = nil
    menuBarFixture.lastUsed = Date()
    menuBarFixture.menuBarApp = true
    precondition(AppOrder.activityDate(menuBarFixture) == .distantPast)
    menuBarFixture.spotlightLaunch = menuBarFixture.installed.addingTimeInterval(2)
    precondition(AppOrder.activityDate(menuBarFixture) == .distantPast)
    var foreground = menuBarFixture
    foreground.menuBarApp = false
    foreground.lastUsed = menuBarFixture.spotlightLaunch
    precondition(AppOrder.lastUsedBefore(foreground, menuBarFixture) == true)
    precondition(AppOrder.lastUsedBefore(menuBarFixture, foreground) == false)
    menuBarFixture.spotlightLaunch = .distantPast
    print("PASS — background-only launch does not rank a resident app above dated apps")
    menuBarFixture.sandboxActivity = Date(timeIntervalSince1970: 1)
    precondition(AppOrder.activityDate(menuBarFixture) == menuBarFixture.sandboxActivity)
    let sandboxPref = try create(
      "Library/Containers/org.sandbox.fixture/Data/Library/Preferences/org.sandbox.fixture.plist")
    let expectedModification = try sandboxPref.resourceValues(forKeys: [.contentModificationDateKey]
    )
    .contentModificationDate!
    let detectedActivity = AppActivity.date(
      "org.sandbox.fixture", lastLaunch: .distantPast, root: root)
    let container = root.appendingPathComponent("Library/Containers/org.sandbox.fixture")
    let containerDate = try container.resourceValues(forKeys: [.contentModificationDateKey])
      .contentModificationDate!
    precondition(abs(detectedActivity.timeIntervalSince(containerDate)) < 0.000001)
    do {
      let prefix = "Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/"
      let id = "org.Example.Slides"
      let earlier = Date(timeIntervalSince1970: 1672709797)
      let later = Date(timeIntervalSince1970: 1764122829)
      let folder = root.appendingPathComponent("Library/Containers/" + id)
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      try fm.setAttributes([.modificationDate: earlier], ofItemAtPath: folder.path)
      func activity() -> Date { AppActivity.date(id, lastLaunch: .distantPast, root: root) }
      precondition(activity() == earlier)
      for suffix in ["sfl2", "sfl3", "sfl4"] {
        let index = try create(prefix + id.lowercased() + "." + suffix)
        try fm.setAttributes([.modificationDate: later], ofItemAtPath: index.path)
        precondition(activity() == later)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(3600)], ofItemAtPath: index.path)
        precondition(activity() == earlier)
      }
      precondition(AppActivity.recentDocumentDate("../invalid", root: root, now: Date()) == nil)
      let link = root.appendingPathComponent(prefix + "org.other.link.sfl4")
      try fm.createSymbolicLink(at: link, withDestinationURL: sandboxPref)
      precondition(AppActivity.recentDocumentDate("org.other.link", root: root, now: Date()) == nil)
      print("PASS — recent document index format, casing, future dates and symlink rejection")
      let saved = root.appendingPathComponent("Library/Saved Application State/" + id + ".savedState")
      try fm.createDirectory(at: saved, withIntermediateDirectories: true)
      try fm.setAttributes([.modificationDate: later], ofItemAtPath: saved.path)
      precondition(activity() == later)
      try fm.setAttributes([.modificationDate: later], ofItemAtPath: folder.path)
      _ = try create("Library/Containers/" + id + "/Data/Library/Preferences/" + id + ".plist")
      try fm.setAttributes([.modificationDate: earlier], ofItemAtPath: folder.path)
      precondition(activity() == later)
      print("PASS — saved state and container dates ignore a background sandbox preference rewrite")
    }
    let menuActivity = AppActivity.menuActivity(
      "org.sandbox.fixture", preference: expectedModification, root: root)
    precondition(abs(menuActivity!.timeIntervalSince(containerDate)) < 0.000001)
    precondition(
      AppActivity.menuActivity("org.sandbox.fixture", preference: nil, root: root) == nil)
    precondition(
      abs(
        AppActivity.sandboxDate("org.sandbox.fixture", root: root)!.timeIntervalSince(
          expectedModification)) < 0.000001)
    do {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = TimeZone(secondsFromGMT: 0)!
      let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23))!
      let august = calendar.date(from: DateComponents(year: 2026, month: 8, day: 28))!
      let november = calendar.date(from: DateComponents(year: 2026, month: 11, day: 26))!
      precondition(AppActivity.elapsed(august, now: now, calendar: calendar).month == -3)
      precondition(AppActivity.elapsed(november, now: now, calendar: calendar).weekOfMonth == -3)
      print("PASS — Last Used reports completed months and weeks")
    }
    print("PASS — inventory scope, menu bar sorting and sandbox activity timestamps")
    precondition(example.fromStore && !example.storefrontIdentified)
    example.resolveStoreLookup(appleMatch)
    precondition(example.updateStatus == "Unknown" && example.suggestion?.version == "3.2")
    var receiptSelection = UpdateSelection()
    receiptSelection.set([example], selected: true)
    precondition(receiptSelection.ids.isEmpty && example.installer == nil)
    example.storefrontIdentified = true
    example.resolveStoreLookup(appleMatch)
    precondition(example.updateStatus == "Outdated" && example.suggestion == nil)
    print("PASS — receipt-only results remain reviewable outside bulk updates")
    precondition(example.updatePage == appleMatch?.storeProductPage)
    precondition(Item.updateInventory([application, example]).map(\.id) == [example.id])
    precondition(Item.updateInventory([application]).count == 1)
    var alsoKnown = application
    alsoKnown.catalogued = true
    precondition(Item.updateInventory([alsoKnown, example]).count == 2)
    print("PASS — Updates omits an unmatched duplicate only when another copy has an update")
    let pending = Store()
    pending.rows = [example]
    pending.pendingStoreUpdates = [example.id]
    pending.updateSelection.set([example], selected: true)
    pending.reconcileStoreUpdates()
    precondition(pending.updateSelection.ids.contains(example.id))
    storeMetadata["CFBundleShortVersionString"] = "3.2"
    try saveVersion()
    pending.reconcileStoreUpdates()
    precondition(pending.rows.first?.updateStatus == "Up to Date")
    precondition(pending.pendingStoreUpdates.isEmpty && pending.updateSelection.ids.isEmpty)
    print("PASS — App Store product links and changed installed versions after returning")
    for (token, suffix) in [("utm", "-2"), ("wechat", ".100")] {
      var testApp = application
      testApp.installedVersion = "4.2.1"
      testApp.resolveUpdate(
        Release(
          version: "4.2.1" + suffix, homepage: URL(string: "https://example.com")!, cask: token,
          requiredBundleID: testApp.bundleID))
      precondition(testApp.release == nil && testApp.suggestion != nil)
      testApp.resolveUpdate(
        Release(
          version: "4.2.2" + suffix, homepage: URL(string: "https://example.com")!, cask: token,
          requiredBundleID: testApp.bundleID))
      precondition(testApp.release != nil && testApp.suggestion == nil)
    }
    print("PASS — ambiguous packaging revisions stay out of bulk actions")
    var first = application
    var second = Item(keep, "Test")!
    first.release = catalog["/Applications/Example.app"]
    second.release = first.release
    var updates = UpdateSelection()
    updates.set([first, second, protectedItem, candidate], selected: true)
    precondition(updates.ids == [first.id, second.id])
    updates.set([first], selected: false)
    precondition(updates.ids == [second.id])
    updates.set([first, second], selected: false)
    precondition(updates.ids.isEmpty)
    let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let package = Installer(["url": "https://example.com/example.zip", "sha256": hash])!
    try await SessionTests.installerTransfer(package, root: root)
    let testFile = try create("example.zip")
    try Data("abc".utf8).write(to: testFile)
    try package.verify(testFile)
    try Data("different".utf8).write(to: testFile)
    do {
      try package.verify(testFile)
      fatalError("accepted modified file")
    } catch {}
    precondition(Installer(["url": "https://example.com/", "sha256": "no_check"]) == nil)
    print("PASS — update selection, filtered deselection, valid and invalid checksums")
    let browser = try create("Library/Caches/Google/data")
    precondition(Item(browser.deletingLastPathComponent(), "")!.held(by: ["com.google.chrome"]))
    let helpers = [
      "999991 512 5.0 /Applications/Test App.app/Contents/MacOS/Test App",
      "999995 256 2.0 /Applications/Test App.app/Contents/Helper.app/Contents/MacOS/helper",
    ]
    let grouped = Proc.grouped(helpers.compactMap { Proc($0[...]) })
    precondition(grouped.count == 1 && grouped[0].rss == 768 * 1024 && grouped[0].cpu == 7)
    precondition(TaskFacts.read(0) == nil && TaskFacts.read(-1) == nil)
    guard let thisTask = TaskFacts.load(Int(getpid())), let again = TaskFacts.read(Int(getpid()))
    else {
      fatalError("Could not inspect the test process")
    }
    precondition(thisTask.matches(again) && thisTask.terminableApp() == nil)
    do {
      var probeRow = Proc(Substring("\(getpid()) 16 0.1 fixture"))!
      var birth: UInt64 = 0
      precondition(processEnergy(getpid(), &birth) >= 0 && birth > 0)
      precondition(!probeRow.hasCurrentLifetime)
      probeRow.launchTime = birth
      precondition(probeRow.hasCurrentLifetime && TaskFacts.inspect(probeRow).0?.pid == Int(getpid()))
      probeRow.launchTime = birth + 1
      let stale = TaskFacts.inspect(probeRow)
      precondition(stale.0 == nil && stale.1 == nil && probeRow.revealPath == nil)
    }
    precondition(
      thisTask.snapshot.threads > 0 && !thisTask.executable.isEmpty && thisTask.metadata.count == 8)
    var labelled = thisTask
    labelled.service = "application.org.example.Editor.123"
    precondition(labelled.serviceLabel == "org.example.Editor.123")
    labelled.service = "application.org.example.Editor.123.456"
    precondition(labelled.serviceLabel == "Editor.123.456")
    precondition(labelled.metadata.contains { $0.1 == labelled.service })
    precondition(
      thisTask.snapshot.descriptorCapacity >= thisTask.snapshot.descriptors
        && thisTask.snapshot.descriptors > 0)
    precondition(thisTask.fileCapacity == String(thisTask.snapshot.descriptorCapacity))
    precondition(thisTask.metadata[1].1 == String(thisTask.snapshot.descriptors))
    print(
      "PASS — process inspector distinguishes descriptor counts and capacity, and shortens launch labels"
    )
    labelled.service = "org.example.application.worker"
    precondition(labelled.serviceLabel == labelled.service)
    let inspector = ProcessDetails(group: grouped[0], members: grouped, close: {})
    precondition(inspector.summary.contains(StatusReading.memory(grouped[0].rss)))
    print("PASS — inspector uses table memory units and preserves service identifiers")
    if let parent = TaskFacts.read(Int(getppid())) { precondition(!thisTask.matches(parent)) }
    precondition(grouped[0].executableName == "Test App")
    print("PASS — process snapshot, group identity, self-protection and metadata")
    var groupRows = helpers.compactMap { Proc($0[...]) }
    groupRows[1].rss = 5_000_000
    let appGroup = Proc.grouped(groupRows)[0]
    let inspection = ProcessInspection(group: appGroup, snapshot: groupRows)
    groupRows.removeAll()
    precondition(inspection.members.count == 2 && inspection.members.first?.id == 999995)
    precondition(inspection.group.id == 999991 && inspection.group.displayPID == 999995)
    precondition(inspection.group.matchesSearch("999995"))
    precondition(inspection.group.matchesSearch("999991"))
    precondition(!inspection.group.matchesSearch("99999"))
    precondition(inspection.group.matchesSearch("tEsT aPp"))
    var alphabetical = inspection.group
    alphabetical.name = "accountsd"
    precondition(Proc.nameOrder(alphabetical, inspection.group))
    precondition(!Proc.nameOrder(inspection.group, alphabetical))
    precondition(StatusReading.memoryDetail(used: 13 * 1_073_741_824, swap: 5 * 1_073_741_824)
      == "13.00 GB · 5 GB swap")
    let help = StatusReading.memoryHelp(Sample(), dram: nil)
    precondition(help.split(separator: "\n").count == 3)
    precondition(StatusReading.memoryHelp(Sample(), dram: 1.5) == help + "\n" + localized("Memory Power") + " " + ChipPower.label(1.5))
    let path = "/Applications/Test App.app/Contents/MacOS/Test App"
    let serviceLine = " 999991   1 _example 08-19:33:30 " + path
    let serviceInfo = ProcessOverview(serviceLine, row: alphabetical, children: 2)
    precondition(serviceInfo?.owner == "_example" && serviceInfo?.parent == 1)
    precondition(serviceInfo?.elapsed == "8d 19h" && serviceInfo?.children == 2)
    precondition(ProcessOverview(serviceLine + " --argument", row: alphabetical, children: 0) == nil)
    precondition(ProcessOverview("7 1 _example 01:00 " + path, row: alphabetical, children: 0) == nil)
    precondition(ProcessOverview("999991 1 _example 03:58 " + path, row: alphabetical, children: 0)?.elapsed == "3m")
    precondition(StatusReading.memory(1005 * 1_048_576) == "1005 MB")
    print("PASS — display-only process metadata rejects different PIDs, arguments and changed paths")
    let single = ProcessDetails(group: alphabetical, members: [alphabetical], close: {})
    precondition(single.summary.hasPrefix("PID " + String(alphabetical.id) + " · "))
    print("PASS — exact process IDs, case-insensitive name order, single process summary and whole GB swap")
    let panel = ProcessDetails(group: inspection.group, members: inspection.members, close: {})
    precondition(panel.current.id == 999995 && panel.summary.hasPrefix("2 processes"))
    precondition(panel.summary.contains("Part of Test App"))
    print("PASS — process inspector keeps the selected snapshot and shows the largest helper")
    let old = Proc.Counter(start: 42, energy: 10)
    let next = Proc.Counter(start: 42, energy: 2_000_010)
    precondition(next.power(since: old, seconds: 2) == 1)
    precondition(next.power(since: Proc.Counter(start: 33, energy: 0), seconds: 2) == nil)
    precondition(ChipPower.watts(12, 8, 2) == 2)
    precondition(ChipPower.watts(0, -1, 2) == nil)
    precondition(ChipPower.watts(5, 7, 2) == nil)
    precondition(ChipPower.watts(8, 7, 0) == nil)
    precondition(ChipPower.watts(8, 7, 60) == nil)
    let startClock = ClockTotals(weighted: 12, ticks: 5)
    let endClock = ClockTotals(weighted: 19, ticks: 7)
    precondition(ClockReadout.label("GPU", endClock, startClock).contains("3.50 GHz"))
    precondition(ClockReadout.label("GPU", startClock, endClock).isEmpty)
    precondition(ClockReadout.label("GPU", startClock, startClock).isEmpty)
    let before = ChipEnergy(cpu: 20, gpu: 2, dram: -1, ane: 1)
    let after = ChipEnergy(cpu: 24, gpu: 3, dram: -1, ane: 1.5)
    let power = ChipPower.delta(after, before, 2)
    precondition(power.cpu == 2 && power.gpu == 0.5 && power.dram == nil)
    precondition(power.ane == 0.25 && ChipPower.delta(before, after, 2).ane == nil)
    precondition(StatusReading.memory(3_400_000_000) == "3.2 GB")
    precondition(StatusReading.loadLabel([12, 14, 15, 15, 16, 43], current: 43) == "idle")
    precondition(StatusReading.loadLabel([0, 44, 45, 46, 47, 48, 49], current: 49) == "busy")
    precondition(StatusReading.loadLabel([], current: -1) == "Unavailable")
    precondition(GPUReading.mean([0, nil, 8, 12, 0, 20, 0, 16]) == 8)
    precondition(GPUReading.mean([nil, -1, .nan, 101, .infinity]) == nil)
    precondition(GPUReading.mean([0, 100]) == 50)
    print("PASS — GPU interval averages keep idle samples and skip unavailable counters")
    precondition(
      StatusReading.memoryDetail(used: 13 * 1_073_741_824, swap: 3_006_477_107)
        == "13.00 GB · 2.8 GB swap")
    precondition(
      StatusReading.storageDescription(
        capacity: 500_000_000_000, free: 80_000_000_000, rates: "Read 1 MB/s")
        == "80 GB Free, 420 GB used · 84%, 500 GB, Read 1 MB/s")
    precondition(
      StatusReading.storageDescription(capacity: 0, free: 0, rates: "")
        == "Measuring disk activity…")
    print("PASS — Status sustained load labels, memory precision and storage accessibility")
    let sampledAt = Date()
    do {
      var shared = Sample()
      shared.time = sampledAt
      shared.cpu = 47
      shared.sensors.cpu = 52
      shared.sensors.gpu = 48
      shared.ram = Double(ProcessInfo.processInfo.physicalMemory) / 2
      var display = ["CPU usage": "1%", "Fan speed": "900"]
      let frame = MenuFrame(shared)
      frame.apply(to: &display, slots: ["CPU usage", "Memory usage", "Chip temperature"], now: sampledAt)
      precondition(display == ["CPU usage":"47%", "Memory usage":"50%", "Chip temperature":"52°C", "Fan speed":"900"])
      display = [:]
      frame.apply(to: &display, slots: ["CPU usage"], now: sampledAt.addingTimeInterval(2))
      precondition(display.isEmpty && HardwareFeed.reusable(age: 0.2))
      precondition(!HardwareFeed.reusable(age: -1) && !HardwareFeed.reusable(age: 0.75))
      print("PASS — shared monitor frame, selected metrics and stale reading rejection")
      let cpu = MenuCPU(percent: 37, sampled: sampledAt)
      precondition(cpu.current(at: sampledAt.addingTimeInterval(1)) == 37)
      precondition(cpu.current(at: sampledAt.addingTimeInterval(2)) == nil)
      precondition(cpu.current(at: sampledAt.addingTimeInterval(-1)) == nil)
      precondition(MenuReadings.read(["CPU usage"], cpu: 37)["CPU usage"] == "37%")
      precondition(MenuCPU(percent: -1, sampled: sampledAt).current(at: sampledAt) == nil)
      print("PASS — compact panel shares the strip reading and rejects stale CPU samples")
      var card = Sample()
      card.cpu = 45
      card.time = sampledAt
      var rows = Sample()
      rows.dashboardIDs = [123]
      card.copyProcesses(from: rows)
      precondition(card.dashboardIDs == [123] && card.cpu == 45 && card.time == sampledAt)
      precondition(ProcessFeed.reusable(sampledAt, now: sampledAt.addingTimeInterval(1)))
      precondition(!ProcessFeed.reusable(sampledAt, now: sampledAt.addingTimeInterval(2)))
      precondition(!ProcessFeed.reusable(sampledAt, now: sampledAt.addingTimeInterval(-1)))
      print("PASS — independent process refresh preserves live dashboard values and timestamps")
    }
    do {
      var sample = Sample()
      sample.time = sampledAt
      sample.cpu = 37
      sample.link.kind = "Wi-Fi"
      sample.link.device = "fixture"
      sample.dashboardIDs = [1234]
      let snapshot = DashboardCache.Snapshot(sample: sample, histories: [[], [22], [53]],
        downHistory: [44], upHistory: [10], diskRead: "", diskWrite: "", peaks: [],
        watts: ChipPower(), clocks: ClockReadout())
      let first = MenuPanel.initialPreview(panel: nil, dashboard: snapshot, now: sampledAt)!
      precondition(first.sample.cpu == 37 && first.sample.link.kind == "Wi-Fi")
      precondition(first.sample.dashboardIDs.isEmpty && first.sample.link.device.isEmpty)
      precondition(first.memory == [53] && first.uploads == [10] && first.devices.isEmpty)
      precondition(MenuPanel.initialPreview(panel: first, dashboard: snapshot,
        now: sampledAt.addingTimeInterval(15)) == nil)
      precondition(MenuPanel.initialPreview(panel: nil, dashboard: snapshot,
        now: sampledAt.addingTimeInterval(-1)) == nil)
      print("PASS — menu opens from recent dashboard metrics without process or link details")
    }
    precondition(!DashboardCache.shouldThrottle(visible: true, minimized: false, exposed: true))
    precondition(DashboardCache.shouldThrottle(visible: true, minimized: false, exposed: false))
    precondition(DashboardCache.shouldThrottle(visible: true, minimized: true, exposed: true))
    precondition(DashboardCache.shouldThrottle(visible: false, minimized: false, exposed: true))
    print("PASS — visible Status keeps its sampling cadence independently of app focus")
    precondition(DashboardCache.fresh(sampledAt, now: sampledAt.addingTimeInterval(3)))
    precondition(!DashboardCache.fresh(sampledAt, now: sampledAt.addingTimeInterval(15)))
    precondition(!DashboardCache.fresh(sampledAt, now: sampledAt.addingTimeInterval(-1)))
    print("PASS — short-lived Status snapshots expire and reject backward clock changes")
    precondition(StatusReading.utilization(41) == "busy")
    print("PASS — Neural Engine energy delta, process memory and CPU labels")
    let fallback = SystemFootprints(
      """
      PID MEM COMMAND
      999986 424M helper
      999985 1.5G Other App
      999984 224K service
      999983 nanG bad
      999982 800X unknown
      """, sampled: 0)
    precondition(fallback.bytes(pid: 999986, executable: "helper") == 424 * 1_048_576)
    precondition(fallback.bytes(pid: 999985, executable: "Other App") == 1536 * 1_048_576)
    precondition(fallback.bytes(pid: 999984, executable: "service") == 224 * 1024)
    precondition(fallback.bytes(pid: 999986, executable: "replacement") == nil)
    precondition(fallback.bytes(pid: 999983, executable: "bad") == nil)
    precondition(fallback.bytes(pid: 999982, executable: "unknown") == nil)
    precondition(
      Proc("999986 128 0.0 /usr/libexec/helper", fallback: fallback)?.rss == 424 * 1_048_576)
    precondition(Proc("999986 128 0.0 /usr/libexec/other", fallback: fallback)?.rss == 128 * 1024)
    print("PASS — system memory fallback matches executable and PID, rejects malformed readings")
    precondition(StatusReading.memory(12_000_000) == "11 MB")
    let shortened = SystemFootprints("999981 16M filecoordination", sampled: 0,
      listing: "999981 /usr/sbin/filecoordinationd", capturedAt: 200)
    precondition(shortened.bytes(pid: 999981, executable: "filecoordinationd", started: { _ in 100 }) == 16 * 1_048_576)
    precondition(shortened.bytes(pid: 999981, executable: "filecoordinationX", started: { _ in 100 }) == nil)
    precondition(shortened.bytes(pid: 999981, executable: "filecoordinationd", started: { _ in 201 }) == nil)
    precondition(shortened.bytes(pid: 999981, executable: "filecoordinationd", started: { _ in nil }) == nil)
    print("PASS — truncated top names require the full executable and a matching process lifetime")
    let lowResident = Proc("999986 128 0.0 /usr/libexec/helper", fallback: fallback)!
    precondition(lowResident.rss == 424 * 1_048_576)
    do {
      let rows = helpers.compactMap { Proc($0[...]) }
      let separate = Proc.attributed(rows) { $0 }
      precondition(Proc.grouped(separate).count == 1 && separate[1].ownerAppPID == rows[0].id)
      let other = Proc("999992 100 0.0 /Applications/Test App.app/Contents/MacOS/Test App")!
      let ambiguous = Proc.attributed(rows + [other]) { $0 }
      precondition(ambiguous[1].ownerAppPID == rows[1].id)
      var oldHelper = rows[1]
      oldHelper.separateFramework = "old-version"
      precondition(Proc.grouped(Proc.attributed([rows[0], oldHelper]) { $0 }).count == 2)
      print(
        "PASS — self-owned nested helpers, ambiguous app instances and measured process visibility")
    }
    do {
      var initial = lowResident
      initial.launchTime = 12
      var updated = initial
      updated.cpu = 17
      updated.rss = 80_000_000
      updated.powerScore = 4.5
      updated.milliwatts = 101
      let rows = Proc.refreshingMetrics([initial, grouped[0]], from: [grouped[0], updated])
      precondition(rows.map(\.id) == [initial.id, grouped[0].id])
      precondition(rows[0].cpu == 17 && rows[0].rss == updated.rss)
      precondition(rows[0].powerScore == 4.5 && rows[0].milliwatts == 101)
      updated.launchTime = 13
      precondition(Proc.refreshingMetrics([initial], from: [updated])[0].powerScore == nil)
      let lost = Proc.refreshingMetrics([initial], from: [updated])[0]
      precondition(!lost.metricsAvailable && lost.cpu == 0 && lost.rss == 0)
      precondition(Proc.refreshingMetrics([lost], from: [initial])[0].metricsAvailable)
      print("PASS — unavailable metrics on missing or reused hovered rows and recovery")
      print("PASS — hovered process rows update readings in place and reject reused PIDs")
    }
    var idle = Proc("999987 128 0.0 /usr/libexec/example")!
    do {
      var rows = (0..<100).map { index -> Proc in
        var r = lowResident
        r.id = 900000 + index
        return r
      }
      rows += [idle, grouped[0]]
      let first = Proc.dashboardRows(rows, ownPID: grouped[0].id)
      precondition(first.count == 100 && !first.contains(idle.id) && !first.contains(grouped[0].id))
      rows[100].cpu = 0.004
      precondition(Proc.dashboardRows(rows).contains(idle.id))
      rows[100].cpu = 0
      precondition(!Proc.dashboardRows(rows).contains(idle.id))
      rows[100].advancedCPUTime = true
      precondition(Proc.dashboardRows(rows).contains(idle.id))
      rows[100].advancedCPUTime = false
      precondition(!Proc.dashboardRows(rows).contains(idle.id))
      var a = idle, b = idle
      a.name = "Sample10"
      b.name = "sample2"
      precondition(Proc.nameOrder(a, b))
      print("PASS — sub-display CPU bursts expire at idle and process names use lexical ordering")
      for (name, exe) in [
        ("Sublime Text", "sublime_text"), ("Android Studio", "studio"),
        ("Microsoft Teams", "MSTeams"), ("\u{200e}WhatsApp", "WhatsApp"),
      ] {
        let line = "990001 100 0 /Applications/\(name).app/Contents/MacOS/\(exe)"
        precondition(Proc(line[...])!.secondaryName == nil)
      }
      var short = [CChar](repeating: 0, count: 64)
      precondition(processShortName(getpid(), &short, 64) == 1 && !String(cString: short).isEmpty)
      precondition(processShortName(getpid(), &short, 1) == 0)
      let widget = Proc(
        "999999 100 0 /Applications/Example.app/Contents/PlugIns/CalendarWidget.appex/Contents/MacOS/CalendarWidget"
      )!
      precondition(
        widget.name == "CalendarWidget" && widget.bundlePath == "/Applications/Example.app")
      print("PASS — independent widget labels and bounded system process names")
      var named = Proc("990000 200 0 /Applications/Tool.app/Contents/MacOS/tool-agent")!
      named.applyAppName("Tool Center")
      precondition(named.accessibleName == "Tool Center, tool-agent")
      named.applyAppName("Tool-Agent")
      precondition(named.secondaryName == nil)
      let measured = Proc.Counter(
        start: 42, energy: 0, cpuTicks: UInt64((3 / Proc.Counter.secondsPerTick).rounded()))
      precondition(abs(measured.utilization(since: old, seconds: 2)! - 150) < 0.001)
      precondition(measured.utilization(since: nil, seconds: 2) == nil)
      precondition(
        measured.utilization(since: Proc.Counter(start: 43, energy: 0), seconds: 2) == nil)
      print("PASS — process names, memory rank, activity expiry and multi-core CPU intervals")
    }
    idle.launchTime = 111
    let pinnedProcess = ProcessPin(idle)
    let pinRows = [grouped[0], idle]
    precondition(ProcessPin.ordered(pinRows, pins: [pinnedProcess]).first?.id == idle.id)
    precondition(ProcessPin.ordered(pinRows, pins: []).first?.id == grouped[0].id)
    idle.representativePID = 999984
    precondition(ProcessPin(idle) == pinnedProcess)
    precondition(ProcessQuitRequest.make(idle, forced: true) == nil)
    idle.representativePID = nil
    idle.launchTime = 112
    precondition(ProcessPin(idle) != pinnedProcess)
    precondition(
      StatusReading.utilization(19) == "idle" && StatusReading.utilization(33) == "normal")
    print(
      "PASS — process pins follow grouped rows, preserve sorting and reject recycled identifiers")
    let attributed = Proc.attributed([idle, grouped[0]]) { _ in grouped[0].id }
    let combined = Proc.grouped(attributed)
    precondition(combined.count == 1 && combined[0].id == grouped[0].id)
    precondition(combined[0].rss == idle.rss + grouped[0].rss)
    precondition(
      attributed[0].bundlePath == nil && attributed[0].groupKey == attributed[1].groupKey)
    do {
      let owner = Proc("991005 16 0.1 /Applications/Example.app/Contents/MacOS/Example")!
      let helper = Proc(
        "991006 128 0.0 /Applications/Example.app/Contents/Helper.app/Contents/MacOS/helper")!
      let cli = Proc("991007 1024 0.1 codex")!
      let other = Proc("991008 1024 0.1 /Applications/Other.app/Contents/MacOS/other")!
      let separate = Proc.attributed([owner, helper, other]) { _ in owner.id }
      precondition(separate[2].ownerAppPID == nil && separate[1].ownerAppPID == owner.id)
      precondition(Proc.grouped(separate).count == 2)
      print("PASS — distinct app bundles stay separate from their launcher")
      let service = Proc("991009 2048 0.1 /System/Library/Example.xpc/Contents/MacOS/service")!
      let monitored = Proc.attributed([owner, helper, service], ownPID: owner.id) { _ in owner.id }
      precondition(monitored[1].ownerAppPID == owner.id && monitored[2].ownerAppPID == nil)
      let worker = Proc("991010 1024 3.0 /usr/local/bin/worker")!
      let directChain = Proc.attributed([worker, helper, owner]) {
        $0 == worker.id ? helper.id : owner.id
      }
      let directGroup = Proc.grouped(directChain)
      precondition(directGroup.count == 1 && directGroup[0].id == owner.id)
      precondition(directGroup[0].rss == owner.rss + helper.rss + worker.rss)
      precondition(abs(directGroup[0].cpu - (owner.cpu + helper.cpu + worker.cpu)) < 0.0001)
      let chain = Proc.attributed([owner, helper, worker]) { $0 == worker.id ? helper.id : $0 }
      let single = Proc.grouped(chain)
      precondition(single.count == 1 && single[0].id == owner.id)
      precondition(single[0].rss == owner.rss + helper.rss + worker.rss)
      precondition(single[0].cpu == owner.cpu + helper.cpu + worker.cpu)
      let old = Proc.Counter(start: 123, energy: 0, sampledAt: 50)
      let current = Proc.Counter(start: 123, energy: 4_000_000, sampledAt: 52)
      let elapsed = current.elapsed(since: old, fallback: 0.5)
      precondition(elapsed == 2 && current.power(since: old, seconds: elapsed) == 2)
      print("PASS — external worker follows its nested helper and uses the actual measurement interval")
      let nested = Proc.attributed([helper]) { $0 }[0]
      precondition(nested.accessibleName == "Example, helper")
      precondition(monitored[1].secondaryName == nil)
      print("PASS — monitoring keeps external services visible and labels independent nested apps")
      let sample = Proc.attributed([owner, helper, cli]) { _ in owner.id }
      let groups = Proc.grouped(sample)
      precondition(groups.count == 2 && groups.contains { $0.displayPID == owner.id })
      precondition(groups.contains { $0.name == "Codex" && $0.displayPID == cli.id })
      precondition(AIReviewGroup.codex.ageSummary([]) == "No chats")
      print("PASS — standalone tools, app owner PID and AI age totals")
    }
    let missing = Proc.attributed([idle, grouped[0]]) { _ in -1 }
    precondition(Proc.grouped(missing).count == 2)
    do {
      let output = """
        PID POWER
        \(attributed[0].id) 1.0
        PID POWER
        \(attributed[0].id) 75.6
        \(attributed[1].id) 40.5
        9999 nan
        """
      let sample = ProcessPower(output, members: attributed, sampled: 20)
      let cache = DashboardCache()
      let zero = ProcessPower("PID POWER\nPID POWER\n\(idle.id) 0.0", members: [idle], sampled: 20)
      precondition(zero.score(idle, now: 20) == 0 && zero.score(idle, now: 50) == nil)
      precondition(zero.delayBeforeRead(now: 19) == 0 && zero.delayBeforeRead(now: 25) == 22)
      precondition(zero.delayBeforeRead(now: 47) == 0)
      precondition(ProcessPower("", members: [], sampled: 20).delayBeforeRead(now: 21) == 0)
      var gone = idle
      gone.powerScore = 3
      gone.milliwatts = 8
      let frozen = Proc.refreshingMetrics([gone], from: [])[0]
      precondition(frozen.powerScore == nil && frozen.milliwatts == nil)
      print("PASS — power refresh timing, actual zero, missing sample and exited process")
      cache.processPower = sample
      precondition(cache.processPower?.score(attributed[0], now: 34) == 75.6)
      precondition(cache.processPower?.score(attributed[0], now: 50) == nil)
      precondition(DashboardCache().processPower == nil)
      var current = Sample()
      current.members = attributed
      current.processes = Proc.grouped(attributed)
      current.applyPower(sample, now: 21)
      precondition(current.processes.first?.powerScore == 116.1)
      current.members[0].launchTime = 987
      current.applyPower(sample, now: 22)
      precondition(current.members[0].powerScore == nil && current.processes.first?.powerScore == 40.5)
      current.applyPower(sample, now: 51)
      precondition(current.processes.first?.powerScore == nil)
      print("PASS — interval power refresh preserves group order and rejects expired or reused PIDs")
      var measured = attributed
      for i in measured.indices { measured[i].powerScore = sample.score(measured[i], now: 21) }
      precondition(Proc.grouped(measured).first?.powerScore == 116.1)
      precondition(sample.score(measured[0], now: 51) == nil)
      measured[0].launchTime = 987
      precondition(sample.score(measured[0], now: 21) == nil)
      precondition(
        ProcessPower("PID POWER\n\(idle.id) 1.0", members: [idle], sampled: 20).score(idle, now: 21)
          == nil)
      precondition(
        StatusReading.memoryDetail(used: 13 * 1_073_741_824, swap: 2_598_455_214)
          == "13.00 GB · 2.42 GB swap")
      print(
        "PASS — macOS interval power scores, helper totals, sample expiry, PID reuse and swap precision"
      )
    }
    let s = Sample.read()
    precondition(s.ram == Double(s.appMemory + s.memory.wired + s.memory.compressed))
    precondition(s.free >= 0 && s.free <= s.capacity)
    precondition(StatusReading.memory(1 << 30) == "1.0 GB")
    precondition(StatusReading.uptime(8 * 86400 + 16 * 60) == "8 days, 16 min")
    precondition(StatusReading.uptime(86400) == "1 day")
    precondition(StatusReading.uptime(61) == "1 min")
    precondition(StatusReading.loadAverages([1.2, 3.45, 5]) == "1.20 · 3.45 · 5.00")
    precondition(
      StatusReading.detailPower(0.156) == "0.16 W" && StatusReading.detailPower(nil).isEmpty)
    let observedAt = Date(timeIntervalSince1970: 100)
    var senders = TrafficSenders()
    do {
      let sample = Transfer.snapshot("Race.6,10,9,\nOther.2,2,4,\nUnknown.3,1,1,", beganAt: 20) {
        $0 == 6 ? 21 : $0 == 2 ? 20 : nil
      }
      precondition(sample.0["Race.6"] == nil && sample.1["Race.6"] == nil)
      precondition(sample.0["Other.2"] == ProcessBytes(down: 2, up: 4) && sample.1 == ["Other.2": 20])
      precondition(sample.0["Unknown.3"] == ProcessBytes(down: 1, up: 1))
      var retained = TrafficSenders()
      let seen = Date(timeIntervalSince1970: 100)
      retained.note("Relay.2", name: "Relay", birth: 20, now: seen)
      precondition(retained.idleNames(births: ["Relay.2": 20], now: seen.addingTimeInterval(2591999)) == ["Relay": seen])
      precondition(retained.idleNames(births: ["Relay.2": 20], now: seen.addingTimeInterval(2592000)).isEmpty)
      let pair = ["Sender": Transfer(down: 100, up: 30), "Relay": Transfer(down: 100, up: 30)]
      let independent = TrafficAccounting.interval(pair, measured: Transfer(down: 200, up: 60))
      precondition(!independent.excess && independent.measured == Transfer(down: 200, up: 60))
      print("PASS — PID lookup boundary, verified idle expiry and independent equal counters")
    }
    senders.note("editor.1", name: "Editor", birth: 1, now: observedAt)
    senders.note("child.2", name: "Editor", birth: 2, now: observedAt.addingTimeInterval(-1))
    senders.note("old.3", name: "Old", birth: 3, now: observedAt)
    senders.note("unknown.4", name: "Unknown", birth: nil, now: observedAt)
    let idleNames = senders.idleNames(births: ["editor.1": 1, "child.2": 2, "old.3": 7], now: observedAt.addingTimeInterval(90))
    precondition(idleNames == ["Editor": observedAt])
    precondition(senders.idleNames(births: [:], now: observedAt.addingTimeInterval(100)).isEmpty)
    var values = [String: Transfer]()
    var sightings = [String: Date]()
    for n in 1...16 {
      values[String(n)] = Transfer()
      sightings[String(n)] = observedAt.addingTimeInterval(Double(n))
    }
    values["1"] = Transfer(down: 10)
    let ordered = TrafficSenders.ranked(values, seen: sightings)
    precondition(ordered.count == 12 && ordered.first?.0 == "1" && ordered[1].0 == "16")
    precondition(TrafficSenders.ranked(values.mapValues { _ in Transfer(up: 1) }, seen: sightings).count == 16)
    let networkOwner = URL(fileURLWithPath: "/Applications/Example.app")
    precondition(Transfer.owner(executable: "/opt/bin/codex", responsible: networkOwner) == nil)
    precondition(Transfer.owner(executable: networkOwner.path + "/Contents/MacOS/codex", responsible: nil) == networkOwner)
    print("PASS — Network sender identity, standalone tools, grouped helpers and bounded idle rows")
    do {
      let a = Transfer.counters("App.1,9007199254740992,4,")["App.1"]!
      let b = Transfer.counters("App.1,9007199254740993,5,")["App.1"]!
      precondition(b.processDelta(from: a, oldBirth: 1, newBirth: 1) == Transfer(down: 1, up: 1))
      var first = Traffic(received: 100, sent: 2, interfaces: 6)
      first.count = 2
      first.links.0 = LinkBytes(received: 90, sent: 1, index: 1)
      first.links.1 = LinkBytes(received: 10, sent: 1, index: 2)
      var second = first
      second.received = 200
      second.links.0.received = 0
      second.links.1.received = 200
      precondition(Transfer.interfaceBytes(from: first, to: second, elapsed: 1) == nil)
      second.links.0.received = 100
      second.links.1.received = 100
      precondition(Transfer.interfaceBytes(from: first, to: second, elapsed: 1)?.down == 100)
      print("PASS — exact process deltas and masked interface resets")
    }
    let oldCounters = ProcessBytes(down: 5, up: 9)
    let nextCounters = ProcessBytes(down: 8, up: 10)
    precondition(nextCounters.processDelta(from: oldCounters, oldBirth: 3, newBirth: 3) == Transfer(down: 3, up: 1))
    precondition(nextCounters.processDelta(from: oldCounters, oldBirth: 3, newBirth: 4) == nil)
    precondition(ProcessBytes(down: 6, up: 1).processDelta(from: oldCounters, oldBirth: 3, newBirth: 3) == nil)
    precondition(ProcessBytes(down: 1, up: 12).processDelta(from: oldCounters, oldBirth: nil, newBirth: nil) == nil)
    print("PASS — network counter reset in either direction discards the process interval")
    var history38 = [TrafficBucket]()
    let ages: [Double] = [31*86400, 29*86400, 6*86400, 23*3600, 30*60]
    for age in ages {
      TrafficBucket.merge(["Fixture": Transfer(down: 32, up: 8)], measured: Transfer(down: 37, up: 11), at: 4_000_020 - age, into: &history38)
    }
    for range in 1...4 {
      let (values, accounting) = TrafficBucket.summary(history38, range: range, now: 4_000_020)
      let expected = Transfer(down: 32 * Double(range), up: 8 * Double(range))
      precondition(values["Fixture"] == expected && accounting.measured == Transfer(down: 37 * Double(range), up: 11 * Double(range)))
    }
    precondition(history38.count == 4 && TrafficBucket.summary(history38, range: 0, now: 4_000_020).0.isEmpty)
    print("PASS — all four Network history windows, observed totals and 30-day expiry")
    do {
      let relay = URL(fileURLWithPath: "/Applications/Relay.app/Contents/Helpers/Server.app")
      precondition(Transfer.owner(executable: "/usr/local/bin/worker", responsible: relay)?.path == "/Applications/Relay.app")
      var archive = [TrafficBucket(start: 0, apps: [:]), TrafficBucket(start: 60, apps: [:]),
                     TrafficBucket(start: 2_592_120, apps: [:])]
      TrafficBucket.prune(&archive, now: 2_592_001)
      precondition(archive.map(\.start) == [60])
      print("PASS — outer relay ownership and rolling retention without a new minute")
    }
    let recentNames = Transfer.recentNames([
      "Active": observedAt, "Idle": observedAt.addingTimeInterval(-59),
      "Expired": observedAt.addingTimeInterval(-60), "Future": observedAt.addingTimeInterval(1),
    ], now: observedAt)
    precondition(Set(recentNames.keys) == ["Active", "Idle"])
    precondition(Transfer.recentNames(recentNames, now: observedAt.addingTimeInterval(60)).isEmpty)
    print("PASS — live Network names expire across panel closes and clock changes")
    precondition(NetworkLink.linkLabel(mode: 6, band: 2, rate: 286) == "Wi-Fi 6, 5 GHz, 286 Mbps")
    precondition(
      NetworkLink.signalLabel(-47) == "Strong, -47 dBm" && NetworkLink.signalLabel(0).isEmpty)
    precondition(NetworkLink.linkLabel(mode: 0, band: 0, rate: 0).isEmpty)
    precondition(s.loads.count == 3 && s.sensors.cpuMax + 0.001 >= s.sensors.cpu)
    print("PASS — Status badges, load averages, temperature maximum, Wi-Fi and uptime")
    precondition(StatusReading.uptime(90000) == "1 day, 1 hr")
    precondition(StatusReading.normalized([1, 4], against: [8]) == [12.5, 50])
    precondition(StatusReading.normalized([0], against: []) == [0])
    precondition(!s.cores.isEmpty && s.cores.allSatisfy { (0...100).contains($0) })
    print("Sensors", s.sensors.cpu, s.sensors.gpu, s.sensors.rpm)
    print("PASS — startup records, catalog versions and running browser cache detection")
    precondition(s.processes.count > 1 && s.capacity > 0 && s.ram > 0 && s.cpu >= 0)
    print(
      "PASS — scans, exclusions, cancellation, symlinks, hard links, changed file, mock Trash, app data, treemap and live metrics"
    )
    try await SessionTests.remnantAlerts(root)
    try await SessionTests.trafficAccounting(root)
    try await SessionTests.hardwareControls()
    try await SessionTests.paidTools(root)
    try await SessionTests.verifiedControls(root)
    try await DryRunTests.run(root)
    try await SessionTests.reviewedMoves(root)
    try SessionTests.run(root)
    do {
      let base = "VirtualBox VMs/Example"
      let vm = root.appendingPathComponent(base)
      _ = try create(base + "/Example.vbox")
      _ = try create(base + "/Example.vbox-prev")
      _ = try create(base + "/Logs/VBox.log")
      precondition(!CleanRules.hasVirtualBoxStorage(vm))
      let disk = try create("VirtualBox VMs/Local/Disk.VDI")
      let local = disk.deletingLastPathComponent()
      try fm.createSymbolicLink(at: vm.appendingPathComponent("External.vmdk"), withDestinationURL: disk)
      try fm.createSymbolicLink(at: vm.appendingPathComponent("Snapshots"), withDestinationURL: local)
      try Data().write(to: vm.appendingPathComponent("Empty.vdi"))
      precondition(!CleanRules.hasVirtualBoxStorage(vm))
      precondition(CleanRules.hasVirtualBoxStorage(local))
      _ = try create("VirtualBox VMs/Delta/Snapshots/Disk.vmdk")
      precondition(CleanRules.hasVirtualBoxStorage(root.appendingPathComponent("VirtualBox VMs/Delta")))
      let row = Item(local, "Manage Separately")!
      precondition(row.managedExternally && !CleanupSelection.eligible(row, running: []))
      print("PASS — VirtualBox local disk and snapshot inventory skips configuration-only folders and links")
    }
    let chrome = try create("Library/Caches/Google/Chrome/Default/Cache/test")
    let google = root.appendingPathComponent("Library/Caches/Google")
    let profiles = CleanRules.cache(google, extended: false)
    precondition(profiles.count == 1 && profiles[0].0.lastPathComponent == "Chrome")
    let chromeItem = Item(profiles[0].0, profiles[0].1)!
    precondition(chromeItem.reviewName == "Chrome Caches" && chromeItem.bytes > 0)
    precondition(CleanupSelection.recommended([chromeItem], running: ["com.google.chrome"]).isEmpty)
    precondition(CacheHolders.matches(chromeItem, bundleID: "com.google.Chrome"))
    precondition(!CacheHolders.matches(chromeItem, bundleID: "com.brave.Browser"))
    precondition(!CacheHolders.matches(chromeItem, bundleID: ""))
    precondition(CacheHolders.preview(["A", "B", "C"]) == "A, B, C")
    precondition(CacheHolders.preview(["A", "B", "C", "D"]) == "A, B, C and others")
    print("PASS — cache owner browser matching and three-name preview")
    let retired = try create("Library/Logs/DiagnosticReports/Retired/old.ips")
    let diagnostic = try create("Library/Logs/DiagnosticReports/old.diag")
    for report in [retired, diagnostic] {
      try fm.setAttributes(
        [.modificationDate: Date(timeIntervalSinceNow: -10 * 86400)], ofItemAtPath: report.path)
    }
    let reports = CleanRules.oldLogs(root.appendingPathComponent("Library/Logs")).map {
      $0.0.lastPathComponent
    }
    precondition(!reports.contains("old.ips") && reports.contains("old.diag"))
    let info = Data(
      #"{"results":[{"bundleId":"example.app","version":"5.1","trackViewUrl":"https://apps.apple.com/app/id123","minimumOsVersion":"99.6"}]}"#
        .utf8)
    let future = try Release.appleCatalog(info, id: "example.app")!
    precondition(
      !future.compatible(with: .init(majorVersion: 99, minorVersion: 5, patchVersion: 9)))
    precondition(future.compatible(with: .init(majorVersion: 99, minorVersion: 6, patchVersion: 0)))
    candidate.applyCatalog(future)
    precondition(
      candidate.release == nil && candidate.blockedOS == "99.6"
        && candidate.updateFilter == "Up to Date")
    precondition(Item.comparableVersion("136.1.78.94", cask: "brave-browser") == "1.78.94")
    precondition(Item.comparableVersion("136.1.78.94", cask: "other") == "136.1.78.94")
    let packageOnly = try Release.catalog(
      Data(
        #"[{"token":"bluestacks","version":"6.2","homepage":"https://example.org","artifacts":[{"pkg":["Installer.pkg"]}]}]"#
          .utf8))
    candidate.applyCatalog(packageOnly["/Applications/BlueStacks.app"])
    precondition(candidate.release == nil && candidate.updateStatus == "Unknown")
    do {
      let json = Data(
        #"{"formulae":[{"name":"node","installed_versions":["1.0"],"current_version":"2.0"},{"name":"--all","installed_versions":["1"],"current_version":"2"},{"name":"pinned","installed_versions":["1"],"current_version":"2","pinned":true}],"casks":[{"name":"desktop","installed_versions":["1"],"current_version":"2"}]}"#
          .utf8)
      let packages = try PackageUpdate.parse(json, prefix: root)
      precondition(packages.map(\.name) == ["node"])
      let base = root.appendingPathComponent("brew-readback")
      let tool = base.appendingPathComponent("bin/brew")
      try fm.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
      func simulateUpgrade(_ report: String) throws -> Bool {
        let script = """
          #!/bin/sh
          case "$*" in
            "upgrade --formula node") exit 0 ;;
            "list --versions --formula node") echo '\(report)' ;;
            *) exit 2 ;;
          esac
          """
        try script.write(to: tool, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        return try PackageUpdate.upgradeBrew(packages, base: base)
      }
      let stale = try simulateUpgrade("node 1.0")
      let wrong = try simulateUpgrade("node-other 2.0")
      let retry = try simulateUpgrade("node 1.0 2.0")
      precondition(!stale && !wrong && retry)
      print("PASS — package updater checks installed versions after zero exit and retry")
      let codexCLI = PackageUpdate(
        source: .standalone, name: "codex", installed: "1.0.0", latest: "1.1.0", detail: "")
      let all = [codexCLI] + packages
      var inventory = all
      var attempts = 0
      let interrupted = PackageUpdate.upgrade(all, codex: codexCLI.latest, inventory: { _ in inventory }) {
        group in
        attempts += 1
        precondition(group == packages)
        inventory = []
        return true
      }
      precondition(attempts == 1 && interrupted.remaining.isEmpty && interrupted.message.contains("changed"))
      for (installed, latest) in [("1.0", "2.0"), ("1.5", "2.0"), ("2.0", "3.0")] {
        let stillOutdated = PackageUpdate(source: .formula, name: "node", installed: installed,
          latest: latest, detail: "Revised description")
        inventory = all
        var runs = 0
        let recheck = PackageUpdate.upgrade(all, codex: codexCLI.latest, inventory: { _ in inventory }) {
          group in
          runs += 1
          precondition(group == packages)
          inventory = [stillOutdated, codexCLI]
          return true
        }
        precondition(runs == 1 && recheck.remaining == inventory && recheck.message.contains("changed"))
      }
      print("PASS — outstanding package identity blocks later groups after metadata or version changes")
      inventory = all
      let partial = PackageUpdate.upgrade(packages, codex: codexCLI.latest, inventory: { _ in inventory }) {
        _ in inventory = [codexCLI]; throw CocoaError(.fileWriteUnknown)
      }
      precondition(partial.remaining == [codexCLI] && partial.message.contains("could not finish"))
      let complete = PackageUpdate.upgrade(partial.remaining, codex: codexCLI.latest, inventory: {
        latest in precondition(latest == codexCLI.latest); return inventory
      }) { _ in inventory = []; return true }
      precondition(complete.remaining.isEmpty && complete.message.contains("updates finished"))
      let unavailable = PackageUpdate.upgrade(packages, codex: nil, inventory: { _ in
        throw CocoaError(.fileReadUnknown)
      }) { _ in preconditionFailure("Update without current inventory") }
      precondition(unavailable.remaining.isEmpty && unavailable.message.contains("could not finish"))
      print("PASS — package inventory refresh after partial changes, dependency drift and retry")
      precondition(PackageUpdate.filtered(all, filter: "Homebrew", query: "") == packages)
      precondition(PackageUpdate.filtered(all, filter: "Outdated", query: "Cod") == [codexCLI])
      precondition(PackageUpdate.filtered(all, filter: "Unknown", query: "").isEmpty)
      precondition(PackageUpdate.standalone(latest: "1.0.0", root: root) == nil)
      let lookup = try Release.catalog(
        Data(
          #"[{"token":"codex","version":"1.1.0","homepage":"https://example.org","artifacts":[{"binary":["bin/codex"]}]}]"#
            .utf8))
      precondition(lookup["cli:codex"]?.version == "1.1.0")
      print(
        "PASS — CLI packages exclude pinned, invalid and desktop entries and support filtered review"
      )
    }
    let historySuite = UUID().uuidString
    let history = UserDefaults(suiteName: historySuite)!
    defer { history.removePersistentDomain(forName: historySuite) }
    do {
      let child = root.appendingPathComponent("parent-measurement")
      try fm.createDirectory(at: child, withIntermediateDirectories: false)
      precondition(DiskParentEstimates.read(child, defaults: history) == nil)
      let row = Item(child, "Disk", reportedBytes: 3_500_000)!
      DiskParentEstimates.record([row], defaults: history)
      precondition(DiskParentEstimates.read(child, defaults: history) == row.bytes)
      try fm.moveItem(at: child, to: root.appendingPathComponent("old-measurement"))
      try fm.createDirectory(at: child, withIntermediateDirectories: false)
      precondition(DiskParentEstimates.read(child, defaults: history) == nil)
      let partial = Item(child, "Disk", reportedBytes: 2_000_000, incomplete: true)!
      precondition(
        row.diskAmount == size(row.bytes) && partial.diskAmount == "About " + size(partial.bytes))
      print("PASS — Analyze distinguishes measured and estimated review amounts")
      precondition(DiskCollector.roots.contains { $0.path == "/private/tmp" })
      let users = root.appendingPathComponent("Users", isDirectory: true).resolvingSymlinksInPath()
      let account = users.appendingPathComponent("Account", isDirectory: true)
      let shared = users.appendingPathComponent("Shared", isDirectory: true)
      let other = users.appendingPathComponent("Another account", isDirectory: true)
      for folder in [account, shared, other] {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      }
      let plan = DiskCollector.userFolders(account: account, parent: users)
      precondition(plan.map(\.path) == [account.path, shared.path])
      precondition(DiskCollector.userFolders(account: root, parent: users) == [root])
      let direct = Item(account, "Disk", reportedBytes: 100, incomplete: true)!
      let common = Item(shared, "Disk", reportedBytes: 40)!
      let grouped = DiskCollector.groupedUsers([direct, common, row], account: account, parent: users)
      precondition(grouped.children.map(\.id) == plan.map(\.path))
      precondition(grouped.rows.count == 2 && grouped.rows.contains { $0.id == users.path && $0.bytes == 140 && $0.partial })
      precondition(grouped.rows.reduce(0) { $0 + $1.diskBytes } == row.diskBytes + 140)
      precondition(!DiskReview.eligible(common, root: account, exclusions: []))
      precondition(!DiskReview.eligible(direct, root: account, exclusions: []))
      let preview = Store(defaults: history)
      preview.folder = URL(fileURLWithPath: "/")
      preview.busy = true
      let usersRow = Item(DiskCollector.users, "Disk", reportedBytes: 100, incomplete: true)!
      preview.diskPending = [home.path: direct]
      precondition(preview.sizing(usersRow))
      preview.diskPending = ["/Users/Shared": common]
      precondition(preview.sizing(usersRow))
      preview.diskResolvedRoots = [common]
      preview.stop()
      precondition(!preview.sizing(usersRow) && preview.diskResolvedRoots.isEmpty)
      print("PASS — Users shows sizing for either root and clears progress when stopped")
      print("PASS — Users groups home and Shared once, excludes sibling accounts and preserves lower bounds")
      let tempAlias = root.appendingPathComponent("temp-alias")
      try fm.createSymbolicLink(at: tempAlias, withDestinationURL: child)
      precondition(!DiskCollector.readableRoot(tempAlias))
      precondition(DiskBaseline.compareWhole([partial], defaults: history) == nil)
      precondition(DiskBaseline.compareWhole([row], defaults: history) == nil)
      precondition(
        DiskBaseline.compareWhole(
          [partial, Item(root, "Disk", reportedBytes: 200)!], defaults: history) == nil)
      let partialAgain = Item(child, "Disk", reportedBytes: 500_000, incomplete: true)!
      precondition(DiskBaseline.compareWhole([partialAgain], defaults: history) == nil)
      precondition(DiskBaseline.compareWhole([partial], defaults: history) == nil)
      let later = Item(child, "Disk", reportedBytes: row.bytes + 2_000_000)!
      let prior = DiskBaseline.compareWhole([later], defaults: history)
      precondition(prior?.total == row.bytes && prior?.difference(later) == 2_000_000)
      print("PASS — partial scans never imply freed space or replace a complete baseline")
      print(
        "PASS — Whole Disk accepts the system temporary directory and separates incomplete coverage"
      )
      DiskParentEstimates.record([partial], defaults: history)
      precondition(DiskParentEstimates.read(child, defaults: history) == nil)
      print(
        "PASS — parent estimates survive navigation and ignore replaced or partially scanned directories"
      )
    }
    do {
      let suite = "disk-fixture-" + UUID().uuidString
      let prefs = UserDefaults(suiteName: suite)!
      defer { prefs.removePersistentDomain(forName: suite) }
      let disk = Store(defaults: prefs)
      let whole = URL(fileURLWithPath: "/")
      let a = root.appendingPathComponent("visible").resolvingSymlinksInPath()
      let b = root.appendingPathComponent("denied").resolvingSymlinksInPath()
      for folder in [a,b] {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 33, count: 24000).write(to: folder.appendingPathComponent("data"))
      }
      disk.folder = whole
      disk.busy = true
      disk.startDisk(whole, roots: { [a,b] }, canReadRoot: { _ in false })
      await disk.worker?.value
      precondition(!disk.busy && disk.diskFailure != nil && disk.wholeDiskSnapshot == nil)
      disk.busy = true
      disk.startDisk(whole, roots: { [a,b] }, canReadRoot: { $0 == a })
      await disk.worker?.value
      precondition(disk.diskFailure == nil && disk.incompleteDisk && disk.rows.map(\.id) == [a.path])
      precondition(disk.diskBaseline == nil && disk.wholeDiskSnapshot?.missingRoots == true)
      let partialBytes = disk.diskTotal
      disk.busy = true
      disk.startDisk(whole, refreshing: true, roots: { [a,b] })
      await disk.worker?.value
      let completed = disk.completedAt
      precondition(!disk.incompleteDisk && disk.rows.count == 2 && disk.diskTotal > partialBytes)
      precondition(completed != nil && disk.wholeDiskSnapshot?.missingRoots == false)
      disk.busy = true
      disk.startDisk(whole, refreshing: true, roots: { [a,b] }, canReadRoot: { _ in false })
      await disk.worker?.value
      precondition(!disk.message.isEmpty && !disk.busy && disk.rows.count == 2 && disk.completedAt == completed)
      disk.busy = true
      disk.startDisk(whole, refreshing: true, roots: { [a] })
      let canceled = disk.worker
      disk.cancelDiskScan()
      await canceled?.value
      precondition(!disk.busy && disk.rows.count == 2 && disk.completedAt == completed)
      disk.stop()
      disk.busy = true
      disk.startDisk(whole, roots: { [b] })
      let first = disk.worker
      disk.cancelDiskScan()
      await first?.value
      precondition(!disk.scanned && !disk.busy && disk.rows.isEmpty)
      disk.folder = a
      disk.showWholeDisk()
      precondition(disk.diskTotal > partialBytes && disk.completedAt == completed)
      print("PASS — isolated Whole Disk denial, missing coverage, recovery, canceled initial and refresh scans")
    }
    do {
      let single = root.appendingPathComponent("inventory-size-test")
      try Data(repeating: 42, count: 28676).write(to: single)
      let file = DiskCollector.measure(single).0!
      precondition(file.diskBytes == 28676 && file.diskAmount == "29 KB")
      precondition(file.bytes == Item(single, "Disk")!.bytes)
      precondition(DiskBaseline(rows: [file]).total == file.diskBytes)
      let sparse = root.appendingPathComponent("sparse-file")
      try Data([1]).write(to: sparse)
      let handle = try FileHandle(forWritingTo: sparse)
      try handle.truncate(atOffset: 256_000_000)
      try handle.close()
      let (measured, large, _) = DiskCollector.measure(sparse)
      let allocated = measured!.bytes
      precondition(allocated < 100_000_000 && measured!.diskBytes == allocated)
      precondition(large.isEmpty && DiskBaseline(rows: [measured!]).total == allocated)
      print("PASS — Analyze sparse files use allocated blocks for ranking and totals")
      let alias = root.appendingPathComponent("inventory-size-link")
      try fm.createSymbolicLink(at: alias, withDestinationURL: single)
      precondition(DiskCollector.measure(alias).0 == nil)
      print("PASS — Analyze file lengths, separate disk allocation and ignored links")
    }
    do {
      let base = root.appendingPathComponent("OverviewFixture")
      let skip = ["Documents", "Desktop", "Downloads", "Library/CloudStorage",
                  "Library/Containers", "Library/Group Containers", "Library/Mobile Documents"]
      for path in skip {
        _ = try create("OverviewFixture/" + path + "/excluded")
        let folder = base.appendingPathComponent(path)
        let omitted = DiskCollector.measure(folder, limitedHome: base)
        precondition(omitted.0?.partial == true && omitted.0?.bytes == 0 && omitted.1.isEmpty)
        precondition(!DiskReview.eligible(omitted.0!, root: base, exclusions: []))
        precondition(DiskCollector.measure(folder).0!.bytes > 0)
      }
      var expected: Int64 = 0
      for path in [".developer/files", "other/Documents/test", "Library/Allowed/Containers/ok"] {
        let file = try create("OverviewFixture/" + path)
        expected += DiskCollector.measure(file).0!.bytes
      }
      _ = try create("OverviewFixture/Pictures/Album.photoslibrary/payload")
      let picture = try create("OverviewFixture/Pictures/ordinary")
      let pictureBytes = DiskCollector.measure(picture).0!.bytes
      expected += pictureBytes
      let pictures = base.appendingPathComponent("Pictures")
      let limitedPictures = DiskCollector.measure(pictures, limitedHome: base).0!
      precondition(limitedPictures.partial && limitedPictures.bytes == pictureBytes)
      precondition(DiskCollector.measure(pictures).0!.bytes > pictureBytes)
      print("PASS — overview leaves the Photos library out while counting ordinary Pictures files")
      let overview = DiskCollector.measure(base, limitedHome: base).0!
      let library = DiskCollector.measure(base.appendingPathComponent("Library"), limitedHome: base).0!
      precondition(overview.partial && overview.bytes == expected && library.partial && library.bytes > 0)
      precondition(DiskCollector.measure(base).0!.bytes > expected)
      print("PASS — limited overview skips seven scoped paths and preserves hidden and explicitly opened folders")
      let sizes: [Int64] = [90_000,15690,6240,5150,3720,2330,1200,1140,1010,715,650]
      let areas: [Double] = [90.16,15.69,6.24,5.15,3.72,2.33,7.87]
      let bounds = CGRect(x: 0, y: 0, width: 936, height: 628)
      let cells = Tile.homeLayout(areas, in: bounds)
      precondition(cells.count == areas.count && cells[2].rect.minY == cells[3].rect.minY)
      precondition(cells[4].rect.minX == cells[5].rect.minX)
      for (i, cell) in cells.enumerated() {
        let share = cell.rect.width * cell.rect.height / (bounds.width * bounds.height)
        precondition(abs(share - areas[i] / areas.reduce(0,+)) < 0.000001)
      }
      print("PASS — home map preserves tile areas and assembles adjacent rows and columns")
      let mapped = sizes.map { Item(base, "Disk", reportedBytes: $0 * 1_000_000)! }
      precondition(Tile.leading(mapped, total: 131_160_000_000, homeView: true).count == 6)
      precondition(Tile.leading(mapped, total: 131_160_000_000, homeView: false).count == 8)
      let blocked = Item(base, "Disk", reportedBytes: 0, incomplete: true)!
      let tiny = Item(base, "Disk", reportedBytes: 999_999)!
      let sample = mapped + [tiny, tiny, blocked]
      let collapsed = DiskCollector.overviewRows(sample, expanded: false)
      precondition(collapsed.small.count == 2 && collapsed.visible.last?.partial == true)
      precondition(DiskCollector.overviewRows(sample, expanded: true).visible.count == sample.count)
      print("PASS — home treemap groups low shares and keeps access rows out of the small file group")
    }
    do {
      let suite = "IndexTests." + UUID().uuidString
      let prefs = UserDefaults(suiteName: suite)!
      defer { prefs.removePersistentDomain(forName: suite) }
      let file = try create("FastIndex/child/nested/one")
      let child = file.deletingLastPathComponent().deletingLastPathComponent()
      let base = child.deletingLastPathComponent()
      defer { try? fm.removeItem(at: base) }
      let roots = [base, child, home]
      let overviewPlan = DiskCollector.scanPlan(roots, overviewRoots: true, firstPass: 1)
      precondition(overviewPlan.targets == [home, base, child] && overviewPlan.budget == 300_000_000_000)
      let folderPlan = DiskCollector.scanPlan(roots, overviewRoots: false, firstPass: 1)
      precondition(folderPlan.targets == roots && folderPlan.budget == 1)
      let pass = DiskPass(base, budget: 0, limited: false)
      let first = DiskCollector.measure(base, pass: pass).0!
      precondition(pass.index.entries.count == 1 && first.bytes > 0)
      DiskIndex.commit(pass.index, targets: [base], defaults: prefs)
      let restored = DiskIndex.load(prefs)
      let preview = restored.preview(child, limited: false)!
      precondition(preview.partial && preview.bytes == first.bytes)
      precondition(restored.preview(child, limited: true) == nil)
      precondition(restored.preview(child, limited: false, now: Date().addingTimeInterval(86401)) == nil)
      precondition(restored.preview(child, limited: false, now: Date().addingTimeInterval(-60)) == nil)
      precondition(prefs.data(forKey: DiskIndex.key)!.range(of: Data("FastIndex".utf8)) == nil)
      print("PASS — directory previews respect access scope, time and path privacy")
      DiskIndex.commit(DiskIndex(), targets: Array(repeating: child, count: 2049), defaults: prefs)
      precondition(DiskIndex.load(prefs).preview(child, limited: false) == nil)
      let short = DiskPass(child, budget: 1, limited: false)
      let clipped = DiskCollector.measure(child, pass: short).0!
      precondition(short.expired != 0 && clipped.partial)
      let disk = Store(defaults: prefs)
      disk.folder = base
      disk.busy = true
      disk.startDisk(base, firstPassNS: 1)
      await disk.worker?.value
      precondition(!disk.busy && disk.rows.count == 1 && disk.rows.first?.bytes == first.bytes)
      precondition(!disk.rows[0].partial && disk.diskPending.isEmpty && disk.progress.isEmpty)
      print("PASS — expired folder walks retry once without double counting")
      _ = try create("FastIndex/child/nested/two")
      let reopened = Store(defaults: prefs)
      reopened.folder = base
      reopened.busy = true
      reopened.startDisk(base)
      await reopened.worker?.value
      precondition(reopened.rows.first?.bytes == first.bytes * 2)
      try fm.moveItem(at: child, to: base.appendingPathComponent("renamed"))
      try fm.createDirectory(at: child, withIntermediateDirectories: true)
      precondition(restored.preview(child, limited: false) == nil)
      prefs.set(Data([1, 2]), forKey: DiskIndex.key)
      precondition(DiskIndex.load(prefs).entries.isEmpty)
      let hidden = try create("FastIndex/.cache/nested/file")
      disk.busy = true
      disk.startDisk(base)
      await disk.worker?.value
      let hiddenPath = hidden.deletingLastPathComponent().deletingLastPathComponent()
      guard let hiddenRow = disk.rows.first(where: {
        $0.url.resolvingSymlinksInPath().path == hiddenPath.resolvingSymlinksInPath().path
      }) else { fatalError("Missing \(hiddenPath.path) among \(disk.rows.map(\.id))") }
      precondition(hiddenRow.bytes > 0 && !DiskReview.eligible(hiddenRow, root: base, exclusions: []))
      let big = Item(base, "Disk", reportedBytes: 1_000_000)!
      let blocked = Item(child, "Disk", reportedBytes: 0, incomplete: true)!
      let mixedRows = [big, hiddenRow, blocked]
      precondition(DiskCollector.smallGroup(mixedRows, expanded: false).isEmpty)
      let grouped = DiskCollector.overviewRows([big] + disk.rows + [blocked], expanded: false)
      precondition(grouped.small.count == 2 && grouped.visible.map(\.id) == [big.id, blocked.id])
      print("PASS — fresh descendant sizes replace previews and invalid indexes are ignored")
    }
    let original = Item(chrome, "Disk", reportedBytes: 2_000_000)!
    let smallRows = [original, Item(diagnostic, "Disk")!, Item(retired, "Disk")!]
    precondition(DiskCollector.smallGroup(smallRows, expanded: false).count == 2)
    precondition(DiskCollector.smallGroup(smallRows, expanded: true).isEmpty)
    precondition(DiskCollector.smallGroup(Array(smallRows.dropFirst()), expanded: false).isEmpty)
    let changed = Item(chrome, "Disk", reportedBytes: 5_000_000)!
    precondition(DiskBaseline.compare(google, rows: [original], defaults: history) == nil)
    let previous = DiskBaseline.compare(google, rows: [changed], defaults: history)
    precondition(previous?.difference(changed) == 3_000_000)
    let tomorrow = Calendar.current.startOfDay(for: Date()).addingTimeInterval(36 * 3600)
    let nextDay = DiskBaseline.compare(google, rows: [changed], now: tomorrow, defaults: history)
    let repeatVisit = DiskBaseline.compare(
      google, rows: [changed], now: tomorrow.addingTimeInterval(60), defaults: history)
    precondition(nextDay?.difference(changed) == 3_000_000)
    precondition(
      repeatVisit?.date == nextDay?.date && repeatVisit?.difference(changed) == 3_000_000)
    print("PASS — same-day Analyze refresh keeps the previous comparison")
    let beforeChanges = DiskBaseline(rows: [
      original, Item(retired, "Disk", reportedBytes: 10_000_000)!,
    ])
    let smaller = Item(retired, "Disk", reportedBytes: 1_000_000)!
    precondition(beforeChanges.changes([changed, smaller]).map(\.id) == [smaller.id, changed.id])
    precondition(beforeChanges.changes([original, Item(diagnostic, "Disk")!]).isEmpty)
    let space = StorageReading(capacity: 100, immediate: 10, available: 25)
    precondition(space.projectedFree(reclaiming: 15) == 40)
    precondition(space.projectedFree(reclaiming: Int64.max) == 100)
    precondition(space.projectedFree(reclaiming: -1) == 25)
    precondition(StorageReading(capacity: 0, immediate: 0, available: 0).projectedFree(reclaiming: 10) == nil)
    print("PASS — free space projection respects capacity and suppresses unknown disks")
    precondition(DiskCollector.available(capacity: 100, free: 10, estimate: 25) == 25)
    precondition(DiskCollector.available(capacity: 100, free: 10, estimate: 120) == 10)
    precondition(DiskCollector.available(capacity: 100, free: 10, estimate: nil) == 10)
    print("PASS — ranked folder changes and reclaimable storage estimates")
    precondition(DiskBaseline.compare(root, rows: [changed], defaults: history) == nil)
    print(
      "PASS — browser locks, archived reports, update compatibility, package identity and disk changes"
    )

    let disposable = try create("Library/Caches/fixture/erase.db")
    let disposableItem = Item(disposable, "Application caches")!
    precondition(disposableItem.disposableCache(root: root))
    precondition(!disposableItem.disposableCache())
    precondition(!Item(disposable, "Related data")!.disposableCache(root: root))
    precondition(!Item(disposable, "Applications")!.disposableCache(root: root))
    precondition(!Item(disposable, "Disk")!.disposableCache(root: root))
    let keepFile = try create("Documents/fixture/keep.db")
    let mistaken = Item(keepFile, "Application caches")!
    do {
      try mistaken.eraseCache(root: root)
      fatalError("Unexpected erasure outside caches")
    } catch {}
    let lockedFile = try FileHandle(forReadingFrom: disposable)
    do {
      try disposableItem.eraseCache(root: root)
      fatalError("Open cache erased")
    } catch {}
    try lockedFile.close()
    try disposableItem.eraseCache(root: root)
    precondition(!fm.fileExists(atPath: disposable.path) && fm.fileExists(atPath: keepFile.path))
    let changedFile = try create("Library/Caches/fixture/modified.db")
    let changedItem = Item(changedFile, "Application caches")!
    try fm.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -20)], ofItemAtPath: changedFile.path)
    do {
      try changedItem.eraseCache(root: root)
      fatalError("Changed cache erased")
    } catch {}
    precondition(fm.fileExists(atPath: changedFile.path))
    precondition(ResourceAlerts.lowDisk(free: 9_000_000_000, capacity: 100_000_000_000))
    precondition(!ResourceAlerts.lowDisk(free: 10_000_000_000, capacity: 100_000_000_000))
    precondition(!ResourceAlerts.lowDisk(free: 30_000_000_000, capacity: 500_000_000_000))
    precondition(!ResourceAlerts.lowDisk(free: 0, capacity: 0))
    precondition(LiveMenuLabel.rate(5000, 1000, elapsed: 2) == "2K")
    precondition(LiveMenuLabel.rate(1, 1000, elapsed: 1) == "—")
    print(
      "PASS — permanent cache removal boundaries, open and changed files, disk alert thresholds and network rates"
    )

    let downloads = try create("Homebrew/downloads/file")
    _ = try create("Homebrew/api/keep")
    let brewRows = CleanRules.cache(root.appendingPathComponent("Homebrew"), extended: false)
    precondition(
      brewRows.count == 1 && brewRows.first?.0.path == downloads.deletingLastPathComponent().path)
    let updateFile = try create("fixture-updater/pending/test.zip")
    _ = try create("fixture-updater/new.zip")
    do {
      let scoped = root.appendingPathComponent("clean-scan")
      let old = try create("clean-scan/Library/Logs/com.openai.codex/2026/01/01/desktop.log")
      let peer = try create("clean-scan/Library/Logs/com.openai.codex/2026/01/02/another.log")
      let other = try create("clean-scan/Library/Logs/Other/2026/01/01/unknown.log")
      let utility = try create("clean-scan/Library/Logs/mole/mole.log")
      let own = try create("clean-scan/Library/Logs/Lykos/Operations.log")
      let previous = try create("clean-scan/Library/Logs/Burrow Next/Operations.log")
      for file in [old, peer, other, utility, own, previous] {
        try fm.setAttributes(
          [.modificationDate: Date(timeIntervalSinceNow: -10 * 86400)], ofItemAtPath: file.path)
      }
      let logs = CleanRules.oldLogs(scoped.appendingPathComponent("Library/Logs")).compactMap {
        Item($0.0, $0.1)
      }
      precondition(logs.count == 2 && Set(logs.map(CleanCluster.key)) == ["logs:com.openai.codex"])
      let assets = try create("clean-scan/Library/Caches/GameKit/StoreBag/cache")
        .deletingLastPathComponent().deletingLastPathComponent()
      precondition(CleanRules.cache(assets, extended: false).first?.1 == CleanRules.assetCache)
      _ = try create("clean-scan/Library/Caches/GameKit/unexpected")
      precondition(!CleanRules.knownAssets(assets))
      let fresh = Store()
      fresh.openCleanup(.clean, directory: scoped)
      while fresh.busy { try await Task.sleep(for: .milliseconds(10)) }
      precondition(fresh.review && fresh.selection.count == 2)
      print(
        "PASS — first scan opens Clean review, scoped dated logs group by app and unknown cache entries stay protected"
      )
    }
    let oldLog = try create("logs/old.log")
    _ = try create("logs/recent.log")
    let rotated = try create("logs/install.log.2.gz")
    let otherLog = try create("logs/system.log.1.gz")
    let logRoot = rotated.deletingLastPathComponent()
    for file in [oldLog, rotated, updateFile, otherLog] {
      try fm.setAttributes(
        [.modificationDate: Date(timeIntervalSinceNow: -10 * 86400)], ofItemAtPath: file.path)
    }
    let linked = logRoot.appendingPathComponent("install.log.3.gz")
    try fm.createSymbolicLink(at: linked, withDestinationURL: rotated)
    precondition(CleanRules.rotatedInstallerLog(rotated, root: logRoot))
    precondition(!CleanRules.rotatedInstallerLog(otherLog, root: logRoot))
    precondition(!CleanRules.rotatedInstallerLog(linked, root: logRoot))
    precondition(
      CleanRules.oldLogs(logRoot).map { Catalog.canonical($0.0) } == [Catalog.canonical(oldLog)])
    do {
      let wifi = try create("logs/wifi.log.9.bz2")
      let active = try create("logs/wifi.log")
      let wrong = try create("logs/wifi.log.9.bz2.tmp")
      precondition(!CleanRules.rotatedSystemLog(wifi, root: logRoot))
      for url in [wifi, active, wrong] {
        try fm.setAttributes(
          [.modificationDate: Date(timeIntervalSinceNow: -10 * 86400)], ofItemAtPath: url.path)
      }
      precondition(CleanRules.rotatedSystemLog(wifi, root: logRoot))
      for url in [active, wrong, logRoot, otherLog, linked] {
        precondition(!CleanRules.rotatedSystemLog(url, root: logRoot))
      }
      precondition(!CleanRules.rotatedSystemLog(wifi))
      let files = [wifi, rotated].compactMap { Item($0, CleanRules.systemLog) }
      precondition(files.count == 2 && CleanCluster.reviewCount(files) == 1)
      precondition(Set(files.map(CleanCluster.key)) == [CleanRules.systemLog])
      precondition(CacheRemoval.permanentIDs(files, enabled: true).isEmpty)
      let hard = logRoot.appendingPathComponent("wifi.log.12.bz2")
      try fm.linkItem(at: wifi, to: hard)
      precondition(!CleanRules.rotatedSystemLog(wifi, root: logRoot))
      print("PASS — grouped archived Wi-Fi logs reject active, recent, linked and unrelated paths")
    }
    precondition(
      CleanRules.cache(root.appendingPathComponent("fixture-updater"), extended: false).map {
        Catalog.canonical($0.0)
      } == [Catalog.canonical(updateFile)])
    let uuid = UUID().uuidString
    let json = """
      {"\(uuid)":{"identifier":"\(uuid)","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-18","version":"18","build":"test","runtimeBundlePath":"/Library/Developer/CoreSimulator/Volumes/example.simruntime","sizeBytes":10000,"deletable":true}}
      """
    precondition(SimulatorRuntime.parse(Data(json.utf8)).first?.title == "iOS 18 Simulator Runtime")
    precondition(
      SimulatorRuntime.parse(
        Data(json.replacingOccurrences(of: "Volumes/", with: "Volumes/../").utf8)
      ).isEmpty)
    do {
      let file = try create("RuntimeFixture.simruntime")
      var row = Item(file, CleanRules.runtime, reportedBytes: 10000)!
      precondition(!CleanupSelection.eligible(row, running: []))
      row.runtime = SimulatorRuntime(
        identifier: UUID(), runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-Test",
        version: "18", build: "fixture", runtimeBundlePath: row.id, sizeBytes: row.bytes,
        deletable: true)
      precondition(CleanupSelection.bulk([row], running: []) == [row.id])
      precondition(CleanupSelection.recommended([row], running: []).isEmpty)
      precondition(!row.disposableCache(root: root) && (try? row.validateMove()) == nil)
      let testStore = Store()
      testStore.rows = [row]
      testStore.selection = [row.id]
      await testStore.remove(quit: false)
      precondition(
        testStore.chosen.count == 1
          && testStore.message.contains("Review the selected simulator runtimes"))
      precondition(fm.fileExists(atPath: file.path))
      row.runtime = SimulatorRuntime.parse(Data(json.utf8)).first
      precondition(!CleanupSelection.eligible(row, running: []))
      print(
        "PASS — runtime selection, identity mismatch, no Trash route and refusal without confirmation"
      )
    }
    let entry = Item(oldLog, CleanRules.oldLog)!
    let report = ReviewReport.make(
      rows: [entry, Item(updateFile, CleanRules.update)!], selected: [entry.id], running: [],
      ai: false
    ).components(separatedBy: "## Not selected")
    precondition(
      report.count == 2 && report[0].contains(entry.id) && !report[0].contains(updateFile.path)
        && report[1].contains(updateFile.path))
    do {
      func component(_ version: String, _ bytes: Int64) -> LargeFile {
        LargeFile(
          url: root.appendingPathComponent(
            "Demo.app/Contents/Frameworks/Demo.framework/Versions/" + version + "/Demo"),
          bytes: bytes)
      }
      let earlier = component("100", 100_000_000)
      let later = component("101", 160_000_000)
      let snapshot = DiskBaseline(rows: [original], appFiles: [earlier])
      precondition(snapshot.componentChanges([later]).first?.delta == 60_000_000)
      precondition(snapshot.componentChanges([later, earlier]).isEmpty)
      precondition(snapshot.componentChanges([component("101", 100_100_000)]).isEmpty)
      let encoded = try JSONEncoder().encode(snapshot)
      precondition(!String(decoding: encoded, as: UTF8.self).contains("Demo.framework"))
      print("PASS — Analyze matches versioned frameworks and skips ambiguous file changes")
    }
    do {
      for (name, expected) in [
        ("Photo.HEIC", DiskKind.image), ("Movie.MOV", .video), ("Demo.dmg", .disk),
        ("Readme.pdf", .document), ("Project.swift", .developer), ("File.zip", .archive),
        ("Sound.m4a", .audio), ("Installer.pkg", .app), ("Unknown", .other),
      ] {
        precondition(DiskKind.classify(root.appendingPathComponent(name), directory: false) == expected)
      }
      precondition(DiskKind.classify(root.appendingPathComponent(".cache"), directory: true) == .hidden)
      precondition(DiskKind.classify(root.appendingPathComponent("Photo.jpg"), directory: true) == .folder)
      precondition(LargeFile.latestActivity([1, 2, 3, 4])?.timeIntervalSince1970 == 4)
      precondition(LargeFile.latestActivity([10, 3, 4, 2])?.timeIntervalSince1970 == 10)
      precondition(LargeFile.latestActivity([0, 2, 3, 4]) == nil)
      let fixture = try create("Analyze/Recent.mov")
      try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000000000)], ofItemAtPath: fixture.path)
      precondition(!LargeFile(url: fixture, bytes: 1).unused)
      precondition(!LargeFile(url: root.appendingPathComponent("missing"), bytes: 1).unused)
      print("PASS — Analyze file categories and conservative activity dates")
    }
    do {
      let search = Results.emptyMessage(mode: "Startup", query: "fixture", filter: "Enabled", scanned: true)
      precondition(search.contains("startup items") && search.contains("fixture"))
      let filtered = Results.emptyMessage(mode: "Updates", query: "", filter: "Ignored", scanned: true)
      precondition(filtered.contains(localized("Ignored")))
      let stopped = Results.emptyMessage(mode: "Uninstall", query: "fixture", filter: "All", scanned: false)
      precondition(stopped.hasPrefix("Scan stopped"))
      print("PASS — Apps distinguishes stopped, filtered and searched inventories")
    }
    do {
      let ranking = DiskCollector()
      for index in (0...33).reversed() {
        ranking.record(root.appendingPathComponent(String(format: "file-%02d", index)), bytes: 100_000_000)
      }
      precondition(ranking.files.count == 30 && ranking.files.first?.url.lastPathComponent == "file-00")
      precondition(ranking.files.last?.url.lastPathComponent == "file-29")
      let fixture = try create("Analyze/Boundary")
      let sample = [1_000_000, 831_000, 709_000, 692_000, 676_000, 664_000, 29_000].map {
        Item(fixture, "Disk", reportedBytes: Int64($0))!
      }
      let tail = DiskCollector.smallGroup(sample, expanded: false)
      precondition(tail.count == 6 && tail.reduce(0) { $0 + $1.diskBytes } == 3_601_000)
      print("PASS — Analyze equal-size ranking and six-item Applications group boundary")
    }
    do {
      let child = try create("Largest/Folder/Example.data")
      let other = try create("Largest/Folder2/Example.data")
      let parent = child.deletingLastPathComponent()
      let childRow = Item(child, "Disk")!
      let file = LargeFile(url: child, bytes: childRow.bytes)
      let candidate = file.reviewItem!
      let folderRow = Item(parent, "Disk")!
      let store = Store()
      store.rows = [childRow]
      store.largeFiles = [file, file]
      store.selection = [child.path]
      precondition(store.chosen.count == 1 && store.chosen[0].group == DiskReview.largeGroup)
      precondition(store.chosen[0].stamp == childRow.stamp && store.chosen[0].url == child)
      store.rows = [folderRow]
      store.selection.insert(parent.path)
      precondition(store.chosen.count == 1 && store.chosen[0].id == parent.path)
      precondition(DiskReview.normalized([parent.path, child.path, other.path]) == [parent.path, other.path])
      precondition(DiskReview.eligible(candidate, root: root, exclusions: []))
      precondition(!DiskReview.eligible(candidate, root: root, exclusions: [parent.path]))
      precondition(!DiskReview.eligible(folderRow, root: root, exclusions: [child.path]))
      precondition(store.invalidateDiskMove(candidate) && store.rows.isEmpty && store.largeFiles.isEmpty)
      let link = parent.appendingPathComponent("Link")
      try fm.linkItem(at: child, to: link)
      precondition(!DiskReview.eligible(candidate, root: root, exclusions: []))
      try fm.removeItem(at: link)
      try fm.createSymbolicLink(at: link, withDestinationURL: child)
      precondition(LargeFile(url: link, bytes: file.bytes).reviewItem == nil)
      let alias = root.appendingPathComponent("Largest/Alias")
      try fm.createSymbolicLink(at: alias, withDestinationURL: parent)
      let aliased = LargeFile(url: alias.appendingPathComponent("Example.data"), bytes: file.bytes)
      precondition(!DiskReview.eligible(aliased.reviewItem!, root: root, exclusions: []))
      for name in ["Largest/.hidden/thing","Library/Preferences/thing","Largest/Test.app/Contents/thing"] {
        let url = try create(name)
        let entry = LargeFile(url: url, bytes: Item(url, "Disk")!.bytes)
        precondition(entry.reviewItem.map { !DiskReview.eligible($0, root: root, exclusions: []) } ?? true)
      }
      try Data(repeating: 73, count: 16384).write(to: child, options: .atomic)
      precondition(!DiskReview.eligible(candidate, root: root, exclusions: []))
      var called = false
      do { try candidate.trash { _ in called = true } } catch {}
      precondition(!called)
      print("PASS — Largest Files keeps strict identity, rejects changed and protected paths and counts each parent once")
    }
    let collector = DiskCollector()
    for (index, path) in ["large", "Demo.app/binary", ".Trash/item", "larger"].enumerated() {
      collector.record(root.appendingPathComponent(path), bytes: Int64(index + 1))
    }
    precondition(collector.files.map(\.bytes) == [4, 1])
    precondition(DiskCollector.measure(logRoot).0?.bytes == Item(logRoot, "Disk")?.bytes)
    let bundled = try create("Test.app/Contents/Library/LaunchAgents/demo.plist")
    let parentApp = root.appendingPathComponent("Test.app")
    precondition(BackgroundApp.bundled([parentApp, logRoot]) == [parentApp])
    try fm.removeItem(at: bundled)
    precondition(BackgroundApp.bundled([parentApp]).isEmpty)
    do {
      let log = try create(".npm/_logs/2026-01-01T00_00_00_000Z-debug-0.log")
      let other = try create(".npm/_logs/keep.log")
      precondition(!CleanRules.npmDebugLog(log, root: root))
      let cache = "Library/Caches/com.oracle.java.Java-Updater/"
      _ = try create(cache + "Cache.db")
      let payload = try create(cache + "fsCachedData/" + UUID().uuidString)
      let java = root.appendingPathComponent(cache)
      precondition(!CleanRules.updaterDatabase(java))
      for file in [log, other, payload] {
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -10 * 86400)], ofItemAtPath: file.path)
      }
      let logs = CleanRules.developer(root).filter { $0.1 == CleanRules.npmLog }
      precondition(logs.map { Catalog.canonical($0.0) } == [Catalog.canonical(log)])
      let row = Item(log, CleanRules.npmLog)!
      precondition(CleanupSelection.recommended([row], running: []) == [row.id])
      precondition(!row.disposableCache(root: root))
      precondition(CleanRules.cache(java, extended: false).first?.1 == "Application caches")
      _ = try create(cache + "fsCachedData/keep")
      precondition(!CleanRules.updaterDatabase(java))
      print("PASS — bounded Java updater cache and aged npm debug logs")
    }
    let dist = try create(".gradle/wrapper/dists/gradle-9.7-bin/release/gradle.zip")
    try fm.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -120 * 86400)], ofItemAtPath: dist.path)
    precondition(CleanRules.developer(root).contains { $0.1 == CleanRules.distribution })
    let gradleTargets = CleanPlan(root: root, extended: false).targets(.developer)
    precondition(gradleTargets.contains { $0.1 == CleanRules.distribution })
    _ = try create(".gradle/daemon/9.7/x.log")
    precondition(!CleanRules.developer(root).contains { $0.1 == CleanRules.distribution })
    do {
      let invalid = try create(".gradle/daemon/9.6\n/x.log")
      let daemon = CleanPlan(root: root, extended: false).targets(.developer).filter { $0.1 == CleanRules.gradle }
      precondition(daemon.count == 1 && daemon[0].0.lastPathComponent == "9.7")
      try fm.removeItem(at: invalid.deletingLastPathComponent())
      var row = Item(daemon[0].0, CleanRules.gradle)!
      precondition(CleanupSelection.recommended([row], running: []).isEmpty)
      precondition(!row.disposableCache(root: root))
      row.gradleLocked = true
      precondition(CleanupSelection.bulk([row], running: []).isEmpty)
      let records = try (0..<49).map { n in Item(try create("pages/entry-\(n)"), CleanRules.gradle)!
      }
      let inventory = Item(try create("pages/probe"), CleanRules.inventory)!
      let power = Item(try create("pages/powerlog"), "System Data")!
      let vm = Item(try create("pages/vm"), "Manage Separately")!
      precondition(!vm.supplementalMeasurement && !row.supplementalMeasurement)
      precondition([inventory, power].allSatisfy { $0.supplementalMeasurement && !$0.includedInCleanTotal })
      precondition(CleanupSelection.bulk([inventory, power, vm], running: []).isEmpty)
      print("PASS — auxiliary measurements remain read-only and outside cleanup totals")
      let grouped = CleanCluster.ordered(records)
      precondition(
        grouped.count == 49 && grouped.dropFirst(40).count == 9
          && grouped.map(\.first.id) == records.map(\.id))
      print(
        "PASS — standard Gradle discovery, recent distribution exclusion, daemon protection and review grouping"
      )
    }
    precondition(cleanSize(10_512_000_000) == 10.5.formatted() + " GB")
    let savedList = root.appendingPathComponent("fixtures/background.plist")
    let registration = StartupSnapshot(
      checked: Date(), permissions: [parentApp.path: true, keepFile.path: true])
    try registration.save(to: savedList)
    let stored = StartupSnapshot.read(from: savedList)
    precondition(stored?.apps.count == 1 && stored?.apps.first?.url.path == parentApp.path)
    let outdated = StartupSnapshot(
      checked: Date(timeIntervalSinceNow: -3600), permissions: registration.permissions)
    precondition(outdated.apps.isEmpty)
    do {
      let id = StartupIdentity(identifier: "org.example.Test", team: "TEST123")
      var recorded = outdated
      recorded.identities = [parentApp.path: id]
      let stale = recorded.registrations { _ in id }
      precondition(stale.count == 1 && stale[0].allowed == nil)
      precondition(recorded.registrations { _ in nil }.isEmpty)
      precondition(recorded.registrations { _ in StartupIdentity(identifier: id.identifier, team: "OTHER") }.isEmpty)
      precondition(recorded.registrations { _ in StartupIdentity(identifier: "org.other", team: id.team) }.isEmpty)
      var row = Item(parentApp, "Allow in the background")!
      row.registrationNeedsRefresh = true
      row.loginLabel = "org.example.helper"
      row.allowed = true
      precondition(!row.startupEditable && !row.matchesEnabledFilter && row.startupPermission == nil)
      row.allowed = false
      precondition(row.startupPermission == nil && LaunchAgent.change(row) == "Refresh Startup first.")
      try recorded.save(to: savedList)
      precondition(StartupSnapshot.read(from: savedList)?.identities == recorded.identities)
      print("PASS — changed app requires recorded team and identifier, no state or editable login helper")
    }
    do {
      typealias Device = BluetoothAccessory
      let report = Device.connected("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Mouse":{"device_address":"aa:bb:cc:dd:ee:ff","device_minorType":"Mouse"}},
          {"Galaxy Buds Pro":{"device_minorType":"Headset","device_batteryLevelMain":"100%"}},
          {"Studio":{"device_batteryLevelLeft":"42%","device_batteryLevelRight":"21%","device_batteryLevelCase":"3%"}},
          {"Speaker":{"device_batteryLevelMain":"101%"}},
          {"Zero":{"device_batteryLevelMain":"0%"}}],
          "device_not_connected":[{"Offline":{"device_batteryLevelMain":"5%"}}]}]}
        """)
      let known = Device("Studio", type: "Headset", address: "aa:bb:cc:dd:ee:ff", percent: nil)
      let twin = Device("Studio", type: "Headset", address: "11:22:33:44:55:66", percent: nil)
      var source: [String: Any] = ["Name": "Studio", "Type": "Accessory Source",
        "Transport Type": "Bluetooth", "Is Present": true, "Current Capacity": 19, "Max Capacity": 20,
        "Accessory Identifier": "AA-BB-CC-DD-EE-FF", "Part Identifier": "Single"]
      precondition(Device.addingSources([source], to: [known,twin]).map(\.percent) == [95,nil])
      do {
        var left = source, right = source, batteryCase = source
        left["Part Identifier"] = "Left"
        right["Part Identifier"] = "Right"
        right["Current Capacity"] = 3
        batteryCase["Part Identifier"] = "Case"
        batteryCase["Current Capacity"] = 0
        let pair = Device.addingSources([left, right, batteryCase], to: [known, twin])
        precondition(pair.map(\.percent) == [15, nil])
        precondition(Device.addingSources([left, left], to: [known]) == [known])
        let weak = Device("Studio", percent: 1)
        let rows = Device.merge(hid: [weak], connected: [known, twin])
        precondition(rows.filter { $0.address != nil }.allSatisfy { $0.percent == nil })
        let data = Data(" -Studio (id=1)\t5%; discharging present: true".utf8)
        precondition(Device.addingPower(data, to: [known], sources: [batteryCase]) == [known])
        precondition(Device.numericPercent(NSNumber(value: true)) == nil)
        precondition(ResourceAlerts.lowAccessories([known, Device("Zero", percent: 0),
          Device("Low", percent: 19), Device("OK", percent: 20)]) == ["Zero", "Low"])
        precondition(Device.parseConnected(#"{"SPBluetoothDataType":[{"device_connected":false}]}"#) == nil)
      }
      source["Accessory Identifier"] = UUID().uuidString
      precondition(Device.addingSources([source], to: [known,twin]) == [known,twin])
      precondition(Device.addingSources([source], to: [known]).first?.percent == 95)
      source["Current Capacity"] = 0
      precondition(Device.addingSources([source], to: [known]).first?.percent == 0)
      source["Part Identifier"] = "Case"
      precondition(Device.addingSources([source], to: [known]) == [known])
      source["Part Identifier"] = "Single"
      source["Is Present"] = false
      precondition(Device.addingSources([source], to: [known]) == [known])
      print("PASS — Bluetooth accessory source identity, UUID fallback, case, disconnect, zero and ambiguity")
      let power = """
       -Owner’s Mouse (id=9)\t98%; discharging present: true
       -Buds (A123) (id=2)\t66%; discharging present: true
       -Buds (id=4)\t11%; discharging present: false
       -Wrong (id=5)\t102%; discharging present: true
      """.data(using: .macOSRoman)!
      let missing = Device("Buds (A123)", type: "Headset", percent: nil)
      let supplements = Device.addingPower(power, to: [Device("Owner’s Mouse", percent: 97), missing,
        Device("Buds", percent: nil), Device("Wrong", percent: nil)])
      precondition(supplements.map(\.percent) == [97,66,nil,nil])
      precondition(Device.addingPower(power, to: [missing, missing]).allSatisfy { $0.percent == nil })
      precondition(Device.addingPower(power + Data([10]) + power, to: [missing]) == [missing])
      let query = BluetoothSnapshot()
      let reportWithoutLevel = #"{"SPBluetoothDataType":[{"device_connected":[{"Buds (A123)":{"device_minorType":"Headset"}}]}]}"#
      let instant = ContinuousClock.now
      precondition(query.read(at: { instant }, report: { reportWithoutLevel }, power: { power }).first?.percent == 66)
      precondition(query.read(at: { instant.advanced(by: .seconds(3)) },
        report: { #"{"SPBluetoothDataType":[{"device_connected":[]}]}"# },
        power: { preconditionFailure("Power report cannot add disconnected devices") }).isEmpty)
      print("PASS — accessory power fallback, missing headset level, duplicate names and disconnect")
      let snapshot = BluetoothSnapshot()
      let origin = ContinuousClock.now
      func sample(_ seconds: Int, _ json: String?) -> [Device] {
        snapshot.read(at: { origin.advanced(by: .seconds(seconds)) }, report: { json })
      }
      let audio = #"{"SPBluetoothDataType":[{"device_connected":[{"Headset":{"device_batteryLevelMain":65}},{"Buds":{"device_batteryLevelLeft":"42 %","device_batteryLevelRight":true}}]}]}"#
      let connected = sample(0, audio)
      precondition(connected.map(\.percent) == [65,42])
      precondition(sample(2, nil) == connected && sample(4, "{") == connected)
      precondition(sample(6, nil).isEmpty && sample(7, audio) == connected)
      precondition(sample(9, #"{"SPBluetoothDataType":[{"device_connected":[]}]}"#).isEmpty)
      print("PASS — Bluetooth transient failure, expiry, reconnection and explicit disconnect")
      let mouse = Device("My Mouse", address: "AA-BB-CC-DD-EE-FF", percent: 99)
      let merged = Device.merge(hid: [mouse], connected: report)
      precondition(merged.map(\.name) == ["My Mouse","Galaxy Buds Pro","Studio","Speaker","Zero"])
      precondition(merged.map(\.percent) == [99,100,21,nil,0])
      precondition(Device.merge(hid:[mouse], connected: Device.connected("invalid")) == [mouse])
      precondition(Device.merge(hid:[mouse], connected: [Device("my mouse", percent:nil)]) == [mouse])
      precondition(Device.merge(hid:[mouse], connected: [Device("My Mouse",address:"112233445566",percent:80)]).count == 2)
      precondition(MonitorText.accessoryIcon("Galaxy Buds Pro Headset") == "earbuds")
      precondition(MonitorText.accessoryIcon("WH-1000XM Headset") == "headphones")
      print("PASS — connected Bluetooth audio, HID merge, earbud levels and disconnected devices")
    }
    precondition(MonitorText.processMemory(990 * 1_048_576 + 314_573) == "990.3 MB")
    precondition(MonitorText.processMemory(20 << 20) == "20 MB")
    precondition(MonitorText.processMemory(1 << 30) == "1 GB")
    let monitorHeight = MonitorLayout.height(accessories: 1, processes: true, tools: true, hasBattery: false)
    precondition(monitorHeight == 783)
    for (count, height) in [739, 783, 811, 839, 867, 895, 895].enumerated() {
      precondition(MonitorLayout.height(accessories: count, processes: true, tools: true,
        hasBattery: false) == CGFloat(height))
    }
    precondition(MonitorLayout.height(accessories: 4, processes: false, tools: false, hasBattery: true) == 528)
    precondition(MonitorLayout.height(accessories: 6, processes: false, tools: false, hasBattery: false) == 612)
    let smallScreen = CGRect(x: -1280, y: 0, width: 1280, height: 690)
    let compactFrame = MonitorLayout.frame(
      anchor: CGRect(x: -25, y: 692, width: 24, height: 24), visible: smallScreen,
      height: monitorHeight)
    precondition(
      compactFrame.width == 340 && compactFrame.maxX == -6 && compactFrame.minY == 6
        && compactFrame.maxY == 682)
    let narrow = MonitorLayout.frame(
      anchor: CGRect(x: 230, y: 500, width: 24, height: 24),
      visible: CGRect(x: 0, y: 0, width: 280, height: 500), height: monitorHeight)
    precondition(narrow == CGRect(x: 6, y: 6, width: 268, height: 486))
    print("PASS — compact monitor layout, accessory limits and short secondary display bounds")
    precondition(!MenuClick.opensTools(right: false, swapped: false))
    precondition(MenuClick.opensTools(right: true, swapped: false))
    precondition(MenuClick.opensTools(right: false, swapped: true))
    precondition(!MenuClick.opensTools(right: true, swapped: true))
    ProtectionTests.checkAwake()
    precondition(AwakeMode.both.arguments(hours: 0) == ["-di", "-w", String(getpid())])
    precondition(AwakeMode.screen.arguments(hours: 2).suffix(2) == ["-t", "7200"])
    precondition(AwakeMode.tasks.arguments(hours: 1).first == "-i")
    print("PASS — timed and indefinite menu wake modes")
    print("PASS — changed app registrations and both menu bar click preferences")
    try StartupSnapshot(
      checked: Date(timeIntervalSinceNow: -8 * 86400), permissions: registration.permissions
    ).save(to: savedList)
    precondition(StartupSnapshot.read(from: savedList) == nil)
    print("PASS — saved registration filtering and expiry")
    do {
      let app = parentApp.resolvingSymlinksInPath()
      let identity = StartupIdentity(identifier: "org.example.App", team: "TEAM")
      func history() -> [BackgroundApp] {
        StartupSnapshot.historicalApps(from: savedList, installed: [app.path]) { _ in identity }
      }
      var prior = StartupSnapshot(checked: Date(timeIntervalSinceNow: -8 * 86400),
        permissions: [app.path: true, keepFile.path: true])
      try prior.save(to: savedList)
      precondition(StartupSnapshot.read(from: savedList) == nil)
      precondition(history().count == 1 && history().first?.allowed == nil)
      precondition(StartupSnapshot.historicalApps(from: savedList, installed: []) { _ in identity }.isEmpty)
      precondition(StartupSnapshot.historicalApps(from: savedList, installed: [app.path]) { _ in nil }.isEmpty)
      prior.identities = [app.path: StartupIdentity(identifier: identity.identifier, team: "OTHER")]
      try prior.save(to: savedList)
      precondition(history().isEmpty)
      for age in [-60.0, 31.0 * 86400.0] {
        try StartupSnapshot(checked: Date(timeIntervalSinceNow: -age),
          permissions: prior.permissions).save(to: savedList)
        precondition(history().isEmpty)
      }
      print("PASS — historical Startup paths cannot restore permission, mismatched identities or missing apps")
    }
    do {
      let apps = (0..<9).map { root.appendingPathComponent("Measure-\($0).app") }
      for app in apps {
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 8192).write(to: app.appendingPathComponent("file"))
      }
      var measured = [Item](), progress = [Int]()
      await AppInventoryScan.measure(apps + [root.appendingPathComponent("gone.app")]) { batch, count in
        measured.append(contentsOf: batch)
        progress.append(count)
      }
      precondition(measured.count == apps.count && Set(measured.map(\.id)) == Set(apps.map(\.path)))
      precondition(progress.first == 1 && progress.last == 10 && progress == progress.sorted())
      for row in measured {
        precondition(!row.partial && row.bytes == Item(row.url, "Applications")?.bytes)
      }
      let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        await AppInventoryScan.measure(apps) { _,_ in preconditionFailure("cancel published") }
      }
      await task.value
      print("PASS — concurrent app sizes match serial, skip missing apps and honor cancellation")
    }
    precondition(ServicePresentation.failure("last terminating signal = Terminated: 15") == -15)
    precondition(ServicePresentation.failure("last terminating signal = 9") == -9)
    for invalid in ["0", "-2", "999", "unknown", "Killed: 9 trailing"] {
      precondition(ServicePresentation.failure("last terminating signal = " + invalid) == nil)
    }
    print("PASS — Startup represents launchd signal terminations as negative status codes")
    precondition(ServicePresentation.failure("last exit code = 0") == nil)
    precondition(ServicePresentation.failure("state = running\n  last exit code = 1") == 1)
    precondition(ServicePresentation.failure("last exit code = (never exited)") == nil)
    var status = ServiceInfo(
      label: "org.example.demo", name: "Demo", detail: "Test", allowed: true, editable: false,
      missing: true)
    precondition(!status.issue && status.warning == "Missing program")
    status.lastExit = 1
    precondition(status.issue && status.warning == "Error" && status.hint.contains("code: 1"))
    precondition(
      ServicePresentation.name("com.microsoft.SyncReporter", fallback: "SyncReporter") == "OneDrive"
    )
    precondition(
      ServicePresentation.detail("org.example.demo", kind: "User background service")
        == "User background service")
    print("PASS — Startup exit codes, missing program status and product labels")
    do {
      let bin = root.appendingPathComponent(".local/bin")
      try fm.createDirectory(at: bin, withIntermediateDirectories: true)
      let link = bin.appendingPathComponent("tool")
      let target = root.appendingPathComponent("missing-command")
      try fm.createSymbolicLink(at: link, withDestinationURL: target)
      let links = try CommandLink.scan(root: root)
      precondition(links.count == 1 && !Repairs.auditLinks(root: root).0)
      var movedLink: URL?
      try links[0].recycle(root: root) { movedLink = $0 }
      precondition(movedLink.map(Catalog.canonical) == Catalog.canonical(link))
      try Data().write(to: target)
      precondition((try? CommandLink.scan(root: root).isEmpty) == true)
      do {
        try links[0].recycle(root: root) { _ in fatalError("repaired link moved") }
        fatalError("link accepted")
      } catch {}
      try fm.removeItem(at: link)
      try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "another-missing-command")
      do {
        try links[0].recycle(root: root) { _ in fatalError("changed link moved") }
        fatalError("replacement accepted")
      } catch {}
      print("PASS — broken command links are rechecked before moving only the selected link")
    }
    let serviceURL = root.appendingPathComponent("Library/LaunchAgents/org.example.test.plist")
    precondition(
      ServiceInfo.inspect(
        serviceURL, system: false, overrides: ["org.example.test": true], root: root)?.allowed
        == false)
    precondition(
      ServiceInfo.inspect(serviceURL, system: true, overrides: [:], root: root)?.editable == false)
    print(
      "PASS — cache boundaries, rotated logs, runtime validation, review export, disk ranking and background services"
    )
    print("Detected \(Scan.apps().count) application bundles")
  }
}

extension Tests {
  @MainActor static func systemCleanChecks() async throws {
    let now = Int(Date().timeIntervalSince1970)
    func check(_ path: String, _ age: Int, _ expected: SystemClean?) {
      precondition(SystemClean.rule(for: path, modified: now - age, now: now) == expected, path)
    }
    let week = 7 * 86400
    check("/Library/Developer/CoreSimulator/Caches/a/b/c/d/e/f/g/h", 10, .simulator)
    check("/Library/Developer/CoreSimulator/Caches/a/b/c/d/e/f/g/h/i", 10, nil)
    let ticket = CleanTicket(token: UUID(), path: CleanTicket.installer, device: 1,
      inode: 2, seconds: now - 16 * 86400, nanos: 1, bytes: 8192)
    let staged = Item(ticket: ticket)!
    precondition(staged.stamp.directory && staged.systemCleanup && !staged.partial)
    precondition(CleanupSelection.recommended([staged], running: []).isEmpty)
    precondition(CleanupSelection.bulk([staged], running: []).isEmpty)
    precondition((try? staged.validateMove()) == nil && (try? SystemClean.checkedCommand(staged)) == nil)
    precondition(CleanClient.state == .unavailable && CleanClient.connection() == nil)
    precondition(PersonalEdition.active && PersonalEdition.explanation.contains("Developer ID"))
    precondition(FanClient.live.state() == .unsupported && FanChannel.connect() == nil)
    precondition(FanClient.Action.allCases.allSatisfy { !FanClient.Registration.unsupported.permits($0) })
    let marker = "<PackageName>AdobeBridge16.0-mul</PackageName><PackageScheme>hd-standard</PackageScheme>"
    precondition(SystemTrash.bridgeMetadata(Data(marker.utf8)))
    precondition(!SystemTrash.bridgeMetadata(Data(("<!ENTITY bad>" + marker).utf8)))
    precondition(!SystemTrash.bridgeMetadata(Data(marker.replacingOccurrences(of: "16.0", with: "17.0").utf8)))
    precondition(!SystemTrash.bridgeMetadata(Data((marker + String(repeating: " ", count: 131072)).utf8)))
    print("PASS — Clean helper staging review, disabled unsigned registration, simulator depth and Adobe package checks")
    check("/Library/Caches/t.cache", week, nil)
    check("/Library/Caches/a/b/c/d/t.tmp", week + 1, .library)
    check("/Library/Caches/a/b/c/d/e/t.log", week + 1, nil)
    check("/Library/Caches/com.apple.TCC/t.tmp", week + 1, nil)
    check("/Library/CachesX/t.tmp", week + 1, nil)
    check("/Library/Caches/a/../t.tmp", week + 1, nil)
    check("/Library/Caches/com.apple.iconservices.store/ab/resource", 10, .icons)
    check("/private/var/log/v/1.gz", week + 1, .logs)
    check("/private/var/log/a/b/c/t.asl", week + 1, nil)
    check("/Library/Logs/DiagnosticReports/App.ips", week + 1, .crash)
    check("/private/var/db/DiagnosticPipeline/a/b/report", week + 1, .pipeline)
    check("/private/var/db/reportmemoryexception/MemoryLimitViolations/file", 30 * 86400, nil)
    check("/private/var/db/reportmemoryexception/MemoryLimitViolations/file", 31 * 86400, .memory)
    check("/Library/Logs/adobegc.log", week + 1, .adobeGC)
    check("/Library/Logs/Other/adobegc.log", week + 1, nil)
    check("/Library/Logs/Adobe/x/file", week + 1, .adobe)
    check("/Library/Logs/CreativeCloud/file", week + 1, .creativeCloud)
    let download = "/private/var/folders/zz/abc_1/T/com.apple.idleassetsd/CFNetworkDownload_1.tmp"
    check(download, 3600, nil)
    check(download, 3601, .wallpaper)
    check(download.replacingOccurrences(of: "/zz/", with: "/z/"), 3601, nil)
    check(download.replacingOccurrences(of: "/T/", with: "/C/"), 3601, nil)
    check("/private/var/db/diagnostics/Persist/file", 60 * 86400, nil)
    print("PASS — fixed system roots, protected paths, suffixes, depths and age cutoffs")

    let base = URL(fileURLWithPath: SystemClean.physical(fm.temporaryDirectory)!, isDirectory: true)
      .appendingPathComponent("Lykos System ' " + UUID().uuidString)
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    let old = Date(timeIntervalSince1970: Double(now - 16 * 86400))
    func create(_ name: String) throws -> URL {
      let path = base.appendingPathComponent(name)
      try Data(repeating: 5, count: 1024).write(to: path)
      try fm.setAttributes([.modificationDate: old], ofItemAtPath: path.path)
      return path
    }
    let folder = Item(base, SystemTrash.group, reportedBytes: 100)!
    precondition(!SystemTrash.verified(base) && (try? folder.validateMove()) == nil)
    precondition(CleanupSelection.bulk([folder], running: []).isEmpty)
    precondition(CleanupSelection.recommended([folder], running: []).isEmpty)
    let first = try create("first ' & file.tmp")
    let second = try create("second.cache")
    let third = try create("third.log")
    let other = try create("unrelated")
    try fm.setAttributes([.modificationDate: old], ofItemAtPath: base.path)
    precondition(SystemClean.staleInstaller(base, now: now))
    try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: other.path)
    precondition(!SystemClean.staleInstaller(base, now: now))
    try fm.createSymbolicLink(at: base.appendingPathComponent("alias.tmp"), withDestinationURL: first)
    try fm.linkItem(at: other, to: base.appendingPathComponent("copy.tmp"))
    let aliasBase = URL(fileURLWithPath: Catalog.canonical(base), isDirectory: true)
    let files = SystemClean.library.files(under: aliasBase, now: now)
    precondition(SystemClean.physical(aliasBase) == base.path)
    precondition(Set(files.compactMap(SystemClean.physical)) == Set([first, second, third].map(\.path)))
    let items = [first, second, third].map { Item($0, SystemClean.group)! }
    precondition(CleanupSelection.bulk(items, running: []).isEmpty)
    precondition(CleanupSelection.recommended(items, running: []).isEmpty)
    precondition(CacheRemoval.permanentIDs(items, enabled: true).isEmpty)
    for row in items {
      precondition((try? SystemClean.checkedCommand(row)) == nil)
      precondition((try? row.validateMove()) == nil)
    }
    let store = Store(summaryKind: .clean)
    store.rows = items
    store.selection = Set(items.map(\.id))
    await store.remove(quit: false, reviewed: items.map(Store.ReviewedTarget.init))
    precondition(store.message.contains("confirm permanent deletion") && store.rows.count == 3)
    let installer = base.appendingPathComponent("Install macOS Example.app")
    let info = installer.appendingPathComponent("Contents/Info.plist")
    try fm.createDirectory(at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
    for (version, valid) in [("14.2", true), ("15.0", false), ("16.1", false), ("14..4", false)] {
      let data = try PropertyListSerialization.data(fromPropertyList: [
        "CFBundleIdentifier": "com.apple.InstallAssistant.Example", "DTPlatformVersion": version
      ], format: .binary, options: 0)
      try data.write(to: info)
      precondition(SystemClean.olderInstaller(installer, current: 15) == valid)
    }
    let registration = base.appendingPathComponent("org.example.Service.plist")
    for (program, gone) in [(first.path, false), (base.path + "/gone", true), ("relative", false)] {
      let data = try PropertyListSerialization.data(fromPropertyList: [
        "Label": "org.example.Service", "ProgramArguments": [program]
      ], format: .binary, options: 0)
      try data.write(to: registration)
      precondition(OrphanService.missingProgram(registration) == gone)
    }
    try await orphanChecks(base, registration)
    let steps = try items.map(SystemClean.fixtureStep)
    let denial = SystemClean.runBatch(steps) { _ in (false, "(-128)") }
    precondition(denial.0 == 0 && denial.1?.contains("cancelled") == true)
    try Data([8, 9]).write(to: second, options: .atomic)
    let result = SystemClean.runBatch(steps) { command("/bin/sh", ["-c", $0]) }
    precondition(result.0 == 1 && result.1 != nil)
    precondition(Stamp(first) == nil && Stamp(second) != nil && Stamp(third) == items.last?.stamp)
    precondition(Stamp(other) != nil)
    print("PASS — installer freshness, system confirmation, denied approval, quoted paths and changed-file stop")
  }

  private actor LaneBarrier {
    private(set) var started = Set<CleanLane>()
    func enter(_ lane: CleanLane) async {
      precondition(started.insert(lane).inserted)
      let start = ContinuousClock.now
      while started.count < 13 {
        precondition(start.duration(to: .now) < .seconds(5), "Scan lanes ran serially")
        await Task.yield()
      }
    }
  }

  static func cleanLaneChecks(root: URL, cache: URL) async throws {
    precondition(CleanLane.allCases.count == 13)
    let barrier = LaneBarrier()
    var labels = [String]()
    let progress = CleanProgress { detail, _ in labels.append(detail) }
    let folder = cache.deletingLastPathComponent()
    let row = Item(folder, "Application caches", cleanProgress: progress)!
    precondition(row.bytes == Item(cache, "")!.bytes && !row.partial)
    precondition(labels.first == (row.id as NSString).abbreviatingWithTildeInPath + " · 1 / 13")
    let duplicate = Item(folder, CleanRules.inventory)!
    let merged = await CleanPlan.collect(progress: progress) { lane in
      await barrier.enter(lane)
      if lane == .caches {
        try? await Task.sleep(for: .milliseconds(20))
        return [row]
      }
      return [duplicate]
    }
    precondition(merged.count == 1 && merged.first?.group == row.group)
    precondition(labels.count == 14)
    for (offset, label) in labels.enumerated() {
      precondition(label.hasSuffix(" · \(min(13, offset + 1)) / 13"))
    }
    print("PASS — all 13 scan tasks overlap, completion is capped and results merge deterministically")

    let base = root.appendingPathComponent("lane-fixtures")
    defer { try? fm.removeItem(at: base) }
    let cases: [CleanLane: String] = [
      .cloud: "Dropbox/.dropbox.cache", .design: "Library/Application Support/Figma/Cache",
      .applications: "Library/Application Support/Steam/htmlcache",
      .browsers: "Library/Application Support/Microsoft Edge/Default/Cache",
      .communication: "Library/Application Support/Slack/Code Cache",
      .developer: ".bun/install/cache", .caches: "Library/Application Support/CrashReporter",
    ]
    for path in cases.values {
      let folder = base.appendingPathComponent(path)
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data(repeating: 42, count: 8192).write(to: folder.appendingPathComponent("file"))
    }
    let outside = base.appendingPathComponent("unrelated")
    try fm.createDirectory(at: outside.appendingPathComponent("Common/Media Cache Files"),
      withIntermediateDirectories: true)
    try Data(repeating: 7, count: 8192).write(
      to: outside.appendingPathComponent("Common/Media Cache Files/test"))
    try fm.createSymbolicLink(at: base.appendingPathComponent("Library/Application Support/Adobe"),
      withDestinationURL: outside)
    let plan = CleanPlan(root: base, extended: false)
    for (lane, path) in cases {
      precondition(plan.targets(lane).contains { $0.0.path == base.appendingPathComponent(path).path })
    }
    let rows = await plan.run(progress: CleanProgress { _, _ in })
    precondition(rows.count == cases.count && rows.allSatisfy { $0.managedExternally })
    precondition(ScanSummary(.clean, rows: rows).bytes == 0)
    precondition(CleanupSelection.bulk(rows, running: []).isEmpty)
    precondition(CleanupSelection.recommended(rows, running: []).isEmpty)
    for item in rows {
      precondition(!CacheHolders.matches(item, bundleID: item.name))
      precondition(!item.disposableCache(root: base))
      do {
        try item.trash { _ in preconditionFailure("Inventory item reached Trash") }
        preconditionFailure("Inventory move was allowed")
      } catch {}
    }
    print("PASS — separate app, browser, design, cloud, developer and chat inventory is read-only")

    let pending = LaneBarrier()
    let scan = Task {
      await CleanPlan.collect(progress: CleanProgress { _, _ in }) { lane in
        await pending.enter(lane)
        while !Task.isCancelled { await Task.yield() }
        return [row]
      }
    }
    while await pending.started.count < 13 { await Task.yield() }
    scan.cancel()
    let cancelled = await scan.value
    precondition(cancelled.isEmpty)
    print("PASS — cancellation reaches all 13 children and discards pending rows")
  }

  @MainActor static func permissionChecks() async throws {
    let changes = [EACCES, 0, EPERM, ENOENT, EIO].map(DiskAccess.classify)
    precondition(changes == [.denied, .readable, .denied, .unknown, .unknown])
    precondition(changes.map(\.suggestSettings) == [true, false, true, false, false])
    precondition(changes.map(\.restrictScan) == [true, false, true, true, true])
    print("PASS — returning from Settings handles grants, revocation and missing protected files")

    let permissions = AlertPermission()
    var prompts = 0
    for status in [UNAuthorizationStatus.authorized, .provisional, .denied] {
      let enabled = try await permissions.resolve(status: { status }, request: { prompts += 1; return false })
      precondition(enabled == (status != .denied) && prompts == 0)
    }
    let first = Task { @MainActor in
      try await permissions.resolve(status: { .notDetermined }, request: {
        prompts += 1
        try await Task.sleep(for: .milliseconds(20))
        return true
      })
    }
    let second = Task { @MainActor in
      try await permissions.resolve(status: { .notDetermined }, request: {
        prompts += 1
        try await Task.sleep(for: .milliseconds(20))
        return true
      })
    }
    let results = try await [first.value, second.value]
    precondition(results == [true, true] && prompts == 1)
    let revoked = try await permissions.resolve(status: { .denied }, request: { fatalError() })
    precondition(!revoked)
    print("PASS — concurrent alert preferences share one system request and recheck later revocation")
  }
}

extension Tests {
  @MainActor static func orphanChecks(_ base: URL, _ registration: URL) async throws {
    let apps = base.appendingPathComponent("Applications")
    try fm.createDirectory(at: apps, withIntermediateDirectories: false)
    try checkConsumerHelpers(apps)
    checkOrphanIdentity(registration)
    let office = "com.microsoft.office.licensingV3.helper"
    let finder = "/System/Library/CoreServices/Finder.app"
    func absent(_ hits: [String]? = [], control: [String]? = ["/System/Library/CoreServices/Finder.app"]) -> Bool {
      OrphanService.hostsAbsent(office, roots: [apps], ids: OrphanService.identities(office),
        end: .now.advanced(by: .seconds(8))) { $0.first == "-onlyin" ? control : hits }
    }
    for generation in ["2", "3", "104"] {
      let id = "com.microsoft.office.licensingV" + generation + ".helper"
      precondition(OrphanService.officeLocation(OrphanService.helperRoot + "/" + id))
      precondition(OrphanService.officeLocation("/Library/LaunchDaemons/" + id + ".plist"))
      precondition(!OrphanService.officeLocation(OrphanService.helperRoot + "/sub/" + id))
      precondition(OrphanService.owner(id)?.signingID == id)
      precondition(OrphanService.identities(id).isSuperset(of: ["com.microsoft.word", "com.microsoft.excel",
        "com.microsoft.powerpoint", "com.microsoft.outlook", "com.microsoft.onenote"]))
    }
    for bad in ["V", "V1a", "V-1", "V1.2"] {
      precondition(OrphanService.owner("com.microsoft.office.licensing" + bad + ".helper") == nil)
    }
    precondition(OrphanService.owner("com.microsoft.autoupdate.helper") == nil)
    precondition(OrphanService.alternateHost("com.nektony.ac.service") == "/Applications/App Cleaner & Uninstaller.app")
    precondition(OrphanService.alternateHost("com.sogou.input") == "/Library/Input Methods/SogouInput.app")
    precondition(absent() && !absent(nil) && !absent([], control: []) && !absent([finder]))
    precondition(OrphanService.trashHit("/Volumes/Disk/.Trashes/503/Test.app"))
    precondition(!OrphanService.trashHit("/Volumes/Disk/Nested/.Trashes/503/Test.app"))
    precondition(!OrphanService.trashHit("/Volumes/Disk/.Trashes/503/../../Test.app"))
    for app in ["Word", "Excel", "PowerPoint", "Outlook", "OneNote"] {
      let named = apps.appendingPathComponent("Microsoft " + app + ".app")
      try fm.createDirectory(at: named, withIntermediateDirectories: false)
      precondition(!absent())
      try fm.removeItem(at: named)
      let renamed = apps.appendingPathComponent("Setapp/Renamed.app/Contents")
      try fm.createDirectory(at: renamed, withIntermediateDirectories: true)
      let metadata = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.microsoft." + app],
        format: .binary, options: 0)
      try metadata.write(to: renamed.appendingPathComponent("Info.plist"))
      precondition(!absent())
      try fm.removeItem(at: renamed.deletingLastPathComponent())
    }
    precondition(absent())
    print("PASS — shared Office helpers, renamed hosts, alternate locations, Spotlight control and Trash boundaries")
    precondition(OrphanService.protected("com.apple.foo"))
    precondition(OrphanService.protected("com.example.MDMclient"))
    precondition(OrphanService.protected("com.tw93.MoleApp.systemhelper"))
    precondition(!OrphanService.protected("org.example.resetdns"))
    precondition(OrphanService.owner("com.example.anonymous") == nil)
    precondition(OrphanService.identities("us.zoom.ZoomDaemon").contains("us.zoom.xos"))
    precondition(OrphanService.identities("org.example.HELPER").contains("org.example"))
    precondition(!OrphanService.missingApp("/Applications/Missing.app/../test"))
    precondition(!OrphanService.missingApp("/Volumes/Disk/Name.app/Contents/a"))
    precondition(OrphanService.missingApp("/Applications/" + UUID().uuidString + ".app/Contents/tool"))
    let roots = ["Agents", "Daemons"].map { base.appendingPathComponent($0, isDirectory: true) }
    for root in roots { try fm.createDirectory(at: root, withIntermediateDirectories: false) }
    let sample = base.appendingPathComponent("org.example.Gone.plist")
    let missing = "/Applications/" + UUID().uuidString + ".app/Contents/MacOS/Tool"
    for (program, valid) in [(missing, true), ("/bin/sh", false), ("/Volumes/External/Tool", false),
      ("/Applications/../tmp/Gone.app/Contents/tool", false), ("/Applications/MDM.app/Contents/helper", false)] {
      let data = try PropertyListSerialization.data(fromPropertyList: [
        "Label": "org.example.Gone", "Program": program, "ProgramArguments": [missing]
      ], format: .binary, options: 0)
      try data.write(to: sample)
      precondition(OrphanService.orphanRegistration(sample) == valid)
      precondition(!OrphanService.verified(sample))
    }
    precondition(OrphanService.owner("com.docker.vmnetd")?.signingID == "com.docker.vmnetd")
    precondition(OrphanService.owner("com.docker.socket")?.signingID == "com.docker")
    precondition(!OrphanService.signedHelper(base.appendingPathComponent("com.docker.socket")))
    let helper = base.appendingPathComponent("org.example.helper")
    try Data([1]).write(to: helper)
    precondition(OrphanService.unreferenced(helper, roots: roots))
    for root in roots {
      let file = root.appendingPathComponent("service.plist")
      for plist: [String: Any] in [["Program": helper.path], ["ProgramArguments": [helper.path]],
        ["Program": "", "ProgramArguments": [helper.path]]] {
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: file)
        precondition(!OrphanService.unreferenced(helper, roots: roots))
      }
      try Data([0]).write(to: file)
      precondition(!OrphanService.unreferenced(helper, roots: roots))
      try fm.removeItem(at: file)
      try fm.createSymbolicLink(at: file, withDestinationURL: registration)
      precondition(!OrphanService.unreferenced(helper, roots: roots))
      try fm.removeItem(at: file)
    }
    let row = Item(registration, OrphanService.group)!
    precondition((try? row.validateMove()) == nil && !row.disposableCache())
    precondition(CleanupSelection.recommended([row], running: []).isEmpty)
    precondition(CleanupSelection.bulk([row], running: []).isEmpty)
    let store = Store(summaryKind: .clean)
    store.rows = [row]
    store.selection = [row.id]
    await store.remove(quit: false, reviewed: [Store.ReviewedTarget(row)])
    precondition(store.message.contains("orphaned service") && store.rows.count == 1)
    let logs = Item(base, "System Data", reportedBytes: 100)!
    precondition(logs.managedExternally && !CleanupSelection.eligible(logs, running: []))
    print("PASS — orphan ownership, protected vendors, cross-directory references, malformed plists, review and log guards")
  }
}

extension Tests {
  static func checkConsumerHelpers(_ apps: URL) throws {
    for bad in ["com.apple.tool", "com.vendor..tool", "org.example.tool/child",
      "tool.sh", "vendor_tool", "org.chromium.chromoting.helper", "com.microsoft.autoupdate.helper",
      "homebrew.mxcl.example", "com.tw93.MoleApp.systemhelper", "com.example.helper\n"] {
      precondition(!OrphanService.helperNameAllowed(bad), bad)
    }
    for suffix in OrphanService.sidecars {
      precondition(!OrphanService.helperNameAllowed("com.vendor.agent." + suffix.uppercased()))
    }
    precondition(OrphanService.helperNameAllowed("us.zoom.ZoomDaemon"))
    precondition(OrphanService.helperNameAllowed("io.example"))
    precondition(OrphanService.owner("io.example") == nil)
    precondition(OrphanSignature.developerID != nil)
    let unsigned = apps.appendingPathComponent("com.brave.Browser.UpdaterPrivilegedHelper")
    try Data([0,1,2]).write(to: unsigned)
    precondition(OrphanSignature.verifiedCode(unsigned) == nil)
    precondition(!OrphanService.signedHelper(unsigned))
    try fm.removeItem(at: unsigned)
    precondition(OrphanSignature.verifiedCode(URL(fileURLWithPath: "/usr/bin/true")) == nil)
    print("PASS — Developer ID certificate requirement rejects unsigned and Apple system executables")
    let finder = "/System/Library/CoreServices/Finder.app"
    for (helper, id) in [("com.xk72.charles.ProxyHelper", "com.xk72.charles"),
      ("com.brave.Browser.UpdaterPrivilegedHelper", "com.brave.browser.nightly"),
      ("eu.exelban.Stats.SMC.Helper", "eu.exelban.stats"),
      ("com.google.Chrome.UpdaterPrivilegedHelper", "com.google.chrome.dev"),
      ("com.microsoft.EdgeUpdater.helper", "com.microsoft.edgemac.canary")] {
      let ids = OrphanService.identities(helper)
      precondition(OrphanService.owner(helper)?.signingID == helper && ids.contains(id))
      func absent(_ seconds: Int = 8) -> Bool {
        OrphanService.hostsAbsent(helper, roots: [apps], ids: ids, end: .now.advanced(by: .seconds(seconds))) {
          $0.first == "-onlyin" ? [finder] : []
        }
      }
      precondition(absent() && !absent(-1))
      let host = apps.appendingPathComponent("Renamed.app")
      let contents = host.appendingPathComponent("Contents")
      let embedded = contents.appendingPathComponent("Library/LaunchServices")
      try fm.createDirectory(at: embedded, withIntermediateDirectories: true)
      let binary = embedded.appendingPathComponent(helper)
      try Data([0]).write(to: binary)
      precondition(!absent())
      try fm.removeItem(at: binary)
      let info = contents.appendingPathComponent("Info.plist")
      try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id.uppercased()],
        format: .binary, options: 0).write(to: info)
      precondition(!absent())
      try Data([0]).write(to: info)
      precondition(!absent())
      try fm.removeItem(at: host)
      precondition(absent())
    }
    print("PASS — restricted helper filenames, signed client mappings, renamed release channels, malformed hosts and timeouts")
  }
}

extension Tests {
  static func checkOrphanIdentity(_ fixture: URL) {
    let stamp = Stamp(fixture)!
    var parent = stat(), leaf = stat()
    precondition(lstat(fixture.path, &leaf) == 0)
    parent.st_mode = S_IFDIR | 0o755
    leaf.st_uid = 0
    leaf.st_mode = S_IFREG | 0o755
    func accepts(_ executable: Bool = true) -> Bool {
      OrphanService.trustedEntry(parent: parent, leaf: leaf, reviewed: stamp, executable: executable)
    }
    precondition(accepts() && !OrphanService.matchesReview(fixture, stamp))
    parent.st_uid = 501
    precondition(!accepts())
    parent.st_uid = 0
    parent.st_mode = S_IFDIR | 0o775
    precondition(!accepts())
    parent.st_mode = S_IFDIR | 0o755
    leaf.st_mode = S_IFREG | 0o644
    precondition(!accepts() && accepts(false))
    leaf.st_mode = S_IFLNK | 0o755
    precondition(!accepts(false))
    leaf.st_mode = S_IFREG | 0o777
    precondition(!accepts())
    leaf.st_mode = S_IFREG | 0o755
    leaf.st_uid = 501
    precondition(!accepts())
    leaf.st_uid = 0
    leaf.st_nlink = 2
    precondition(!accepts())
    leaf.st_nlink = 1
    leaf.st_dev ^= 1
    precondition(!accepts())
    leaf.st_dev = stamp.device
    leaf.st_ino ^= 1
    precondition(!accepts())
    leaf.st_ino = stamp.inode
    leaf.st_mtimespec.tv_nsec ^= 1
    precondition(!accepts())
    print("PASS — reviewed service identity, physical directory ownership, executable modes and link counts")
  }
}
