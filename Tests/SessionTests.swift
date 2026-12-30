import AppKit
import Cocoa

enum SessionTests {
  // Directory listings under /tmp and /var can include /private even when
  // resolvingSymlinksInPath() omits it. Keep strict path checks in production.
  static func makeExactPathRoot() throws -> URL {
    let build = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".build")
    let parent = build.path == build.resolvingSymlinksInPath().path
      ? build : URL(fileURLWithPath: "/Users/Shared", isDirectory: true)
    let root = parent.appendingPathComponent("LykosFixture-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false,
                           attributes: [.posixPermissions: 0o700])
    return root
  }

  // Build an actual, script-free macOS package from the signed candidate.
  // Only the download transport is simulated. Never invoke the system installer.
  static func packageAcceptance(_ app: URL) async throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let payload = root.appendingPathComponent("PayloadRoot")
    let incoming = root.appendingPathComponent("Downloads")
    let pkg = root.appendingPathComponent("Fixture.pkg")
    let expanded = root.appendingPathComponent("Expanded")
    for folder in [payload, incoming] {
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    func run(_ tool: String, _ arguments: [String]) throws -> String {
      let result = command(tool, arguments)
      guard result.0 else {
        throw NSError(domain: "PackageAcceptance", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: tool + " " + result.1])
      }
      return result.1
    }
    let copied = payload.appendingPathComponent("Lykos.app")
    try fm.copyItem(at: app, to: copied)
    _ = try run("/usr/bin/pkgbuild", ["--root", payload.path, "--identifier", "local.burrow.fixture",
      "--version", "1", "--install-location", "/Applications", pkg.path])
    let hash = try run("/usr/bin/shasum", ["-a", "256", pkg.path]).prefix(64)
    let installer = Installer(["url": "https://example.invalid/Fixture.pkg", "sha256": String(hash)])!
    for corrupt in [true, false] {
      do {
        let staged = try await installer.download(name: "Lykos", to: incoming) { url in
          let tmp = root.appendingPathComponent(UUID().uuidString)
          try fm.copyItem(at: pkg, to: tmp)
          if corrupt {
            let file = try FileHandle(forWritingTo: tmp)
            try file.truncate(atOffset: 4096)
            try file.close()
          }
          return (tmp, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        precondition(!corrupt && staged.pathExtension == "pkg")
        _ = try run("/usr/sbin/pkgutil", ["--expand-full", staged.path, expanded.path])
        let restored = expanded.appendingPathComponent("Payload/Lykos.app")
        guard let bundle = Bundle(url: restored),
          let display = DeviceTool.bundledDisplay(in: bundle), display.displayBackend == .m1ddc,
          display.file.path == restored.appendingPathComponent("Contents/MacOS/m1ddc").resolvingSymlinksInPath().path
        else { throw DeviceFailure("Packaged display tool unavailable") }
        print("PASS — resolved the packaged display command after extraction")
        _ = try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", restored.path])
        _ = try run("/usr/bin/diff", ["-qr", copied.path, restored.path])
      } catch let error as CocoaError where corrupt && error.code == .fileReadCorruptFile {
        precondition(children(incoming).isEmpty)
      }
    }
    print("PASS — macOS package truncation rejection, verified retry and signed payload extraction")
  }


  @MainActor static func managedBatch(_ first: Item, plan: ManagedUpgrade, root: URL) async throws {
    let otherURL = root.appendingPathComponent("SecondFixture.app")
    try fm.copyItem(at: first.url, to: otherURL)
    defer { try? fm.removeItem(at: otherURL) }
    let second = Item(otherURL, "Applications")!
    let plans = [first.id: plan, second.id: plan]
    var started = [String](), outcomes = [Bool]()
    for success in [false, true] {
      started = []
      outcomes = []
      await ManagedBatch.run([first, second], plans: plans, started: { started.append($0.id) },
        finished: { _, ok, _ in outcomes.append(ok) }, perform: { _, _ in (success, "") })
      precondition(started == (success ? [first.id, second.id] : [first.id]))
      precondition(outcomes == (success ? [true, true] : [false]))
    }
    let interrupted = Task { @MainActor in
      var count = 0
      await ManagedBatch.run([first, second], plans: plans, started: { _ in count += 1 },
        finished: { _, ok, _ in precondition(ok) }, perform: { _, _ in
          withUnsafeCurrentTask { $0?.cancel() }
          return (true, "")
        })
      return count
    }
    let count = await interrupted.value
    precondition(count == 1)
    print("PASS — managed updates stop after a failed check or cancellation, then retry in order")
  }

  @MainActor static func interruptedOptimize() async throws {
    let token = UUID().uuidString
    let suite = "Lykos-Interrupted-" + token
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--interrupted-optimize", token]
    try child.run()
    await Task.detached { child.waitUntilExit() }.value
    precondition(child.terminationReason == .exit && child.terminationStatus == 71)
    let defaults = UserDefaults(suiteName: suite)!
    let state = MaintenanceState(defaults: defaults)
    precondition(state.interrupted && !state.running && state.selected.isEmpty)
    precondition(state.report == [Job.startup: "Completed", Job.windows: "Needs attention",
                                  Job.images: "Skipped"])
    precondition(!String(describing: defaults.persistentDomain(forName: suite)).contains("fixture-only output"))
    print("PASS — abrupt test process exit restores Optimize without commands, output or automatic replay")
  }

  static func run(_ root: URL) throws {
    try networkAndOptimize(root)
    do {
      let actions = HotAction.allCases
      precondition(Set(actions.map(\.preference)).count == actions.count)
      precondition(Set(actions.map(\.suggestion)).count == actions.count)
      precondition(ShortcutCommand.options(for: "Off") == [.change, .suggest])
      for action in actions {
        precondition(KeyChoice(action.suggestion)?.label == action.suggestion)
        precondition(ShortcutCommand.options(for: action.suggestion) == [.change, .remove, .suggest])
      }
      print("PASS — independent shortcut anchors, valid suggestions and removable assigned shortcuts")
    }
    do {
      let gb: Int64 = 1_000_000_000
      precondition(DiskText.usage(used: 426 * gb, capacity: 494 * gb) == "Used 426 / 494 GB")
      precondition(DiskText.usage(used: 850 * gb, capacity: 2000 * gb) == "Used 850 GB / 2 TB")
      precondition(DiskText.usage(used: 2000 * gb, capacity: 4000 * gb) == "Used 2 / 4 TB")
      precondition(DiskText.amount(4_980_000_000, partial: false) == "4.98 GB")
      precondition(DiskText.amount(4_980_000_000, partial: true) == "About 4.98 GB")
      precondition(DiskText.parentNote(nil, total: 55 * gb) == nil)
      precondition(DiskText.parentNote(55_910_000_000, total: 55_900_000_000) == nil)
      precondition(DiskText.parentNote(55 * gb, total: 56 * gb) == nil)
      precondition(DiskText.parentNote(58_800_000_000, total: 55 * gb) == "About 58.8 GB in total")
      precondition(DiskText.count(1) == "1 item" && DiskText.count(0) == "0 items")
      precondition(DiskText.count(1, smaller: true) == "1 smaller item")
      precondition(DiskText.count(23, smaller: true) == "23 smaller items")
      for delta: Int64 in [-gb, gb] {
        let change = DiskText.change(delta, since: Date())
        precondition(change.hasPrefix(delta > 0 ? "Up " : "Down ") && !change.contains("{date}"))
      }
      print("PASS — Analyze units, parent estimates, grouped counts and date substitutions")
    }
    do {
      let saved = root.appendingPathComponent("Saved Application State/example.savedState")
      try fm.createDirectory(at: saved, withIntermediateDirectories: true)
      var row = Item(saved, "Related data", reportedBytes: 0)!
      precondition(row.relatedKind == "Saved State" && row.relatedSummary.isEmpty)
      row.relatedCounts = RelatedCounts(files: 0, folders: 1)
      precondition(row.relatedSummary == "0 files · 1 folder")
      row.relatedCounts = RelatedCounts(files: 1, folders: 2)
      precondition(row.relatedSummary == "1 file · 2 folders")
      precondition(!row.recommendedForUninstall(exclusions: []))
      let categories = [
        "Cache", "Temporary Cache", "Electron Cache", "VS Code Cache", "Android Cache",
        "App Support", "System App Support", "Preferences", "System Preferences", "Container",
        "Group Container", "App Scripts", "HTTP Storage", "Cookies", "Saved State", "Logs",
        "User Data", "Vendor Data", "Launch Item", "User startup configuration",
        "Crash Report", "System Crash Report", "Sensitive data",
      ]
      for (language, _) in Language.choices.dropFirst() {
        let path = ".build/translations/" + language + ".lproj/Localizable.strings"
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let labels = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: String]
        for key in categories + ["1 file", "{value} files", "1 folder", "{value} folders",
          "Include {value}", "Copy Path", "Show in Finder", "Protected data. Reveal in Finder to review."] {
          precondition(labels[key]?.isEmpty == false, language + " missing " + key)
        }
      }
      print("PASS — translated Uninstall categories, file counts and saved state review")
    }
    for count in [0, 1, 5, 6, 7, 15, 48, 256] {
      let layout = InspectorMemberLayout(count: count)
      precondition(layout.initial.count == min(6, count))
      precondition(Array(layout.initial) + Array(layout.remaining) == Array(0..<count))
      precondition(layout.remaining.count == max(0, count - 6))
    }
    print("PASS — fixed inspector rows and expansion indices cover the complete process snapshot")
    do {
      let path = "/Applications/Example App.app/Contents/MacOS/Example App"
      let row = Proc(("999996 4096 0.3 " + path)[...])!
      let overview = ProcessOverview("999996 1 _fixture 00:14:23 " + path, row: row, children: 3)!
      let fields = Dictionary(uniqueKeysWithValues: overview.metadata)
      precondition(fields == ["Parent": "launchd 1", "Children": "3", "Started": "14m", "Executable": path])
      for language in Language.choices.dropFirst() {
        let table = URL(fileURLWithPath: ".build/translations/" + language.0 + ".lproj/Localizable.strings")
        let data = try Data(contentsOf: table)
        let labels = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: String]
        for key in Array(fields.keys) + ["Working Directory", "Threads", "Open Files", "Disk I/O",
          "1 more process", "{value} more processes", "{value} processes", "Part of {value}",
          "Show fewer processes", "Read {value}", "Write {value}"] {
          precondition(labels[key]?.isEmpty == false, key)
        }
      }
      print("PASS — protected process summary metadata and translated inspector labels")
    }
    do {
      var sample: [String: Any] = ["Type": "InternalBattery", "Is Present": true,
        "Max Capacity": 200, "Current Capacity": 124, "Power Source State": "Battery Power",
        "Time to Empty": 125, "Is Charging": false, "Voltage": 12500, "Current": -2000]
      let readings = InternalBattery.readings(sample)
      precondition(readings?["Battery level"] == "62%" && readings?["Battery time remaining"] == "2:05")
      precondition(readings?["Charging power"] == nil)
      sample["Power Source State"] = "AC Power"
      sample["Is Charging"] = true
      sample["Current"] = 2000
      sample["Max Capacity"] = 0
      precondition(InternalBattery.readings(sample) == ["Charging power": "25.0W"])
      sample["Current"] = -1
      sample["Time to Empty"] = -1
      sample["Power Source State"] = "Battery Power"
      precondition(InternalBattery.readings(sample)?.isEmpty == true)
      sample["Is Present"] = false
      precondition(InternalBattery.readings(sample) == nil)
      sample["Is Present"] = true
      sample["Type"] = "UPS"
      precondition(InternalBattery.readings(sample) == nil)
      print("PASS — internal battery charge, remaining time, unavailable values and UPS exclusion")
    }
    do {
      precondition(MonitorText.privacy(camera: true, mic: true) == "Camera and mic in use")
      precondition(MonitorText.privacy(camera: true, mic: nil) == "Camera in use")
      precondition(MonitorText.privacy(camera: false, mic: true) == "Mic in use")
      precondition(MonitorText.privacy(camera: false, mic: false) == "Not in use")
      precondition(MonitorText.privacy(camera: nil, mic: false) == "Unknown")
      precondition(MonitorText.awake(until: nil, now: 100) == "On")
      precondition(MonitorText.awake(until: 161, now: 100) == "2 min")
      precondition(MonitorText.awake(until: 161, now: 101) == "1 min")
      precondition(MonitorText.awake(until: 161, now: 162) == "0 min")
      print("PASS — compact monitor privacy combinations and Awake countdown boundaries")
    }
    do {
      var active = Set<InputSource>()
      let a = InputSource.microphone("example.a")
      let b = InputSource.microphone("example.b")
      func started(_ microphones: Set<InputSource>?, _ camera: Bool?, muted: Set<String> = []) -> Set<InputSource> {
        InputSource.started(active: &active, microphones: microphones, camera: camera, muted: muted)
      }
      precondition(started([a], false) == [a])
      precondition(started(nil, nil).isEmpty)
      precondition(started([a, b], true, muted: ["example.a"]) == [b, .camera])
      precondition(started([], false).isEmpty)
      precondition(started([a, .microphone(nil)], true, muted: ["example.a"]) == [.camera, .microphone(nil)])
      precondition(started([a], false).isEmpty)
      precondition(started([], false).isEmpty && started([a], false) == [a])
      print("PASS — per-app audio muting, concurrent activity, unknown devices and re-enabling")
    }
    do {
      let window = CGSize(width: 960, height: 660)
      let menu = CGSize(width: 316, height: 132)
      precondition(
        SettingsMenu.origin(
          anchor: CGRect(x: 300, y: 90, width: 125, height: 24), window: window, menu: menu)
          == CGPoint(x: 300, y: 118))
      precondition(
        SettingsMenu.origin(
          anchor: CGRect(x: 790, y: 590, width: 125, height: 24), window: window, menu: menu)
          == CGPoint(x: 636, y: 454))
      precondition(
        ScreenCover.choices(current: 2) == [1, 2, 5, 0]
          && ScreenCover.choices(current: 10).contains(10))
      precondition(Set(MenuCharacter.names.map(MenuCharacter.displayName)).count == 19)
      print("PASS — Settings menu bounds, character labels and legacy screen duration")
      for code in 16...23 {
        precondition(DisplayTools.handlesMedia(code, cleaning: true))
        precondition(!DisplayTools.handlesMedia(code, cleaning: false))
      }
      for code in [4, 5, 6, 10, 14, 25, 65535] {
        precondition(!DisplayTools.handlesMedia(code, cleaning: true))
      }
      precondition(
        HardwareStatus.Report(fans: 1, automatic: true, battery: false).control
          == "Automatic · Ready")
      precondition(
        HardwareStatus.Report(fans: 0, automatic: nil, battery: false).control == "No fan detected")
      precondition(
        HardwareStatus.Report(fans: 1, automatic: true, battery: false).charging
          == "No internal battery detected")
      precondition(
        HardwareStatus.Report(fans: 1, automatic: nil, battery: nil).charging
          == "Battery status unavailable")
      precondition(
        HardwareStatus.Report(fans: 0, automatic: nil, battery: true).charging
          == "Internal battery detected")
      print("PASS — Clean Screen media key scope and read-only hardware status")
    }
    precondition(SessionMode.up("awdl0: flags=8863<UP,BROADCAST,MULTICAST> mtu 1500") == true)
    precondition(SessionMode.up("awdl0: flags=8862<BROADCAST,MULTICAST> mtu 1500") == false)
    precondition(SessionMode.up("no interface") == nil)
    precondition(SessionMode.automatic("Number of fans: 1.0\n0: Fan #0\nMode: automatic\n") == true)
    precondition(SessionMode.automatic("Number of fans: 2.0\n0: Fan #0\nMode: automatic\n") == nil)
    let script = SessionMode.lowLag.script(UUID(), pid: getpid())
    precondition(command("/bin/sh", ["-n", "-c", script]).0)
    precondition(script.contains("trap restore EXIT") && script.contains("kill -0 ")
      && script.contains("end=$("))
    precondition(SessionMode.lowLag.supervisedOperation == nil)
    precondition(SessionMode.cool.supervisedOperation == .supervisedCool)
    precondition(SessionMode.maxFan.supervisedOperation == .supervisedMax)
    func target(_ input: String, floor: Int = 1700) throws -> String {
      FanCurve.target(input, maximum: 4500, floor: floor).map(String.init) ?? "invalid"
    }
    let cases = [
      ("[Tp01] 42\n[Tg0f] 45", 1700, "1800"), ("[Tp01] 42\n[Tg0f] 45", 2600, "2600"),
      ("[Tp01] 45\n[Tg0f] 60", 1700, "2880"), ("[Te05] 85\n[Tg0f] 50", 1700, "4500"),
      ("[Tp01] 60", 1700, "invalid"), ("[Tp01] 60\n[Tg0f] nan", 1700, "invalid"),
    ]
    for (input, floor, expected) in cases {
      let actual = try target(input, floor: floor)
      precondition(actual == expected, "Unexpected cooling target " + actual)
    }
    let db = root.appendingPathComponent("test.db")
    let sql = "/usr/bin/sqlite3"
    precondition(
      command(
        sql,
        [
          db.path,
          "CREATE TABLE t(id INTEGER PRIMARY KEY, message BLOB); INSERT INTO t VALUES(23,zeroblob(500000)); INSERT INTO t VALUES(45,'kept'); DELETE FROM t WHERE id=23;",
        ]
      ).0)
    let handle = try FileHandle(forReadingFrom: db)
    precondition(!Repairs.compact(db).0)
    try handle.close()
    let result = Repairs.compact(db)
    precondition(result.0 && result.1.contains("Compacted"), result.1)
    precondition(command(sql, [db.path, "SELECT id, message FROM t;"]).1 == "45|kept")
    do {
      let root = try makeExactPathRoot()
      defer { try? fm.removeItem(at: root) }
      try fm.createDirectory(at: root.appendingPathComponent("Library/LaunchAgents"),
                             withIntermediateDirectories: true)
      let file = root.appendingPathComponent("Library/LaunchAgents/org.example.test.plist")
      let program = root.appendingPathComponent("Applications/Gone.app/Contents/MacOS/Gone")
      let plist = ["Label": "org.example.test", "Program": program.path]
      try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(
        to: file)
      precondition(Repairs.missingTarget(file, root: root))
      precondition((try! Repairs.candidates(.services, root: root)).contains { $0.id == file.path })
      precondition(!(try! Repairs.candidates(.windows, root: root)).contains { $0.id == file.path })
      precondition(!(try! Repairs.candidates(.preferences, root: root)).contains { $0.id == file.path })
      print("PASS — scoped Optimize reviews isolate broken background services")
      try fm.createDirectory(
        at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: program)
      precondition(!Repairs.missingTarget(file, root: root))
      precondition((try! Repairs.candidates(.services, root: root)).isEmpty)
    }
    let folder = root.appendingPathComponent("Sim")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    precondition(!Scan.sharedCandidate(folder, root: root))
    let dyld = folder.appendingPathComponent("dyld")
    try fm.createDirectory(at: dyld, withIntermediateDirectories: true)
    let cache = dyld.appendingPathComponent("dyld_sim_shared_cache_arm64")
    try Data("cache".utf8).write(to: cache)
    precondition(!Scan.unusedSimulatorData(dyld))
    try fm.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -100 * 86400)], ofItemAtPath: cache.path)
    precondition(Scan.unusedSimulatorData(dyld))
    let openCache = try FileHandle(forReadingFrom: cache)
    precondition(!Scan.unusedSimulatorData(dyld))
    try openCache.close()
    let unknown = dyld.appendingPathComponent("notes.txt")
    try Data().write(to: unknown)
    try fm.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -100 * 86400)], ofItemAtPath: unknown.path)
    precondition(!Scan.unusedSimulatorData(dyld))
    print(
      "PASS — session scripts parsed without execution, state checks, busy DB refusal, SQLite compaction, broken services and simulator age"
    )
  }
}

