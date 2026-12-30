import Foundation

enum DryRunTests {
  @MainActor static func run(_ root: URL) async throws {
    precondition(!DryRun.requested([:], []))
    precondition(DryRun.requested(["BURROW_SIMULATE": "1"], []))
    precondition(DryRun.requested(["LYKOS_SIMULATE": "1"], []))
    precondition(DryRun.requested([:], ["Lykos", "--simulate"]))
    precondition(!DryRun.requested(["LYKOS_SIMULATE": "0"], ["--simulate-off"]))
    for useFlag in [true, false] {
      let child = Process()
      child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      child.arguments = ["--dry-run-smoke"] + (useFlag ? ["--simulate"] : [])
      var env = ProcessInfo.processInfo.environment
      env["LYKOS_SIMULATE"] = useFlag ? nil : "1"
      child.environment = env
      try child.run()
      child.waitUntilExit()
      precondition(child.terminationStatus == 0)
    }
    let mode = DryRun.shared
    precondition(!mode.enabled && !DryRun.active)
    let suite = "DryRun-" + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let folder = root.appendingPathComponent(suite)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = folder.appendingPathComponent("sample")
    let bytes = Data("unchanged".utf8)
    try bytes.write(to: file)
    let item = Item(file, "Application caches", reportedBytes: 4096)!
    let blocked = Item(folder, "Protected container", reportedBytes: 8192)!
    let store = Store(summaryKind: .clean, defaults: prefs)
    store.rows = [item, blocked]
    store.selection = [item.id]
    store.fixtureMove = { _ in preconditionFailure("Unexpected transfer") }
    let journal = RemovalJournal(file: folder.appendingPathComponent("journal"), trash: folder)
    store.fixtureJournal = journal
    let token = ActiveOperations.begin()
    precondition(!mode.set(true))
    ActiveOperations.finish(token)
    precondition(mode.set(true) && DryRun.active)
    defer { _ = mode.set(false) }
    let runner = ProcessRunner { _, _, _ in preconditionFailure("Unexpected process") }
    for (path, args) in [("/bin/launchctl", ["disable", "system/test"]),
      ("/bin/rm", ["fixture"]), ("/usr/bin/osascript", ["-e", "test"]),
      ("/usr/bin/xcrun", ["simctl", "runtime", "delete"]), ("/bin/sh", ["-c", "test"])] {
      let evidence = runner.run(path, args)
      precondition(!evidence.complete && evidence.termination == .launchFailed(DryRun.banner))
    }
    let detached = await Task.detached { DryRun.active }.value
    precondition(detached && ProcessRunner.readOnly("/bin/launchctl", ["print", "system/test"]))
    print("PASS — Dry-Run triggers, busy lock, detached propagation and blocked subprocesses")

    await store.remove(quit: true, permanent: [item.id], confirmSystem: true)
    let report = mode.report!
    precondition(report.estimatedBytes == 4096 && report.protectedItems == 1)
    precondition(report.entries.first?.action == "Permanent deletion")
    precondition(store.rows.count == 2 && store.selection == [item.id] && !store.removing)
    let stillHere = try Data(contentsOf: file)
    precondition(bytes == stillHere && !journal.pending)
    let export = folder.appendingPathComponent("report.json")
    precondition(!fm.fileExists(atPath: export.path))
    try report.export(to: export)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let saved = try decoder.decode(PreviewReport.self, from: Data(contentsOf: export))
    precondition(saved.entries == report.entries && saved.estimatedBytes == 4096)
    let grouped = PreviewReport("Demo", [.init("A","one","path",activePIDs:[42,51]),
      .init("B","two","path",bytes:20,protection:"locked",activePIDs:[42])])
    precondition(grouped.activeProcesses == 2 && grouped.estimatedBytes == 0)
    print("PASS — Dry-Run preview excludes locked bytes, deduplicates processes and exports only on request")

    func refuses(_ work: () throws -> Void) {
      do { try work(); preconditionFailure("Unexpected write") } catch {}
    }
    refuses { try item.trash { _ in preconditionFailure() } }
    refuses { try journal.begin([item]) }
    refuses { try OptimizeRecovery(root: folder).scripts { _ in preconditionFailure() } }
    refuses { try TrafficArchive(directory: folder).save([]) }
    let system = SystemClean.runBatch(["fixture"]) { _ in preconditionFailure() }
    precondition(system.0 == 0 && system.1 != nil)
    let jobs = MaintenanceState(defaults: prefs)
    jobs.selected = [Job.all[0].id]
    let task = jobs.beginConfirmedRun(perform: { _ in preconditionFailure() })
    precondition(task == nil && !jobs.running && mode.report?.operation == "Optimize")
    let service = LaunchAgent.apply(item, root: folder, readOverrides: { _ in preconditionFailure() },
      request: { _,_,_ in preconditionFailure() })
    precondition(service == DryRun.banner)
    let fan = ControlSession(wireless: false, defaults: prefs, inspect: { _ in preconditionFailure() },
      connect: { preconditionFailure() })
    fan.begin(.cool)
    precondition(fan.mode == nil && !fan.needsVerification)
    let battery = try ChargeReading.parse("""
      {"configuration":{"enabled":false,"allowNonRootAccess":true,"upperLimitPercent":100,"chargeOnceTargetPercent":null},
       "compatibility":{"chargingControl":true,"chargeControlMode":"firmware","supportedLimits":[80,85,90,95,100],"calibration":true},
       "charging":{"pluggedIn":true,"chargeLimitPending":false},"battery":{"currentChargePercent":63},"calibration":{"phase":"Idle"}}
      """)
    refuses { _ = try ChargeReading.apply(.limit, expected: battery, cap: 85, run: { _ in preconditionFailure() }) }
    let authorized = try await AlertPermission.shared.check()
    precondition(!authorized)
    let speed = SpeedCheck { preconditionFailure() }
    speed.start()
    precondition(!speed.running)
    let package = PackageUpdate(source: .formula, name: "fixture", installed: "1", latest: "2", detail: "")
    store.upgradePackages([package])
    precondition(!store.upgradingPackages && mode.report?.operation == "Updates")
    let result = PackageUpdate.upgrade([package], codex: nil,
      inventory: { _ in preconditionFailure() }, execute: { _ in preconditionFailure() })
    precondition(result.remaining == [package])
    print("PASS — Dry-Run intercepts Optimize, Startup, Updates, fan, speed, admin, Trash and recovery")

    let log = folder.appendingPathComponent("history")
    Operations.record("preview", file: log)
    CleanupHistory.record(item, cleanup: true, defaults: prefs)
    store.summaryDefaults.set(true, forKey: suite)
    mode.scratch["test"] = true
    precondition(!fm.fileExists(atPath: log.path) && !journal.pending)
    precondition(prefs.persistentDomain(forName: suite)?.isEmpty != false)
    precondition(!UserDefaults.standard.bool(forKey: suite))
    precondition(mode.set(false) && !DryRun.active && mode.report == nil && mode.scratch.isEmpty)
    precondition(store.summaryDefaults === prefs)
    let mock = ProcessRunner { _, _, _ in ProcessEvidence(.exit(0)) }
    precondition(mock.run("/test/fixture", []).termination == .exit(0))
    print("PASS — Dry-Run history and preference isolation and live transport restored")
  }
}
