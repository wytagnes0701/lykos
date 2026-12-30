#if TESTING
import Foundation

enum HardwareStartupTests {
  static func supervision() throws {
    var manual = false, marked = false, rpm = 1700.0, target = 1700
    var heat = 45
    let client = UUID()
    func daemon() -> FanLease {
      let lease = FanLease(owned: marked, record: { marked = $0; return true }, read: {
        FanReading(automatic: !manual, maximum: 4500, target: target, actual: rpm, minimum: 1700)
      }, force: { goal in
        precondition(marked)
        manual = true
        target = goal
        return true
      }, restore: { manual = false; target = 1700; rpm = 1700; return true })
      lease.temperatures = { "[Tp01] \(heat)\n[Tg0f] 40" }
      lease.adjust = { target = $0; return true }
      return lease
    }
    let lease = daemon()
    precondition(lease.request(.boost, client: client) == .denied && !manual)
    precondition(FanTelemetry(count: 1, speed: 1, limit: 4500) == nil)
    precondition(lease.request(.supervisedMax, client: client) == .boosted)
    let t = ContinuousClock.now
    rpm = 1
    lease.watchdog(instant: t.advanced(by: .seconds(3)))
    lease.watchdog(instant: t.advanced(by: .seconds(5)))
    precondition(manual && marked)
    rpm = 1350
    lease.watchdog(instant: t.advanced(by: .seconds(6)))
    rpm = 1
    lease.watchdog(instant: t.advanced(by: .seconds(7)))
    precondition(manual)
    lease.watchdog(instant: t.advanced(by: .seconds(8)))
    precondition(!manual && !marked)
    precondition(lease.request(.renew, client: client) == .unsafeSpeed)
    precondition(lease.request(.supervisedCool, client: client) == .boosted && target == 1800)
    heat = 85
    lease.watchdog()
    precondition(target == 4500)
    lease.suspend()
    precondition(!manual && !marked)
    precondition(lease.request(.supervisedMax, client: client) == .boosted)
    lease.disconnect(UUID())
    precondition(manual && lease.request(.renew, client: UUID()) != .boosted)
    lease.disconnect(client)
    precondition(!manual && !marked)
    precondition(lease.request(.supervisedMax, client: client) == .boosted)
    let now = ContinuousClock.now
    precondition(lease.request(.renew, client: client, instant: now.advanced(by: .seconds(7))) == .boosted)
    lease.watchdog(instant: now.advanced(by: .seconds(11)))
    precondition(manual)
    lease.watchdog(instant: now.advanced(by: .seconds(18)))
    precondition(!manual && !marked)
    precondition(lease.request(.supervisedMax, client: client) == .boosted)
    rpm = 0
    lease.watchdog()
    precondition(!manual && !marked)
    precondition(lease.request(.supervisedMax, client: client) == .boosted)
    daemon().watchdog()
    precondition(!manual && !marked)
    print("PASS — fan supervision: grace, sustained 1 RPM, zero, adaptive target, sleep, disconnect, renewal, expiry and restart")
  }