extension SessionTests {
  static func networkAndOptimize(_ root: URL) throws {
    precondition(
      ScreenCover.duration(nil) == 2 && ScreenCover.duration(0) == nil
        && ScreenCover.duration(-1) == 2)
    precondition(ScreenCover.countdown(60.1) == "1:01" && ScreenCover.countdown(-1) == "0:00")
    precondition(
      Transfer.appBundle(
        "/Applications/Example.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")?.path
        == "/Applications/Example.app")
    precondition(Transfer.appBundle("/usr/bin/example") == nil)
    let counters = Transfer.counters(
      ",bytes_in,bytes_out,\nBrowser, Beta.23,1024,77,\nbad,1,1,\nApp.42,100,60,")
    precondition(counters.count == 2 && counters["Browser, Beta.23"]?.up == 77)
    let delta = Transfer(down: Double(counters["App.42"]!.down), up: Double(counters["App.42"]!.up)).since(Transfer(down: 20, up: 70), seconds: 2)
    precondition(delta.down == 40 && delta.up == 0)
    precondition(Transfer.rate(0) == "0 KB/s")
    precondition(Transfer.rate(0.1) == "<1 KB/s" && Transfer.rate(999) == "<1 KB/s")
    precondition(Transfer.rate(1000) == "1 KB/s" && Transfer.rate(2_500_000) == "2.5 MB/s")
    precondition(Transfer.rate(.nan) == "—")
    let owner = URL(fileURLWithPath: "/Applications/Editor.app")
    precondition(Transfer.owner(executable: "/opt/tool", responsible: owner) == owner)
    precondition(
      Transfer.owner(
        executable: "/Applications/Browser.app/Contents/MacOS/Browser", responsible: owner)?.path
        == "/Applications/Browser.app")
    precondition(
      Transfer.owner(executable: nil, responsible: URL(fileURLWithPath: "/tmp/random.app")) == nil)
    let extended = SpeedReadings.parse(
      "Downlink capacity: 1.23 Gbps (estimated)\nUplink capacity: 345 Kbps\nIdle Latency: 12.3 milliseconds\nResponsiveness: High (45 ms | 1333 RPM)"
    )
    precondition(
      extended == [
        "Download": "1.23 Gbps", "Upload": "345 Kbps", "Latency": "12.3 ms", "Under Load": "45 ms",
      ])
    precondition(SpeedReadings.parse("Test cancelled.").isEmpty)
    print("PASS — network owner attribution, sub-kilobyte display and speed result formats")
    var history = [TrafficBucket]()
    for time in [60.0, 3600, 3601, 86500] {
      TrafficBucket.merge(["Browser": delta], measured: delta, at: time, into: &history)
    }
    precondition(history.count == 3)
    let hour = TrafficBucket.summary(history, range: 1, now: 86510)
    let day = TrafficBucket.summary(history, range: 2, now: 86510)
    precondition(hour.0["Browser"]?.down == 40 && day.0["Browser"]?.down == 120)
    precondition(day.accounting.measured?.down == 120)
    precondition(day.accounting.missingAppSamples == true && hour.accounting.missingAppSamples != true)
    var missed = [TrafficBucket]()
    TrafficBucket.merge([:], measured: delta, missingApps: true, at: 60, into: &missed)
    TrafficBucket.merge(["Browser": delta], measured: delta, at: 61, into: &missed)
    let incomplete = TrafficBucket.summary(missed, range: 1, now: 62)
    precondition(incomplete.accounting.missingAppSamples == true && incomplete.accounting.measured == delta + delta)
    print("PASS — missing process samples and gaps preserve measured interface totals")
    TrafficBucket.merge([:], at: 3_000_000, into: &history)
    precondition(history.count == 1)
    let metrics = SpeedReadings.parse(
      "Downlink capacity: 90.2 Mbps\nUplink capacity: 70 Mbps\nIdle Latency: 22.5 milliseconds | 22.5 ms\nResponsiveness: High (12.1 ms | 4960 RPM)"
    )
    precondition(
      metrics["Download"] == "90.2 Mbps" && metrics["Upload"] == "70 Mbps"
        && metrics["Under Load"] == "12.1 ms" && metrics["Latency"] == "22.5 ms")
    precondition(SessionMode.cool.shouldRestore(cpu: 40, gpu: 35, early: true))
    precondition(!SessionMode.cool.shouldRestore(cpu: 40, gpu: 35, early: false))
    precondition(SessionMode.maxFan.shouldRestore(cpu: 0, gpu: 55, early: false))
    precondition(
      Job.repairs.count == 4
        && Job.repairs.allSatisfy { $0.args.prefix(2) == ["-u", NSUserName()] })
    let file = root.appendingPathComponent("Library/Preferences/org.example.fixture.plist")
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("<plist><broken>".utf8).write(to: file)
    precondition(!Repairs.malformed(file, root: root))
    let later = Date(timeIntervalSinceNow: 90000)
    precondition(Repairs.malformed(file, root: root, now: later))
    try PropertyListSerialization.data(fromPropertyList: ["ok": true], format: .binary, options: 0)
      .write(to: file)
    precondition(!Repairs.malformed(file, root: root, now: later))
    func images(_ writable: Bool, node: String = "/dev/disk4s2", mount: String = "/Volumes/Test")
      throws -> [DiskImage]
    {
      let image: [String: Any] = [
        "image-path": "/tmp/test.dmg", "writeable": writable,
        "system-entities": [["dev-entry": node, "mount-point": mount]],
      ]
      return try DiskImage.parse(
        try PropertyListSerialization.data(
          fromPropertyList: ["images": [image]], format: .xml, options: 0))
    }
    func allowed(_ mount: String, _ protected: [String] = []) -> Bool {
      MonitorVolume.allowed(URL(fileURLWithPath: mount), protected: protected)
    }
    precondition(allowed("/Volumes/Test"))
    precondition(!allowed("/") && !allowed("/Volumes") && !allowed("/Volumes/Test/Sub"))
    precondition(!allowed("/Volumes/Test", ["/Volumes/Test/Library"]))
    precondition(!allowed("/Volumes/Test", ["/Volumes/Test/Lykos.app"]))
    precondition(allowed("/Volumes/Test2", ["/Volumes/Test"]))
    let safe = try images(false)
    let target = MonitorVolume(mount: "/Volumes/Test", device: 2, uuid: "A", image: safe.first)
    let changed = MonitorVolume(mount: "/Volumes/Test", device: 3, uuid: "A", image: safe.first)
    let replaced = MonitorVolume(mount: "/Volumes/Test", device: 2, uuid: "B", image: safe.first)
    precondition(target.name == "Test" && ![changed, replaced].contains(target))
    print("PASS — monitor eject excludes protected paths and rejects changed volume identities")
    let unsafe = try images(true)
    let other = try images(false, node: "bad")
    let system = try images(false, mount: "/")
    precondition(safe.count == 1 && unsafe.isEmpty && other.isEmpty && system.isEmpty)
    precondition(!safe[0].eligibleForReview(bundlePath: "/Volumes/Test/Lykos.app"))
    print(
      "PASS — network counters, time windows, speed parsing, restart scope, fan cutoff, malformed preferences and DMG filtering"
    )
  }
}

