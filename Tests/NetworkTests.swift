import Foundation

enum NetworkTests {
  @MainActor static func run() async throws {
    checkTransport()
    let ports = ProxyFlow.ports(["HTTPEnable":1, "HTTPProxy":"localhost", "HTTPPort":8888,
      "HTTPSEnable":0, "HTTPSProxy":"127.0.0.1", "HTTPSPort":4444,
      "SOCKSEnable":1, "SOCKSProxy":"::1", "SOCKSPort":1080,
      "FTPEnable":1, "FTPProxy":"example.invalid", "FTPPort":1234])
    precondition(ports == [8888,1080])
    func sample(_ offset: Int) -> NetworkSnapshot {
      let text = """
      ,interface,bytes_in,bytes_out,
      Browser.123,,500,900,
      tcp4 127.0.0.1:51234<->127.0.0.1:8888,lo0,\(100+offset),40,
      tcp4 127.0.0.1:51235<->127.0.0.1:4444,lo0,\(200+offset),50,
      tcp6 ::1.51236<->::1.1080,lo0,0,\(10+offset),
      tcp4 192.0.2.1:51234<->192.0.2.2:8888,en0,100,500,
      Relay.124,,500,900,
      tcp4 127.0.0.1:8888<->127.0.0.1:51234,lo0,40,\(100+offset),
      """
      return NetworkSnapshot(counters: ["Browser.123": ProcessBytes(down: UInt64(offset), up: 0)],
        births: ["Browser.123": 50], flows: ProxyFlow.parse(text, ports: ports))
    }
    let old = sample(0), new = sample(100)
    let resolve: (Int32, Double, String) -> (String, String?)? = { _, _, name in (name, nil) }
    let result = new.changes(from: old, excluding: nil, resolve: resolve)
    precondition(new.flows.count == 2 && result.apps == ["Browser": Transfer(down: 200, up: 100)])
    precondition(result.proxy == ["Browser": Transfer(down: 100, up: 100)])
    precondition(new.changes(from: old, excluding: 123, resolve: resolve).apps.isEmpty)
    var reused = new
    reused.births["Browser.123"] = 51
    precondition(reused.changes(from: old, excluding: nil, resolve: resolve).apps.isEmpty)
    precondition(old.changes(from: new, excluding: nil, resolve: resolve).apps.isEmpty)
    precondition(new.changes(from: old, excluding: nil, resolve: { _,_,_ in nil }).missing)
    print("PASS Proxy mock — client direction, IPv4/IPv6, disabled and remote endpoints, PID reuse, resets and test exclusion")

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = TrafficArchive(directory: root)
    let now = Date().timeIntervalSince1970
    let model = TrafficModel(archive: archive, background: true)
    func ready() async throws {
      for _ in 0..<500 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
      precondition(!model.busy && model.storageError.isEmpty)
    }
    try await ready()
    let wire = Transfer(down: 90, up: 75)
    model.record(result.apps, measured: wire, proxy: result.proxy, at: now)
    precondition(!FileManager.default.fileExists(atPath: archive.file.path))
    model.setSaving(true)
    try await ready()
    let saved = try archive.load(now: now)!
    let summary = TrafficBucket.summary(saved, range: 4, now: now)
    precondition(summary.accounting.proxy == result.proxy && summary.accounting.measured == wire)
    precondition(summary.accounting.excess && summary.apps == result.apps)
    let raw = try Data(contentsOf: archive.file)
    for term in ["127.0.0.1","51234","Browser.123"] { precondition(raw.range(of: Data(term.utf8)) == nil) }
    model.record(result.apps, measured: wire, proxy: result.proxy, at: now)
    model.flushHistory()
    model.setSaving(false)
    try await ready()
    precondition(!FileManager.default.fileExists(atPath: archive.file.path))
    var invalid = saved
    invalid[0].accounting?.proxy = ["Browser": Transfer(down: 300)]
    try archive.save(invalid)
    do { _ = try archive.load(now: now); preconditionFailure() } catch {}
    print("PASS Archive mock — opt-in, proxy subset, device totals, privacy, ordered reset and corrupt record rejection")

    let speed = SpeedCheck {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/printf")
      p.arguments = ["%s", #"{"dl_throughput":20000000,"ul_throughput":4000000,"base_rtt":15,"responsiveness":600}"#]
      return p
    }
    for _ in 0..<2 {
      speed.start()
      for _ in 0..<200 where speed.running { try await Task.sleep(for: .milliseconds(10)) }
      precondition(speed.successful && speed.readings["Download"] == "20.00 Mbps")
    }
    precondition(speed.previousResult == speed.readings && speed.readings["Under Load"] == "100.0 ms")
    print("PASS Speed mock — successful sequential runs, earlier result and latency without WAN traffic")

    let minute = floor(now / 60) * 60
    let rows = (0..<43200).map { i in
      TrafficBucket(start: minute - Double(43199-i)*60, apps: result.apps,
        accounting: TrafficAccounting(measured: wire, proxy: result.proxy))
    }
    try await Task.detached(priority: .utility) { try archive.save(rows) }.value
    let large = TrafficModel(archive: archive, background: true)
    large.range = 4
    var ticks = 0
    let start = ProcessInfo.processInfo.systemUptime
    while large.rows.isEmpty && ProcessInfo.processInfo.systemUptime - start < 20 {
      try await Task.sleep(for: .milliseconds(10))
      ticks += 1
    }
    precondition(ticks > 1 && large.rows.first?.1.down == 43200 * 200)
    precondition(large.accounting.proxy?["Browser"]?.up == 43200 * 100)
    large.range = 1
    large.range = 0
    try await Task.sleep(for: .milliseconds(100))
    precondition(large.rows.isEmpty)
    large.finishSaving()
    print("PASS Background mock — 43200 minutes, \(ticks) main actor ticks during load and summary, stale range discarded")
  }
}

private extension NetworkTests {
  static func checkTransport() {
    let requests: [(String, [String], Int?)] = [
      ("/usr/bin/nettop", ["-P", "-L", "1"], 6),
      ("/usr/bin/sfltool", ["dumpbtm"], 30),
      (SessionMode.smc, ["fans"], 6),
      ("/sbin/ifconfig", ["awdl0"], 6),
      ("/usr/sbin/diskutil", ["info", "-plist", "/"], 6),
      ("/usr/sbin/diskutil", ["info", "-plist", "/Volumes/A B"], nil),
      ("/bin/fixture", ["", "a b", "$(ignored)", "中文"], nil)
    ]
    let raw = Data([32, 65, 0xff, 10])
    for (path, args, delay) in requests {
      let fake = ProcessRunner { p, reader, seconds in
        let defaults = Process()
        precondition(!p.isRunning && p.executableURL?.path == path && p.arguments == args)
        precondition(p.currentDirectoryURL == defaults.currentDirectoryURL && p.environment == defaults.environment)
        precondition((p.standardInput as? FileHandle)?.fileDescriptor == FileHandle.standardInput.fileDescriptor)
        let pipe = p.standardOutput as! Pipe
        precondition(pipe === (p.standardError as? Pipe) && pipe.fileHandleForReading === reader)
        precondition(seconds == delay)
        return ProcessEvidence(.exit(0), output: raw)
      }
      precondition(fake.run(path, args).output == raw)
      let result = ProcessRunner.$current.withValue(fake) { command(path, args) }
      precondition(result == (true, "A�"))
    }
    let invoke: (String, [String]) -> (Bool, String) = command
    let failed = ProcessRunner { _, _, _ in
      throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: " launch failed "])
    }
    ProcessRunner.$current.withValue(failed) {
      for reason in [ProcessEvidence.Termination.exit(1), .exit(2), .signal(1), .cancelled, .timedOut] {
        let mock = ProcessRunner { _, _, _ in ProcessEvidence(reason, output: Data(" detail\n".utf8)) }
        let value = ProcessRunner.$current.withValue(mock) { invoke("/bin/fixture", []) }
        precondition(value == (false, "detail"))
      }
      // Nested overrides must restore the outer transport, including untrimmed launch errors.
      precondition(invoke("/bin/fixture", []) == (false, " launch failed "))
    }
    print("PASS Transport mock — argv, inherited cwd/environment/stdin, merged bytes, UTF-8, failure and deadlines")
  }
}