  static func run() throws {
    try supervision()
    let health = BatteryHealth(cycles: 320, rawMaximum: 4400, design: 5000)
    precondition(health.percent == 88 && health.cycles == 320)
    let bad = BatteryHealth(cycles: -1, rawMaximum: 9000, design: 0)
    precondition(bad.percent == nil && bad.cycles == nil)
    var limit = 100, writes = 0
    var capabilities = "[80,85,90,95,100]"
    func status() -> String {
      """
      {"configuration":{"enabled":\(limit < 100),"allowNonRootAccess":true,"upperLimitPercent":\(limit),"chargeOnceTargetPercent":null},
       "compatibility":{"chargingControl":true,"chargeControlMode":"firmware","supportedLimits":\(capabilities),"calibration":true},
       "charging":{"pluggedIn":true,"chargeLimitPending":false},"battery":{"currentChargePercent":63},"calibration":{"phase":"Idle"}}
      """
    }
    func batt(_ args: [String]) throws -> String {
      if args == ["status","--json"] { return status() }
      precondition(args == ["limit","85"])
      writes += 1
      limit = 85
      throw DeviceFailure("simulated lost response")
    }
    let initial = try ChargeReading.parse(status())
    precondition(initial.limits == [80,85,90,95])
    precondition((try? ChargeReading.apply(.limit, expected: initial, cap: 82, run: batt, pause: {})) == nil)
    capabilities = "[80,100]"
    precondition((try? ChargeReading.apply(.limit, expected: initial, cap: 85, run: batt, pause: {})) == nil)
    precondition(writes == 0)
    capabilities = "[80,85,90,95,100]"
    let result = try ChargeReading.apply(.limit, expected: initial, cap: 85, run: batt, pause: {})
    precondition(result.limit == 85 && writes == 1 && !result.permits(.limit, cap: 85))
    print("PASS Battery mock — health, capability drift, unsupported caps and one verified write")

    precondition(FanTelemetry(count: 1, speed: 1700.6, limit: 4500)?.rpm == 1701)
    precondition(FanTelemetry(count: 2, speed: 1700, limit: 4500) == nil)
    precondition(FanTelemetry(count: 1, speed: .nan, limit: 4500) == nil)
    let sample = "Number of fans: 1.0\nActual speed: 1694.13\nMaximum speed: 4500.0\nTarget speed: 1700.0\nMode: automatic"
    precondition(FanReading.parse(sample)?.validRPM == true)
    precondition(FanReading.parse(sample + "\nActual speed: 0")?.validRPM == false)
    var auto = true, readable = true, restores = 0, marked = false
    let lease = FanLease(owned: false, record: { marked = $0; return true }, read: {
      guard readable else { return nil }
      return FanReading(automatic: auto, maximum: 4500, target: auto ? 1700 : 4500, actual: 2600)
    }, force: { _ in auto = false; return true }, restore: {
      restores += 1
      if restores > 1 { readable = true; auto = true }
      return auto
    })
    lease.watchdog()
    precondition(restores == 0 && lease.handle(.boost) == .boosted)
    lease.watchdog()
    precondition(restores == 0 && marked)
    readable = false
    lease.watchdog()
    precondition(lease.owned && marked && restores == 1)
    lease.watchdog()
    lease.watchdog()
    precondition(!lease.owned && !marked && auto && restores == 2)
    print("PASS Fan mock — single fan, invalid RPM, sensor loss, failed recovery, retry and lease release")

    let id = MonitorID(uuid: UUID(), vendor: 12, model: 11, serial: 78)
    let external = MonitorPower.Device(identity: id, builtin: false, active: true, mirrored: false)
    let laptop = MonitorPower.Device(identity: nil, builtin: true, active: true, mirrored: false)
    let screens = [external, laptop]
    let epoch = DisplayEpoch()
    let now = ContinuousClock.now
    let snapshot = DisplayReview(screens, generation: epoch.current, sampled: now)
    try snapshot.check(screens, generation: epoch.current, now: now)
    precondition((try? snapshot.check([external], generation: epoch.current)) == nil)
    precondition((try? snapshot.check(screens, generation: epoch.current, now: now.advanced(by: .seconds(60)))) == nil)
    epoch.invalidate()
    precondition((try? snapshot.check(screens, generation: epoch.current)) == nil)
    var powerWrites = 0
    let monitor = MonitorPower(devices: { screens }, run: { args in
      if args.contains("set") {
        try snapshot.check(screens, generation: epoch.current)
        powerWrites += 1
      }
      return "1"
    }, pause: {})
    precondition((try? monitor.change(id, from: .on, to: .off)) == nil && powerWrites == 0)
    print("PASS Display mock — topology drift, reconnect, expiry and stale power command refusal")

    let folder = try SessionTests.makeExactPathRoot()
    defer { try? fm.removeItem(at: folder) }
    let agents = folder.appendingPathComponent("Library/LaunchAgents")
    try fm.createDirectory(at: agents, withIntermediateDirectories: true)
    let label = "org.virtualbox.vboxwebsvc"
    let file = agents.appendingPathComponent("org.virtualbox.vboxwebsrv.plist")
    func service(_ disabled: Any, _ overrides: [String: Bool]?) throws -> ServiceInfo {
      try PropertyListSerialization.data(fromPropertyList: ["Label": label, "Program": "/usr/bin/true",
        "Disabled": disabled], format: .binary, options: 0).write(to: file)
      return ServiceInfo.inspect(file, system: false, overrides: overrides, root: folder,
        probe: { _,_ in (true,nil) })!
    }
    let original = try service(true, [:])
    let checked = Date(timeIntervalSince1970: 100)
    let live = BackgroundApp(url: file, allowed: true)
    let stale = BackgroundApp(url: folder.appendingPathComponent("Stale.app"), allowed: nil)
    let identity = StartupIdentity(identifier: label, team: "Fixture")
    let startupSnapshot = StartupScanData.snapshot(checked: checked, entries: [(live, identity), (stale, nil)])
    precondition(startupSnapshot.permissions == [file.path: true] && startupSnapshot.identities?[file.path] == identity)
    let empty = StartupScanData(snapshot: startupSnapshot, registrations: [])
    precondition(empty.needsHistory && empty.checked == nil)
    let data = StartupScanData(snapshot: startupSnapshot, registrations: [live])
    precondition(!data.needsHistory && data.checked == checked)
    let merged = data.supplemented(by: [live, stale])
    precondition(merged.map(\.url) == [file, stale.url] && merged.last?.allowed == nil)
    let row = Item(file, "Allow in the background")!
    let expired = StartupScanData.project(row, service: nil, registrations: [])
    precondition(expired.registrationNeedsRefresh && expired.startupPermission == nil && !expired.startupEditable)
    let fresh = StartupScanData.project(row, service: original, registrations: [live])
    precondition(!fresh.registrationNeedsRefresh && fresh.allowed == original.allowed)
    precondition(StartupScanData.targets([], bundled: [file]).first?.1 == "Login helper")
    precondition(StartupScanData.targets(merged, bundled: []).map { $0.0 } == [file, stale.url])
    print("PASS StartupData mock — snapshot identity, stale permissions, deduplication and service priority")
    precondition(original.known && !original.allowed && original.running && original.evidence == .definition)
    let enabled = try service(true, [label:false])
    precondition(enabled.allowed && enabled.evidence == .override)
    let invalid = try service("false", [:])
    precondition(!invalid.known && !invalid.editable)
    precondition(ServiceInfo.runtime("\tstate = running\n\t\tstate = exited") == true)
    precondition(ServiceInfo.runtime("\t\tstate = running") == nil)
    precondition(ServiceInfo.runtime("state = not running") == false)
    for name in ["com.google.keystone.agent","com.google.keystone.xpcservice","com.microsoft.teams.TeamsUpdaterDaemon"] {
      let entry = ServiceInfo.restricted(label: name, system: true, overrides: [:], readable: name.hasPrefix("com.google"),
        runtime: true, exit: nil, path: file.path)
      precondition(StartupScanData.serviceTargets([file.path: entry]).first?.1 == "Background services")
      precondition(!entry.editable && !entry.known && !entry.allowed && entry.running && entry.guidance.contains(name))
      let off = ServiceInfo.restricted(label: name, system: false, overrides: [name:true], readable: false,
        runtime: nil, exit: nil, path: file.path)
      precondition(off.known && !off.allowed && !off.runtimeKnown && !off.editable)
    }
    let mysql = ServiceInfo(label: "com.oracle.oss.mysql.mysqld", name: "mysqld", detail: "",
      allowed: true, editable: false, system: true)
    precondition(mysql.guidance.contains("MySQL") && mysql.guidance.contains("→"))
    print("PASS Startup mock — VirtualBox default and override, MySQL guidance, Google and Microsoft restrictions")
  }
}
#endif