extension SessionTests {
  @MainActor static func remnantAlerts(_ base: URL) async throws {
    let suite = "RemnantTest-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let alerts = RemnantAlerts(defaults: defaults)
    alerts.startIfEnabled()
    precondition(!alerts.enabled && alerts.muted.isEmpty)
    let id = "org.TestFixture.Editor"
    alerts.mute(id)
    precondition(RemnantAlerts(defaults: defaults).muted == [id.lowercased()])
    alerts.unmute(id)
    precondition(RemnantAlerts(defaults: defaults).muted.isEmpty)
    print("PASS — leftover monitoring defaults off, per-app mute persists and re-enables")

    let root = base.appendingPathComponent(suite)
    func directory(_ name: String) throws -> URL {
      let url = root.appendingPathComponent(name)
      try fm.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }
    let applications = try directory("Applications")
    let trash = try directory(".Trash")
    let source = try directory("Applications/Fixture.app")
    let info = try directory("Applications/Fixture.app/Contents").appendingPathComponent("Info.plist")
    let bytes = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id],
                                                   format: .xml, options: 0)
    try bytes.write(to: info)
    let app = RemnantApp(source)!
    for bad in ["com.apple.Test", "org.apple.Test", "com.group.Test", "org.test../x",
                "org.test..editor", "org.test.x\n", "../../escape", "org.test.x/child"] {
      precondition(!Catalog.leftoverIdentifier(bad))
    }
    let moved = trash.appendingPathComponent("Fixture 2.app")
    let flags = UInt32(kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemIsDir)
    precondition(RemnantEvent.destination(moved.path, flags: flags, trash: trash)?.path == moved.path)
    precondition(RemnantEvent.destination(moved.path, flags: 0, trash: trash) == nil)
    precondition(RemnantEvent.destination(moved.path, flags: flags | UInt32(kFSEventStreamEventFlagItemIsSymlink), trash: trash) == nil)
    for bad in [source.path, trash.path + "/note.txt", trash.path + "/Other/Fixture.app",
                trash.path + "Elsewhere/Example.app"] {
      precondition(RemnantEvent.destination(bad, flags: flags, trash: trash) == nil)
    }
    if ProcessInfo.processInfo.environment["LYKOS_TEST_REMNANT_EVENTS"] == "1" {
      var received = [String]()
      guard let stream = RemnantStream(roots: [trash.path, applications.path], trash: trash, handler: {
        if let url = $0 { received.append(url.path) }
      }) else { throw CocoaError(.fileReadUnknown) }
      defer { stream.stop() }
      try await Task.sleep(nanoseconds: 450_000_000)
      // The production stream ignores the current process. Rename an empty test
      // bundle from a child process, entirely inside the isolated fixture.
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/mv")
      process.arguments = [source.path, moved.path]
      try process.run()
      process.waitUntilExit()
      precondition(process.terminationStatus == 0)
      for _ in 0..<60 where received.isEmpty { try await Task.sleep(nanoseconds: 100_000_000) }
      precondition(Set(received) == [moved.path], "Synthetic app rename was not delivered")
      print("PASS — user-level FSEvents delivered a synthetic bundle rename in an isolated directory")
    } else {
      try fm.moveItem(at: source, to: moved)
    }
    let review = RemnantReview(app: app, moved: moved, root: root)
    func allowed(_ installed: Set<String> = [], registered: Bool = false,
                 excluded: [String] = [], muted: Set<String> = []) -> [URL] {
      review.candidates(installed: installed, registered: registered, excluded: excluded, muted: muted)
    }
    let support = try directory("Library/Application Support/" + id)
    let nested = try directory("Library/Application Support/" + id + "/nested").appendingPathComponent("test")
    let prefs = try directory("Library/Preferences").appendingPathComponent(id + ".plist")
    let sibling = try directory("Library/Application Support/" + id + ".helper")
    try Data("abc".utf8).write(to: nested)
    try Data("abc".utf8).write(to: prefs)
    precondition(allowed().isEmpty)
    let old = Date(timeIntervalSinceNow: -40 * 86400)
    for url in [support, prefs, sibling, nested] {
      try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
    }
    precondition(allowed().map(\.path) == [support.path, prefs.path])
    precondition(allowed([id.lowercased()]).isEmpty && allowed(["org.TestFixture.Reader"]).isEmpty)
    precondition(allowed(registered: true).isEmpty && allowed(muted: [id.lowercased()]).isEmpty)
    precondition(allowed(excluded: [nested.path]).map(\.path) == [prefs.path])
    precondition(allowed(excluded: [source.path]).isEmpty && allowed(excluded: [moved.path]).isEmpty)
    precondition(allowed(excluded: [root.appendingPathComponent("Library").path]).isEmpty)
    print("PASS — exact old remnants only, duplicate, vendor, registration, mute and descendant exclusions")
    do {
      let secondID = "io.OtherFixture.Reader"
      let otherSource = try directory("Applications/Reader.app")
      let otherInfo = try directory("Applications/Reader.app/Contents").appendingPathComponent("Info.plist")
      try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": secondID],
        format: .xml, options: 0).write(to: otherInfo)
      let otherApp = RemnantApp(otherSource)!
      let otherMoved = trash.appendingPathComponent("Reader.app")
      try fm.moveItem(at: otherSource, to: otherMoved)
      let other = RemnantReview(app: otherApp, moved: otherMoved, root: root)
      let otherPrefs = prefs.deletingLastPathComponent().appendingPathComponent(secondID + ".plist")
      try Data("other".utf8).write(to: otherPrefs)
      try fm.setAttributes([.modificationDate: old], ofItemAtPath: otherPrefs.path)
      func grouped(_ ignored: Set<String> = []) -> RemnantBatch {
        RemnantBatch([review, other, review], installed: [], excluded: [], muted: ignored,
                     registered: { _ in false })
      }
      var batch = grouped()
      precondition(batch.groups.map(\.id) == [id.lowercased(), secondID.lowercased()])
      precondition(batch.title == localized("Leftovers from {value} apps", "2"))
      precondition(batch.groups.map { $0.items.count } == [2, 1] && batch.selected.isEmpty)
      batch.prepare()
      precondition(batch.confirmation.isEmpty)
      batch.selected = [prefs.path, otherPrefs.path, sibling.path]
      batch.prepare()
      precondition(batch.confirmation.map(\.id) == [prefs.path, otherPrefs.path])
      precondition(batch.confirmation.map { $0.review.app.id } == [id, secondID])
      let firstChoice = batch.confirmation[0]
      let otherChoice = batch.confirmation[1]
      batch.cancel()
      precondition(batch.confirmation.isEmpty && fm.fileExists(atPath: otherPrefs.path))
      batch.prepare()
      batch.remove(id)
      precondition(batch.title == localized("Leftovers from {value}", "Reader"))
      precondition(batch.selected == [otherPrefs.path] && batch.confirmation.isEmpty)
      batch.prepare()
      precondition(batch.confirmation.map(\.id) == [otherPrefs.path])
      precondition(grouped([secondID.lowercased()]).groups.map(\.id) == [id.lowercased()])
      batch.remove(secondID)
      precondition(batch.groups.isEmpty && batch.confirmation.isEmpty && batch.selected.isEmpty)
      print("PASS — grouped leftover selection, duplicate callbacks, cancellation and isolated per-app mute")
      let otherAllowed = other.candidates(installed: [], registered: false, excluded: [], muted: [])
      precondition((try? review.validated(otherChoice.row, allowed: allowed())) == nil)
      precondition((try? other.validated(firstChoice.row, allowed: otherAllowed)) == nil)
      try fm.moveItem(at: otherMoved, to: otherSource)
      let restored = other.candidates(installed: [], registered: false, excluded: [], muted: [])
      precondition(restored.isEmpty && (try? other.validated(otherChoice.row, allowed: restored)) == nil)
      try review.validated(firstChoice.row, allowed: allowed())
      precondition(grouped().groups.map(\.id) == [id.lowercased()])
      print("PASS — one restored app invalidates its own paths and each app rejects the other's selection")
    }
    let row = RemnantItem(support)!
    precondition(row.unchanged)
    try review.validated(row, allowed: allowed())
    precondition((try? review.validated(row, allowed: allowed(excluded: [nested.path]))) == nil)
    let writer = try FileHandle(forWritingTo: nested)
    try writer.write(contentsOf: Data("xyz".utf8))
    try writer.close()
    try fm.setAttributes([.modificationDate: old], ofItemAtPath: nested.path)
    precondition(Stamp(support) == row.item.stamp && Item(support, row.item.group)?.bytes == row.item.bytes)
    precondition(!row.unchanged && (try? review.validated(row, allowed: allowed())) == nil)
    try fm.createSymbolicLink(at: support.appendingPathComponent("link"), withDestinationURL: prefs)
    precondition(RemnantItem(support) == nil)
    print("PASS — same-size nested edit with restored timestamp and linked descendants block review")
    try fm.moveItem(at: moved, to: source)
    precondition(allowed().isEmpty)
    try fm.moveItem(at: source, to: moved)
    _ = try directory("Applications/Fixture.app")
    precondition(allowed().isEmpty)
    try fm.moveItem(at: source, to: applications.appendingPathComponent("Replacement.app"))
    precondition(app.matches(moved, root: root, excluded: []))
    try bytes.write(to: moved.appendingPathComponent("Contents/Info.plist"), options: .atomic)
    precondition(allowed().isEmpty)
    print("PASS — restored, reinstalled and replaced app identities invalidate pending reviews")
  }
}

extension SessionTests {
  @MainActor static func paidTools(_ root: URL) async throws {
    let location = root.appendingPathComponent("Traffic")
    let archive = TrafficArchive(directory: location)
    let now = Date().timeIntervalSince1970
    let live = TrafficModel(archive: archive)
    live.record(["Example": Transfer(down: 300, up: 100)], measured: Transfer(down: 355, up: 105), at: now)
    live.close()
    precondition(!fm.fileExists(atPath: archive.file.path))
    live.setSaving(true)
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--read-traffic-fixture", location.path]
    try child.run()
    await Task.detached { child.waitUntilExit() }.value
    precondition(child.terminationStatus == 0)
    let reopened = TrafficModel(archive: archive)
    let old = Traffic(received: 4_294_967_296, sent: 900, interfaces: 2)
    let next = Traffic(received: 4_294_967_696, sent: 940, interfaces: 2)
    reopened.updateInterface(old, elapsed: 0)
    precondition(reopened.headerRate == nil)
    reopened.updateInterface(next, elapsed: 2)
    precondition(reopened.headerRate == Transfer(down: 200, up: 20))
    let changed = Traffic(received: next.received, sent: next.sent, interfaces: 4)
    precondition(Transfer.physical(from: next, to: changed, elapsed: 2) == nil)
    precondition(Transfer.physical(from: next, to: old, elapsed: 2) == nil)
    precondition(Transfer.physical(from: next, to: next, elapsed: 2) == Transfer())
    print("PASS — traffic archive reload in independent process and 64-bit interface resets")
    precondition(reopened.savesHistory && !reopened.retain && reopened.rows.isEmpty)
    for range in 1...4 {
      reopened.range = range
      precondition(reopened.accounting.measured == Transfer(down: 355, up: 105) && reopened.rows.first?.1 == Transfer(down: 300, up: 100))
      precondition(reopened.headerRate == Transfer(down: 200, up: 20) && reopened.points.count == 1)
    }
    reopened.sleeping()
    precondition(reopened.headerRate == nil && reopened.points.isEmpty && reopened.accounting.measured?.down == 355)
    reopened.clear()
    let cleared = TrafficModel(archive: archive)
    cleared.range = 1
    precondition(cleared.savesHistory && cleared.rows.isEmpty)
    cleared.record(["Old": Transfer(up: 40)], at: now - 32 * 86400)
    cleared.flushHistory()
    let expired = TrafficModel(archive: archive)
    expired.range = 4
    precondition(expired.rows.isEmpty && (try? archive.load(now: now)?.isEmpty) == true)
    expired.setSaving(false)
    precondition(!fm.fileExists(atPath: archive.file.path))
    print("PASS — opt-in traffic archive, fresh model across ranges, pruning, reset and disable")
    let junk = Data("unreadable".utf8)
    try junk.write(to: archive.file)
    let damaged = TrafficModel(archive: archive)
    damaged.close()
    precondition(!damaged.savesHistory && !damaged.storageError.isEmpty)
    precondition((try? Data(contentsOf: archive.file)) == junk)
    damaged.clear()
    precondition(damaged.storageError.isEmpty && !fm.fileExists(atPath: archive.file.path))
    try fm.createSymbolicLink(at: archive.file, withDestinationURL: root)
    damaged.setSaving(true)
    precondition(!damaged.savesHistory && !damaged.storageError.isEmpty)
    try fm.removeItem(at: archive.file)
    damaged.setSaving(true)
    precondition(damaged.savesHistory && damaged.storageError.isEmpty)
    print("PASS — damaged and redirected traffic archives fail closed and recover after explicit reset")
    let output = #"{"dl_throughput":52000000,"ul_throughput":8000000,"base_rtt":7,"dl_responsiveness":2000,"ul_responsiveness":1000}"#
    let result = SpeedReadings.parse(output)
    precondition(result["Download"] == "52.00 Mbps" && result["Upload"] == "8.00 Mbps")
    precondition(result["Latency"] == "7.0 ms" && result["Under Load"] == "60.0 ms")
    precondition(SpeedReadings.parse(#"{"dl_throughput":12,"error_code":1}"#).isEmpty)
    precondition(SpeedReadings.parse(#"{"dl_throughput":true,"ul_throughput":-3}"#).isEmpty)
    precondition(SpeedReadings.parse(#"{"responsiveness":0,"base_rtt":0}"#) == ["Latency":"0.0 ms"])
    precondition(SpeedCheck.arguments == ["-c","-s","-M","30"])
    print("PASS — sequential networkQuality JSON throughput, latency, RPM, error and zero handling")
    let timeout = SpeedCheck(timeLimit: .milliseconds(80)) {
      let child = Process()
      child.executableURL = URL(fileURLWithPath: "/bin/sleep")
      child.arguments = ["3"]
      return child
    }
    timeout.start()
    for _ in 0..<100 where timeout.running { try await Task.sleep(for: .milliseconds(20)) }
    precondition(!timeout.running && !timeout.successful && timeout.measuringPID == nil)
    precondition(timeout.output == localized("Speed test timed out. Try again."))
    print("PASS — stalled speed measurement exits the running state")
    let ready = root.appendingPathComponent("term-ignored")
    let stubborn = Process()
    stubborn.executableURL = URL(fileURLWithPath: "/bin/sh")
    stubborn.arguments = ["-c", "trap '' TERM; : > \"$1\"; exec /bin/sleep 8", "fixture", ready.path]
    let replacement = Process()
    replacement.executableURL = URL(fileURLWithPath: "/bin/sleep")
    replacement.arguments = ["6"]
    var retry = false
    let guarded = SpeedCheck { retry ? replacement : stubborn }
    guarded.start()
    for _ in 0..<100 where !fm.fileExists(atPath: ready.path) {
      try await Task.sleep(for: .milliseconds(20))
    }
    precondition(fm.fileExists(atPath: ready.path))
    let cancelledAt = ContinuousClock.now
    guarded.cancel()
    precondition(guarded.awaitingExit)
    retry = true
    guarded.start()
    try await Task.sleep(for: .milliseconds(300))
    precondition(stubborn.isRunning)
    for _ in 0..<150 where stubborn.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    precondition(!stubborn.isRunning && stubborn.terminationReason == .uncaughtSignal
      && stubborn.terminationStatus == SIGKILL && cancelledAt.duration(to: .now) >= .milliseconds(1450))
    precondition(guarded.running && replacement.isRunning && guarded.measuringPID == replacement.processIdentifier)
    guarded.cancel()
    for _ in 0..<100 where replacement.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    for _ in 0..<100 where guarded.awaitingExit { try await Task.sleep(for: .milliseconds(20)) }
    precondition(!replacement.isRunning && !guarded.awaitingExit)
    print("PASS — speed cleanup kills only the TERM-resistant child after 1.5 seconds")
    var launches = 0
    let speed = SpeedCheck {
      launches += 1
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/printf")
      p.arguments = ["%s", output]
      switch launches {
      case 1: p.executableURL = root.appendingPathComponent("missing-speed-command")
      case 2: p.arguments = ["%s", "Uplink capacity: unavailable\nDownlink capacity: -1 Mbps"]
      case 3: p.executableURL = URL(fileURLWithPath: "/usr/bin/false")
      case 4: p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["2"]
      default: break
      }
      return p
    }
    func finish() async throws {
      for _ in 0..<150 where speed.running { try await Task.sleep(for: .milliseconds(20)) }
      precondition(!speed.running)
    }
    speed.start()
    precondition(!speed.running && !speed.successful && !speed.output.isEmpty)
    for _ in 0..<2 {
      speed.start()
      try await finish()
      precondition(!speed.successful && speed.finished != nil)
    }
    speed.start()
    speed.start()
    precondition(speed.running && launches == 4)
    speed.cancel()
    precondition(!speed.running && !speed.successful && speed.started == nil && speed.finished == nil)
    speed.start()
    try await finish()
    precondition(speed.successful && speed.output == output && launches == 5)
    print("PASS — Speed Test missing command, invalid measurements, failure, cancellation and retry with local children")
    let current = OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0)
    let prior = OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0)
    for battery in [false, nil] as [Bool?] {
      precondition(BatteryCapability.detect(installed: battery, appleSilicon: true, version: current).settings == nil)
    }
    precondition(BatteryCapability.detect(installed: true, appleSilicon: false, version: current) == .optimizedCharging)
    precondition(BatteryCapability.detect(installed: true, appleSilicon: true, version: prior) == .optimizedCharging)
    let supported = BatteryCapability.detect(installed: true, appleSilicon: true, version: current)
    precondition(supported == .systemLimit && supported.settings?.scheme == "x-apple.systempreferences")
    precondition(SessionMode.automatic("Number of fans: 1.0\n0: Fan #0\nMode: automatic\nMode: forced") == nil)
    print("PASS — native battery settings eligibility, absent battery, old OS, Intel and conflicting fan state")
  }
}

extension SessionTests {
  @MainActor static func verifiedControls(_ root: URL) async throws {
    let suite = "Lykos-Sessions-" + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    var verified: Bool? = true
    var calls = 0
    func finish(_ session: ControlSession) async throws {
      for _ in 0..<150 where session.mode != nil { try await Task.sleep(for: .milliseconds(10)) }
      precondition(session.mode == nil)
    }
    try HardwareStartupTests.supervision()
    var connected = false
    let sleepCenter = NotificationCenter()
    let sleeping = ControlSession(wireless: false, defaults: prefs, inspect: { _ in !connected },
      execute: { _ in fatalError("fan shell bypass") },
      sleepCenter: sleepCenter, connect: { FanChannel(send: { op in
        precondition(op == .supervisedCool)
        connected = true
        return .boosted
      }, close: { connected = false }) })
    sleeping.begin(.cool)
    for _ in 0..<100 where !connected { try await Task.sleep(for: .milliseconds(10)) }
    precondition(connected)
    sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
    precondition(!connected)
    try await finish(sleeping)
    precondition(!sleeping.requiresCheckAtQuit)
    print("PASS — supervised Cool closes its channel on willSleep and verifies automatic")
    let fan = ControlSession(wireless: false, defaults: prefs,
      inspect: { _ in verified }, execute: { _ in fatalError("fan shell bypass") },
      connect: { FanChannel(send: { _ in calls += 1; return .denied }, close: {}) })
    fan.begin(.lowLag)
    precondition(fan.mode == nil)
    verified = nil
    fan.begin(.maxFan)
    try await finish(fan)
    precondition(!fan.error.isEmpty && calls == 0 && !fan.requiresCheckAtQuit)
    verified = true
    fan.begin(.cool)
    fan.stop()
    try await finish(fan)
    precondition(calls == 0 && !fan.requiresCheckAtQuit)
    fan.begin(.cool)
    fan.begin(.maxFan)
    try await finish(fan)
    precondition(!fan.requiresCheckAtQuit && calls == 1 && !fan.error.isEmpty)
    print("PASS — fan refusal, cancellation before authorization, no overlapping calls and confirmed denial")
    for wireless in [false, true] {
      verified = true
      let session = ControlSession(wireless: wireless, defaults: prefs,
        inspect: { _ in verified }, execute: { _ in verified = false; return (false, "unconfirmed") },
        connect: { FanChannel(send: { _ in verified = false; return .unconfirmed }, close: {}) },
        network: { (true, "fixture") })
      session.begin(wireless ? .lowLag : .maxFan)
      try await finish(session)
      precondition(session.requiresCheckAtQuit && !session.error.isEmpty)
      session.error = ""
      session.begin(wireless ? .lowLag : .cool)
      precondition(session.mode == nil && session.requiresCheckAtQuit)
      let restored = ControlSession(wireless: wireless, defaults: prefs,
        inspect: { _ in verified }, execute: { _ in fatalError("unexpected authorization") })
      precondition(restored.requiresCheckAtQuit)
      await restored.verifyRestoration()
      precondition(restored.requiresCheckAtQuit)
      verified = true
      await restored.verifyRestoration()
      precondition(!restored.requiresCheckAtQuit && restored.error.isEmpty)
    }
    let offline = ControlSession(wireless: true, defaults: prefs,
      inspect: { _ in fatalError() }, execute: { _ in fatalError() }, network: { (false, nil) })
    offline.begin(.lowLag)
    precondition(offline.mode == nil && !offline.error.isEmpty)
    print("PASS — Wi-Fi and fan restoration warning survives dismissal and relaunch until a verified recovery")
    precondition(DisplayTools.blankTargets([1], only: 1).isEmpty)
    precondition(DisplayTools.blankTargets([1, 2], only: nil) == [2])
    precondition(DisplayTools.blankTargets([nil, 2], only: 2) == [2])
    precondition(DisplayTools.blankTargets([nil, 2], only: 3).isEmpty)
    precondition(!DisplayTools.permissionIssue(cleaning: true, media: false, trusted: false).isEmpty)
    precondition(DisplayTools.permissionIssue(cleaning: false, media: false, trusted: false).isEmpty)
    print("PASS — display selection always preserves a visible screen and reports Accessibility denial")
    let base = root.appendingPathComponent("StartupConfirmation")
    let agents = base.appendingPathComponent("Library/LaunchAgents")
    try fm.createDirectory(at: agents, withIntermediateDirectories: true)
    let label = "org.example." + UUID().uuidString
    let file = agents.appendingPathComponent(label + ".plist")
    let data = try PropertyListSerialization.data(fromPropertyList:
      ["Label": label, "Program": "/bin/echo"], format: .xml, options: 0)
    try data.write(to: file)
    var row = Item(file, "User background service")!
    row.service = ServiceInfo.inspect(file, system: false, overrides: [:], root: base)
    row.allowed = true
    precondition(row.startupEditable)
    var state = [String: Bool]()
    var commands = 0
    func apply(_ approve: Bool, _ reflect: Bool) -> String? {
      LaunchAgent.apply(row, root: base, readOverrides: { _ in state }) { system, id, enabled in
        precondition(!system && id == label)
        commands += 1
        if approve && reflect { state[id] = !enabled }
        return (approve, "")
      }
    }
    precondition(apply(false, false) != nil && apply(true, false) != nil)
    precondition(apply(true, true) == nil && state[label] == true)
    precondition(apply(true, true) != nil && commands == 3)
    row.allowed = false
    precondition(apply(true, true) == nil && state[label] == false)
    row.allowed = true
    try data.write(to: file, options: .atomic)
    precondition(apply(true, true) != nil && commands == 4)
    print("PASS — Startup refusal, missing readback, disable and enable, stale override and replaced plist")
  }
}

extension SessionTests {
  @MainActor static func reviewedMoves(_ root: URL) async throws {
    let suite = "Lykos-Transfer-" + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let destination = root.appendingPathComponent("FixtureDestination")
    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    func transfer(_ url: URL) throws {
      precondition(url.deletingLastPathComponent().path == root.path)
      try fm.moveItem(at: url, to: destination.appendingPathComponent(url.lastPathComponent))
    }
    let app = root.appendingPathComponent("Synthetic39.app")
    let support = root.appendingPathComponent("Synthetic39-Support")
    try fm.createDirectory(at: app, withIntermediateDirectories: true)
    try Data("fixture".utf8).write(to: support)
    let main = Item(app, "Applications")!
    let child = Item(support, "Related data")!
    let store = Store(defaults: prefs)
    store.rows = [main, child]
    store.related[main.id] = [child]
    store.selection = [main.id, child.id]
    store.fixtureMove = { path in
      precondition(path.path == main.id)
      throw CocoaError(.fileWriteNoPermission)
    }
    await store.remove(quit: false)
    precondition(store.rows.count == 2 && store.selection.isEmpty && fm.fileExists(atPath: support.path))
    precondition(prefs.integer(forKey: "trashCount") == 0 && store.message.contains("0 of 2"))
    store.selection = [main.id, child.id]
    store.fixtureMove = transfer
    await store.remove(quit: false)
    precondition(store.rows.isEmpty && store.message.contains("2 of 2"))
    precondition(prefs.integer(forKey: "uninstalledCount") == 1 && prefs.integer(forKey: "trashCount") == 2)
    print("PASS — denied fixture uninstall keeps support data, retry moves app first and counts verified results")
    for kind in [ScanSummary.Kind.clean, .ai] {
      let url = root.appendingPathComponent("Fixture-" + kind.rawValue)
      try Data(repeating: 42, count: 4096).write(to: url)
      let row = Item(url, kind == .clean ? "Application caches" : "AI caches")!
      let review = Store(summaryKind: kind, defaults: prefs)
      review.rows = [row]
      review.selection = [row.id]
      review.fixtureMove = transfer
      try Data(repeating: 41, count: 4096).write(to: url, options: .atomic)
      await review.remove(quit: false)
      precondition(review.rows.count == 1 && review.message.contains("0 of 1"))
      review.rows = [Item(url, row.group)!]
      review.selection = [row.id]
      await review.remove(quit: false)
      precondition(review.rows.isEmpty && review.message.contains("1 of 1"))
    }
    precondition(prefs.integer(forKey: "trashCount") == 4)
    let batch = Store(summaryKind: .clean, defaults: prefs)
    let files = try (0..<3).map { i -> Item in
      let file = root.appendingPathComponent("stop-\(i)")
      try Data(repeating: 9, count: 4096).write(to: file)
      return Item(file, "Application caches")!
    }
    batch.rows = files
    batch.selection = Set(files.map(\.id))
    let confirmed = batch.chosen.map(Store.ReviewedTarget.init)
    batch.fixtureMove = { _ in preconditionFailure("changed confirmation moved an item") }
    batch.selection.remove(files[1].id)
    await batch.remove(quit: false, reviewed: confirmed)
    precondition(batch.rows.count == 3 && !batch.removing)
    batch.selection.insert(files[1].id)
    batch.fixtureMove = { [weak batch] path in
      precondition(batch?.cleaningPath == (path.path as NSString).abbreviatingWithTildeInPath)
      try transfer(path)
      precondition(ActiveOperations.isBusy)
      batch?.stopAfterCurrentRemoval()
    }
    await batch.remove(quit: false, reviewed: confirmed)
    precondition(!ActiveOperations.isBusy)
    precondition(batch.cleaningPath == nil)
    precondition(batch.removalProgress == 1 && batch.removalTotal == 3 && !batch.stoppingRemoval)
    precondition(batch.rows.map(\.id) == files.dropFirst().map(\.id) && batch.selection.isEmpty)
    precondition(files.dropFirst().allSatisfy { Stamp($0.url) == $0.stamp })
    precondition(batch.message.contains(localized("Stopped")) && prefs.integer(forKey: "trashCount") == 5)
    batch.fixtureMove = transfer
    batch.selection = Set(batch.rows.map(\.id))
    await batch.remove(quit: false)
    precondition(batch.rows.isEmpty && batch.removalProgress == 2 && prefs.integer(forKey: "trashCount") == 7)
    print("PASS — stale confirmation refused, stop preserves remaining files, explicit re-review completes")
    print("PASS — Clean and AI reviewed fixture moves reject replaced files, recover on fresh review")
    let bundle = root.appendingPathComponent("Replacement.app")
    let info = bundle.appendingPathComponent("Contents/Info.plist")
    try fm.createDirectory(at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: info)
    let stale = Item(bundle, "Applications")!
    try Data("updated".utf8).write(to: info, options: .atomic)
    precondition(Stamp(bundle) == stale.stamp && (try? stale.validateMove()) == nil)
    let owner = Item(bundle, "Applications")!
    let relatedURL = root.appendingPathComponent("Replacement-Support")
    try Data("keep".utf8).write(to: relatedURL)
    let related = Item(relatedURL, "Related data")!
    let replacement = Store(defaults: prefs)
    replacement.rows = [owner, related]
    replacement.related[owner.id] = [related]
    replacement.selection = [owner.id, related.id]
    replacement.fixtureMove = { url in
      precondition(url.path == owner.id)
      try transfer(url)
      try fm.createDirectory(at: url, withIntermediateDirectories: false)
    }
    await replacement.remove(quit: false)
    precondition(Stamp(relatedURL) == related.stamp && replacement.rows.map(\.id) == [related.id])
    print("PASS — changed app metadata invalidates review and a reinstalled owner keeps support data")
  }
}

extension SessionTests {
  static func installerTransfer(_ package: Installer, root: URL) async throws {
    let folder = root.appendingPathComponent("DownloadFixture")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    func response(_ bytes: String, code: Int) throws -> (URL, URLResponse) {
      let temp = root.appendingPathComponent(UUID().uuidString)
      try Data(bytes.utf8).write(to: temp)
      return (temp, HTTPURLResponse(url: package.url, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }
    do {
      _ = try await package.download(name: "../bad", to: folder) { _ in fatalError() }
      fatalError("invalid name accepted")
    } catch {}
    for test in 0..<4 {
      do {
        _ = try await package.download(name: "Fixture", to: folder) { _ in
          if test == 0 { throw CancellationError() }
          if test == 1 { return try response("abc", code: 503) }
          if test == 2 { return try response("wrong", code: 200) }
          try fm.moveItem(at: folder, to: root.appendingPathComponent("PreviousDestination"))
          try fm.createDirectory(at: folder, withIntermediateDirectories: true)
          return try response("abc", code: 200)
        }
        fatalError("failed transfer accepted")
      } catch {}
      precondition(children(folder).isEmpty)
    }
    let received = try await package.download(name: "Fixture", to: folder) { _ in
      try response("abc", code: 200)
    }
    try package.verify(received)
    precondition(received.pathExtension == "zip" && children(folder).count == 1)
    print("PASS — isolated installer cancellation, response errors, checksum, changed destination and verified retry")
  }
}

extension SessionTests {
  @MainActor static func trafficAccounting(_ root: URL) async throws {
    let now = Date().timeIntervalSince1970
    let sender = Transfer(down: 100, up: 30)
    let independent = Transfer(down: 25, up: 10)
    let measured = sender + independent
    let apps = ["Sender": sender, "Relay": sender, "Independent": independent]
    let balanced = TrafficAccounting.interval(apps, measured: sender + measured)
    precondition(!balanced.excess && !balanced.partial && balanced.measured == sender + measured)
    let oneDirection = TrafficAccounting.interval(apps, measured: Transfer(down: 500, up: 45))
    precondition(oneDirection.excess && oneDirection.measured?.down == 500)
    precondition(!TrafficAccounting.interval([:], measured: Transfer()).partial)
    let ordinary = TrafficArchive(directory: root.appendingPathComponent("IndependentAccounting"))
    let normal = TrafficModel(archive: ordinary)
    normal.record(apps, measured: sender + measured, at: now)
    normal.setSaving(true)
    let restored = TrafficModel(archive: ordinary)
    for range in 1...4 {
      restored.range = range
      precondition(restored.accounting == balanced && Dictionary(uniqueKeysWithValues: restored.rows) == apps)
    }
    let recoveredZero = TrafficAccounting.interval([:], measured: Transfer())
    precondition(recoveredZero.measured == Transfer() && !recoveredZero.excess && !recoveredZero.partial)
    let noMeasurement = TrafficAccounting.interval(apps, measured: nil)
    precondition(noMeasurement.measured == nil && noMeasurement.partial && !noMeasurement.excess)
    print("PASS — equal independent transfers retain all app rows and full interface totals after archive restore")
    let archive = TrafficArchive(directory: root.appendingPathComponent("RelayAccounting"))
    let model = TrafficModel(archive: archive)
    for age in [29 * 86400, 6 * 86400, 23 * 3600, 120] {
      model.record(apps, measured: measured, at: now - Double(age))
    }
    model.setSaving(true)
    precondition(model.savesHistory)
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--read-traffic-fixture", archive.directory.path]
    try child.run()
    await Task.detached { child.waitUntilExit() }.value
    precondition(child.terminationStatus == 0)
    let recovered = TrafficModel(archive: archive)
    for range in 1...4 {
      recovered.range = range
      precondition(recovered.accounting.excess && !recovered.accounting.partial)
      precondition(recovered.accounting.measured == Transfer(down: Double(range)*125, up: Double(range)*40))
      let rows = Dictionary(uniqueKeysWithValues: recovered.rows)
      precondition(rows.count == 3 && rows["Relay"] == rows["Sender"])
      precondition(rows["Sender"]?.down == Double(range)*100 && rows["Independent"]?.up == Double(range)*10)
    }
    print("PASS — overlapping relay and independent traffic, directional excess and separate range totals across relaunch")
    recovered.clear()
    precondition(recovered.accounting.measured == nil && recovered.rows.isEmpty && !recovered.accounting.excess)
    let current = Traffic(received: 1000, sent: 800, interfaces: 2)
    let reset = Traffic(received: 10, sent: 8, interfaces: 2)
    let after = Traffic(received: 20, sent: 9, interfaces: 2)
    recovered.updateInterface(current, elapsed: 0)
    let lost = recovered.updateInterface(reset, elapsed: 1)
    precondition(lost == nil)
    recovered.record(["Sender": sender], measured: lost, at: now)
    recovered.record([:], measured: recovered.updateInterface(after, elapsed: 1), at: now)
    recovered.close()
    let retried = TrafficModel(archive: archive)
    retried.range = 1
    precondition(retried.accounting.partial && retried.accounting.measured == Transfer(down: 10, up: 1))
    precondition(retried.rows.first?.1 == sender)
    let legacy = TrafficBucket(start: floor(now / 60)*60, apps: apps)
    try archive.save([legacy])
    let old = TrafficModel(archive: archive)
    old.range = 1
    precondition(old.accounting.partial && old.accounting.measured == nil && old.rows.count == 3)
    old.record(apps, measured: measured, at: now)
    old.record([:], measured: Transfer(down: 500, up: 500), at: now)
    old.update(force: true)
    precondition(old.accounting.partial && old.accounting.excess && old.accounting.measured?.down == 625)
    try archive.save([TrafficBucket(start: legacy.start, apps: [:],
      accounting: TrafficAccounting(measured: Transfer(down: -1)))])
    precondition((try? archive.load(now: now)) == nil)
    print("PASS — interface reset, missing process data, partial coverage, legacy archive, invalid totals and clear")
  }
}

extension SessionTests {
  static func hardwareControls() async throws {
    func refuses(_ operation: () throws -> Void) {
      do { try operation(); preconditionFailure("Expected refusal") } catch {}
    }
    var limit = 100, once = false, pending = false, writes = 0
    func json() -> String {
      """
      {"configuration":{"enabled":\(limit < 100),"allowNonRootAccess":true,"upperLimitPercent":\(limit),"chargeOnceTargetPercent":\(once ? "100" : "null")},
       "compatibility":{"chargingControl":true,"chargeControlMode":"firmware","supportedLimits":[80,100],"calibration":true},
       "charging":{"pluggedIn":true,"chargeLimitPending":\(pending)},"battery":{"currentChargePercent":61},"calibration":{"phase":"Idle"}}
      """
    }
    func batt(_ args: [String]) throws -> String {
      if args == ["status","--json"] { return json() }
      writes += 1
      switch args {
      case ["limit","80"]: limit = 80
      case ["limit","100"]: limit = 100
      case ["charge","full"]: once = true
      case ["charge","cancel"]: once = false
      default: preconditionFailure()
      }
      return ""
    }
    for (a,b) in [("Idle","Active"),("firmware","adapter"),("allowNonRootAccess","absent"),
      ("chargeOnceTargetPercent","unknown"),("[80,100]","[90]"),("true","false")] {
      refuses { _ = try ChargeReading.parse(json().replacingOccurrences(of:a,with:b)) }
    }
    let initial = try ChargeReading.parse(json())
    let capped = try ChargeReading.apply(.limit, expected: initial, run: batt, pause: {})
    refuses { _ = try ChargeReading.apply(.limit, expected: initial, run: batt, pause: {}) }
    precondition(writes == 1 && capped.limit == 80)
    let full = try ChargeReading.apply(.full, expected: capped, run: batt, pause: {})
    let relaunched = try ChargeReading.parse(json())
    precondition(full.full && relaunched == full && !full.permits(.off))
    let resumed = try ChargeReading.apply(.resume, expected: relaunched, run: batt, pause: {})
    precondition(resumed == capped)
    let off = try ChargeReading.apply(.off, expected: resumed, run: batt, pause: {})
    precondition(off == initial && writes == 4)
    refuses { _ = try ChargeReading.apply(.limit, expected: initial, run: { _ in json() }, pause: {}) }
    refuses { _ = try ChargeReading.apply(.limit, expected: initial, run: { _ in throw DeviceFailure("denied") }, pause: {}) }
    refuses { _ = try ChargeReading.apply(.limit, expected: initial, run: batt, pause: { pending = true }) }
    print("PASS — Batt policy, override, resume, restart, denial, stale and pending readback")

    pending = false
    limit = 80
    let online = json()
    let offline = online.replacingOccurrences(of: "\"pluggedIn\":true", with: "\"pluggedIn\":false")
    let onBattery = try ChargeReading.parse(offline)
    var unplugWrites = 0
    refuses {
      _ = try ChargeReading.apply(.full, expected: capped, run: { args in
        if args == ["charge","full"] { unplugWrites += 1; return "" }
        precondition(args == ["status","--json"])
        return unplugWrites == 0 ? online : offline.replacingOccurrences(of: "null", with: "100")
      }, pause: {})
    }
    precondition(unplugWrites == 1)
    precondition(!onBattery.permits(.full))
    refuses { _ = try ChargeReading.apply(.full, expected: capped, run: { args in
      precondition(args == ["status", "--json"])
      return offline
    }, pause: {}) }
    var policyWrites = 0, policyReads = 0
    let recoveredCharge = try ChargeReading.apply(.full, expected: capped, run: { args in
      if args == ["charge", "full"] {
        policyWrites += 1
        once = true
        throw DeviceFailure("Reply lost")
      }
      precondition(args == ["status", "--json"])
      policyReads += 1
      if policyReads == 2 { throw DeviceFailure("Temporary status error") }
      if policyReads == 3 {
        return json().replacingOccurrences(of: "\"pluggedIn\":true",
          with: "\"pluggedIn\":true,\"chargingToFullOverride\":false")
      }
      return json()
    }, pause: {})
    precondition(policyWrites == 1 && policyReads == 4 && recoveredCharge.full)
    once = false
    print("PASS — unplugged override blocked and delayed Batt confirmation without duplicate writes")

    typealias D = MonitorPower.Device
    let id = MonitorID(uuid: UUID(), vendor: 101, model: 20, serial: 53)
    let backup = MonitorID(uuid: UUID(), vendor: 101, model: 20, serial: 54)
    let target = D(identity:id,builtin:false,active:true,mirrored:false)
    let internalPanel = D(identity:nil,builtin:true,active:true,mirrored:false)
    var devices = [target], power = 1, commands = 0, disconnect = false, ignore = false
    let control = MonitorPower(devices: { devices }, run: { args in
      if args.contains("-UUID=" + backup.uuid.uuidString) { return "1" }
      precondition(args.contains("-vcp=0xD6") && args.contains("-UUID=" + id.uuid.uuidString))
      if args.first == "get" { return String(power) }
      precondition(args.first == "set" && ["-value=4","-value=1"].contains(args.last!))
      commands += 1
      if !ignore { power = args.last == "-value=4" ? 4 : 1 }
      if disconnect { devices = [internalPanel] }
      return ""
    }, pause: {})
    func turnOff() throws { try control.change(id, from: .on, to: .off) }
    refuses(turnOff)
    devices = [target,target,internalPanel]
    refuses(turnOff)
    devices = [D(identity:MonitorID(uuid:id.uuid,vendor:101,model:20,serial:55),builtin:false,active:true,mirrored:false),internalPanel]
    refuses(turnOff)
    devices = [target,D(identity:backup,builtin:false,active:true,mirrored:true)]
    refuses(turnOff)
    precondition(commands == 0)
    devices = [target,D(identity:backup,builtin:false,active:true,mirrored:false)]
    try turnOff()
    try control.change(id,from:.off,to:.on)
    ignore = true
    refuses(turnOff)
    ignore = false
    disconnect = true
    devices = [target,internalPanel]
    refuses(turnOff)
    refuses { try control.change(id,from:.off,to:.on) }
    precondition(commands == 4)
    devices = [target]
    disconnect = false
    try control.change(id,from:.off,to:.on)
    precondition(commands == 5 && power == 1)
    var ddcWrites = 0, ddcReads = 0
    let delayed = MonitorPower(devices: { [target, internalPanel] }, run: { args in
      if args.first == "set" {
        ddcWrites += 1
        throw DeviceFailure("No write acknowledgement")
      }
      ddcReads += 1
      if ddcReads == 2 { throw DeviceFailure("Busy") }
      return ddcReads == 1 ? "1" : "4"
    }, pause: {})
    try delayed.change(id, from: .on, to: .off)
    precondition(ddcWrites == 1 && ddcReads == 3)
    for backend in [DisplayBackend.m1ddc, .betterDisplay] {
      var attempts = 0
      let lostBackup = MonitorPower(devices: { attempts == 0 ? [target, internalPanel] : [target] },
        run: { args in
          if args == backend.arguments(for: id, setting: .off) { attempts += 1; return "" }
          precondition(args == backend.arguments(for: id))
          return attempts == 0 ? "1" : "4"
        }, backend: backend, pause: {})
      refuses { try lostBackup.change(id, from: .on, to: .off) }
      precondition(attempts == 1)
    }
    precondition(DisplayTools.blankTargets([1,1], only: nil).isEmpty)
    let autoReport = "Number of fans: 1.0\n0: Fan #0\nMode: automatic"
    precondition(SessionMode.automatic("Number of fans: 2.0\n" + autoReport) == nil)
    precondition(SessionMode.automatic(autoReport + "\n  Mode: forced") == nil)
    print("PASS — one display command after lost acknowledgement, confirmed by later reads")
    print("PASS — display fallback, stale identity, mirroring, lost readback, disconnect and wake")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    func executable(_ name: String, _ body: String) throws -> DeviceTool {
      let file = folder.appendingPathComponent(name)
      try ("#!/bin/sh\nset -eu\ncd \"$(dirname \"$0\")\"\n" + body + "\n").write(to: file, atomically:true, encoding:.utf8)
      guard chmod(file.path, 0o700) == 0, let tool = DeviceTool.find(file.path) else { throw DeviceFailure("fixture unavailable") }
      return tool
    }
    let oversized = try executable("too-much-output", "exec /usr/bin/head -c 262144 /dev/zero")
    refuses { _ = try oversized.run([]) }
    let slow = try executable("timeout", "exec /bin/sleep 1")
    let child = Process()
    child.executableURL = slow.file
    let timed = HardwareOutput.collect(child, timeout:.milliseconds(80))
    precondition(timed == nil)
    child.waitUntilExit()
    precondition(child.terminationReason == .uncaughtSignal)
    print("PASS — excessive hardware output and unresponsive child never count as success")
    let uuid = id.uuid.uuidString
    let alt = try executable("m1ddc", """
    case "$*" in
      "display uuid=\(uuid) get standby") cat state ;;
      "display uuid=\(uuid) set standby 4") echo 4 >state; echo 'Writing 4' ;;
      "display uuid=\(uuid) set standby 1") echo 1 >state; echo 'Writing 1' ;;
      *) exit 1 ;;
    esac
    """)
    try "1\n".write(to:folder.appendingPathComponent("state"),atomically:true,encoding:.utf8)
    func alternate(_ tool: DeviceTool) -> MonitorPower {
      MonitorPower(devices: { [target,internalPanel] },run: tool.run,backend:tool.displayBackend,pause:{})
    }
    try alternate(alt).change(id,from:.on,to:.off)
    let newTool = DeviceTool.find(alt.file.path)!
    let afterRestart = try alternate(newTool).read(id)
    precondition(afterRestart == .off)
    try alternate(newTool).change(id,from:afterRestart,to:.on)
    _ = try executable("m1ddc", "exit 1")
    refuses { _ = try alternate(alt).read(id) }
    let bd = try executable("BetterDisplay", """
    case "$*" in
      "get -UUID=\(uuid) -objectType=display -feature=ddc -vcp=0xD6 -value") cat state ;;
      "set -UUID=\(uuid) -objectType=display -feature=ddc -vcp=0xD6 -value=4") echo 0x04 >state ;;
      "set -UUID=\(uuid) -objectType=display -feature=ddc -vcp=0xD6 -value=1") echo 0x01 >state ;;
      *) exit 1 ;;
    esac
    """)
    try alternate(bd).change(id,from:.on,to:.off)
    try alternate(bd).change(id,from:.off,to:.on)
    let malformed = try executable("m1ddc", "echo '1'; echo '4'")
    refuses { _ = try alternate(malformed).read(id) }
    precondition(!MonitorPower.canPowerOff(id, in:[target]))
    print("PASS — DDC subprocess contracts, display identity, standby readback, replacement, restart and wake")
    pending = false
    limit = 85
    once = false
    let custom = json().replacingOccurrences(of:"[80,100]",with:"[80,85,90,95,100]")
      .replacingOccurrences(of:"firmware",with:"native")
      .replacingOccurrences(of:"\n",with:"")
    let override = custom.replacingOccurrences(of:"Percent\":null",with:"Percent\":100")
    try custom.write(to:folder.appendingPathComponent("charge"),atomically:true,encoding:.utf8)
    let policy = try executable("batt", """
    case "$*" in
      "status --json") cat charge ;;
      "charge full") echo '\(override)' >charge ;;
      "charge cancel") echo '\(custom)' >charge ;;
      *) exit 1 ;;
    esac
    """)
    let original = try ChargeReading.parse(policy.run(["status","--json"]))
    let single = try ChargeReading.apply(.full,expected:original,run:policy.run,pause:{})
    precondition(single.limit == 85 && single.full && ChargeReading.Request.resume.label(single) == "Resume 85% limit")
    let freshPolicy = DeviceTool.find(policy.file.path)!
    let reloaded = try ChargeReading.parse(freshPolicy.run(["status","--json"]))
    let restored = try ChargeReading.apply(.resume,expected:reloaded,run:freshPolicy.run,pause:{})
    precondition(restored == original && !restored.full && restored.limit == 85)
    refuses { _ = try policy.run(["limit","80"]) }
    precondition(original.permits(.off))
    print("PASS — Batt subprocess preserves non-default policy through override, relaunch and cancellation")
    let sample = "Number of fans: 1.0\nMaximum speed: 4500.0\nTarget speed: 1700.0\nMode: automatic"
    precondition(FanReading.parse(sample)?.automatic == true && FanReading.parse(sample+"\n"+sample) == nil)
    var owned = false, auto = true, denied = false, restorations = 0
    func daemon() -> FanLease {
      FanLease(owned: owned, record: { owned = $0; return true }, read: {
        FanReading(automatic:auto,maximum:4500,target:auto ? 1700 : 4500)
      }, force: { rpm in auto = false; return rpm == 4500 }, restore: {
        restorations += 1
        auto = !denied
        return auto
      })
    }
    var restoredAfterTimeout = false, cleanupCount = 0
    let lostReply = FanLease(owned: true, record: { active in
      precondition(!active && restoredAfterTimeout)
      cleanupCount += 1
      return true
    }, read: { FanReading(automatic: restoredAfterTimeout, maximum: 4500, target: 1800) },
    force: { _ in preconditionFailure() }, restore: {
      restoredAfterTimeout = true
      return false
    })
    lostReply.recover()
    lostReply.recover()
    precondition(!lostReply.owned && cleanupCount == 1)
    print("PASS — helper verifies automatic mode after lost restoration reply before clearing lease")
    let first = daemon()
    precondition(first.handle(.boost) == .boosted && owned && !auto)
    first.recover(now:.distantFuture)
    precondition(!owned && auto && first.handle(.boost) == .boosted)
    let restarted = daemon()
    denied = true
    restarted.recover()
    precondition(owned && restarted.handle(.prepareRemoval) == .unconfirmed)
    denied = false
    restarted.recover()
    precondition(auto && !owned && restorations == 4)
    auto = false
    precondition(restarted.handle(.restore) == .busy && restorations == 4)
    auto = true
    precondition(restarted.handle(.prepareRemoval) == .prepared && restarted.handle(.boost) == .draining)
    precondition(FanOperation(rawValue: 42) == nil)
    let rejected = FanLease(owned: false, record: { _ in false },
      read: { FanReading.parse(sample) }, force: { _ in preconditionFailure() },
      restore: { preconditionFailure() })
    precondition(rejected.handle(.boost) == .unavailable && !rejected.owned)
    let failed = FanLease(owned: false, record: { owned = $0; return true },
      read: { FanReading.parse(sample) }, force: { _ in false },
      restore: { restorations += 1; return true })
    precondition(failed.handle(.boost) == .unavailable && !owned && restorations == 4)
    let timedOut = MonitorPower(devices: { [target,internalPanel] },
      run: { _ in throw DeviceFailure("access denied") }, pause: {})
    refuses { try timedOut.change(id, from: .on, to: .off) }
    var reads = 0
    let hotplug = MonitorPower(devices: {
      reads += 1
      return reads < 4 ? [target,internalPanel] : [target]
    }, run: { args in precondition(args.first == "get"); return "1" }, pause: {})
    refuses { try hotplug.change(id, from: .on, to: .off) }
    precondition(reads == 4)
    let jump = daemon()
    precondition(jump.handle(.boost) == .boosted)
    jump.recover(now:.distantPast, instant:.now.advanced(by:.seconds(601)))
    precondition(auto && !owned && restorations == 5)
    var clear = false
    let journal = FanLease(owned:true,record: { _ in clear },read: { FanReading.parse(sample) },
      force: { _ in preconditionFailure() },restore: { preconditionFailure() })
    precondition(journal.handle(.prepareRemoval) == .unconfirmed && journal.owned)
    clear = true
    journal.recover()
    precondition(!journal.owned && journal.handle(.prepareRemoval) == .prepared)
    print("PASS — clock rollback and retrying journal cleanup without another hardware write")
    print("PASS — fan lease timeout, interrupted recovery, restoration failure, foreign manual mode and drain")

    var registration = FanClient.Registration.unsupported, attempts = 0, blocked = true
    let client = FanClient(state: { registration }, request: { _ in denied ? .unconfirmed : .prepared },
      install: { attempts += 1; registration = .pending }, remove: {
        if blocked { throw DeviceFailure("denied") }
        registration = .absent
      })
    do { _ = try await client.perform(.install); preconditionFailure() } catch {}
    precondition(attempts == 0)
    registration = .absent
    _ = try await client.perform(.install)
    precondition(registration == .pending && !registration.permits(.boost))
    registration = .enabled
    do { _ = try await client.perform(.repair); preconditionFailure() } catch {}
    precondition(attempts == 1 && registration == .enabled)
    blocked = false
    denied = true
    do { _ = try await client.perform(.remove); preconditionFailure() } catch {}
    precondition(registration == .enabled)
    denied = false
    _ = try await client.perform(.repair)
    precondition(attempts == 2 && registration == .pending)
    registration = .enabled
    _ = try await client.perform(.remove)
    precondition(registration == .absent)
    registration = .enabled
    let retry = FanClient(state: { registration }, request: { _ in .prepared },
      install: { throw DeviceFailure("denied") },remove: { registration = .absent })
    do { _ = try await retry.perform(.repair); preconditionFailure() } catch {
      precondition(error.localizedDescription.contains("Use Install"))
    }
    precondition(registration == .absent)
    _ = try await client.perform(.install)
    precondition(registration == .pending)
    registration = .enabled
    let revoked = FanClient(state: { registration }, request: { _ in registration = .pending; return .prepared },
      install: { preconditionFailure() },remove: { preconditionFailure() })
    do { _ = try await revoked.perform(.remove); preconditionFailure() } catch {}
    precondition(registration == .pending)
    print("PASS — approval withdrawn during removal and installation retry after failed repair")
    print("PASS — eligibility, pending approval, repair, blocked removal, unregister failure and retry")
  }
}

extension SessionTests {
  // Explicit opt-in only. The recycle destinations belong to macOS. Never
  // enumerate Trash or delete existing entries during verification.
  @MainActor static func localAcceptance() async throws {
    let id = "Lykos-Acceptance-" + UUID().uuidString
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(id)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    let defaults = UserDefaults(suiteName: id)!
    defer {
      defaults.removePersistentDomain(forName: id)
      try? fm.removeItem(at: root)
    }
    let checks = MaintenanceState(defaults: defaults)
    checks.selected = ["Check memory pressure", "Check Spotlight indexing", "Check sleep assertions"]
    guard let run = checks.beginConfirmedRun() else { throw CocoaError(.executableNotLoadable) }
    await run.value
    let restored = MaintenanceState(defaults: defaults)
    guard checks.completed == 3, restored.completed == 3 else {
      print("Read-only maintenance outcomes", checks.report.mapValues { $0.components(separatedBy: "\n")[0] })
      throw CocoaError(.fileReadUnknown)
    }
    print("PASS — three local read-only maintenance commands and report reload")
    let app = root.appendingPathComponent(id + ".app")
    let contents = app.appendingPathComponent("Contents")
    try fm.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist = ["CFBundleIdentifier": "local.burrow.fixture." + id,
      "CFBundleShortVersionString": "1.0", "CFBundlePackageType": "APPL"]
    try PropertyListEncoder().encode(plist).write(to: contents.appendingPathComponent("Info.plist"))
    let files = ["Application caches", "AI caches", "Related data"]
    let items = try files.enumerated().map { index, group -> Item in
      let file = root.appendingPathComponent(id + "-\(index).txt")
      try Data("Disposable Lykos test".utf8).write(to: file)
      return Item(file, group)!
    }
    let application = Item(app, "Applications")!
    guard application.parent.path == root.path, items.allSatisfy({ $0.parent.path == root.path }) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    try await application.recycle()
    guard Stamp(app) == nil else { throw CocoaError(.fileWriteUnknown) }
    for row in items {
      try row.trash()
      guard Stamp(row.url) == nil else { throw CocoaError(.fileWriteUnknown) }
    }
    print("PASS — system recycle of disposable app and Trash moves for three disposable files")
  }
}
