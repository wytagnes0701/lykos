import SwiftUI

// Some system processes expose only resident pages through ps. Keep the slower
// top snapshot local to the visible dashboard and match both PID and executable.
struct SystemFootprints {
  struct Reading {
    let name: String
    let bytes: Int64
  }
  let sampled: TimeInterval
  private var values: [Int: Reading] = [:]
  // top truncates COMMAND to the kernel's 16-byte name. Bind that short name
  // to the full executable seen before sampling and reject later PID reuse.
  private var capturedAt: TimeInterval?
  init(_ output: String, sampled: TimeInterval, listing: String = "", capturedAt: TimeInterval? = nil) {
    self.capturedAt = capturedAt
    var names = [Int: String]()
    for line in listing.split(separator: "\n") {
      let fields = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
      guard fields.count == 2, let pid = Int(fields[0]) else { continue }
      names[pid] = String(fields[1].split(separator: "/").last ?? fields[1])
    }
    self.sampled = sampled
    for line in output.split(separator: "\n") {
      let fields = line.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
      guard fields.count == 3, let pid = Int(fields[0]), pid > 0,
        let unit = fields[1].last, let factor = Self.units[unit],
        let number = Double(fields[1].dropLast()), number > 0, number < 1_000_000
      else { continue }
      var name = String(fields[2]).trimmingCharacters(in: .whitespaces)
      if name.utf8.count == 16, let full = names[pid], full.hasPrefix(name) {
        name = full
      }
      values[pid] = Reading(name: name, bytes: Int64(number * factor))
    }
  }
  private static let units: [Character: Double] = ["K": 1024, "M": 1_048_576, "G": 1_073_741_824]
  static func started(_ pid: Int) -> TimeInterval? {
    guard let id = Int32(exactly: pid), id > 0 else { return nil }
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, id]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.size
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.size
    else { return nil }
    let start = info.kp_proc.p_un.__p_starttime
    return Double(start.tv_sec) + Double(start.tv_usec) / 1e6
  }
  func bytes(pid: Int, executable: String, started: (Int) -> TimeInterval? = Self.started) -> Int64? {
    guard let reading = values[pid], reading.name == executable else { return nil }
    if let capturedAt {
      guard let birth = started(pid), birth > 0, birth <= capturedAt else { return nil }
    }
    return reading.bytes
  }
  static func refresh(_ old: Self?) -> Self {
    let now = ProcessInfo.processInfo.systemUptime
    if let old, now - old.sampled < 30 { return old }
    let capturedAt = Date().timeIntervalSince1970
    let listing = command("/bin/ps", ["-A", "-o", "pid=,comm="])
    let result = command("/usr/bin/top", ["-l", "1", "-stats", "pid,mem,command"])
    return Self(result.0 ? result.1 : "", sampled: now, listing: listing.0 ? listing.1 : "", capturedAt: capturedAt)
  }
}

// top reports a per-process score, not a percentage of system energy.
// Retain only the interval sample, keyed by the identities seen before sampling.
struct ProcessPower {
  private let scores: [ProcessPin: Double]
  fileprivate let sampled: TimeInterval
  // A top interval takes roughly two seconds. Start it before the previous
  // reading expires, and do not restart the sampler on quick tab returns.
  func delayBeforeRead(now: TimeInterval) -> TimeInterval {
    let age = now - sampled
    guard age >= 0, age < 27, !scores.isEmpty else { return 0 }
    return 27 - age
  }
  init(_ output: String, members: [Proc], sampled: TimeInterval) {
    self.sampled = sampled
    var readings = [Int: Double]()
    var headers = 0
    for line in output.split(separator: "\n") {
      let fields = line.split(whereSeparator: { $0.isWhitespace })
      guard fields.count == 2 else { continue }
      if fields[0] == "PID", fields[1] == "POWER" {
        headers += 1
        readings.removeAll(keepingCapacity: true)
        continue
      }
      guard headers >= 2, let pid = Int(fields[0]), pid > 0,
        let score = Double(fields[1]), score.isFinite, score >= 0
      else { continue }
      readings[pid] = score
    }
    var result = [ProcessPin: Double]()
    for row in members {
      if let score = readings[row.id] { result[ProcessPin(row)] = score }
    }
    scores = result
  }
  func score(_ row: Proc, now: TimeInterval) -> Double? {
    guard now >= sampled, now - sampled < 30 else { return nil }
    return scores[ProcessPin(row)]
  }
  static func read(_ members: [Proc]) -> Self {
    let output = command("/usr/bin/top", ["-l", "2", "-s", "1", "-R", "-stats", "pid,power"])
    return Self(
      output.0 ? output.1 : "", members: members, sampled: ProcessInfo.processInfo.systemUptime)
  }
}

struct Proc: Identifiable {
  var id: Int, rss: Int64, cpu: Double, name: String
  var bundlePath: String?
  var ownerAppPID: Int?
  var mainExecutable = false
  var separateFramework: String?
  static func standaloneName(_ executable: String) -> String? {
    ["codex", "claude", "gemini"].contains(executable) ? executable.capitalized : nil
  }
  var standaloneTool = false
  var groupKey: String {
    if let separateFramework { return separateFramework }
    if let ownerAppPID { return "app-\(ownerAppPID)" }
    return bundlePath ?? "pid-\(id)"
  }
  // Helpers can run outside the app bundle (for example an IDE’s Java runtime).
  // Only associate them when the responsible app is in this same snapshot.
  static func attributed(
    _ rows: [Proc], ownPID: Int = Int(getpid()), owner: (Int) -> Int
  ) -> [Proc] {
    let apps = Dictionary(uniqueKeysWithValues: rows.compactMap { row in
      row.bundlePath.map { (row.id, $0) }
    })
    let owners = rows.map { owner($0.id) }
    let roots = Set(
      zip(rows, owners).compactMap { row, pid in
        row.id == pid && apps[pid] != nil ? pid : nil
      })
    // Nested helpers may report themselves as responsible. Only resolve those
    // to a unique main executable in the same outer bundle.
    let mains = Dictionary(
      grouping: rows.filter { $0.mainExecutable && roots.contains($0.id) },
      by: { $0.bundlePath ?? "" })
    // A worker may name the helper even when the helper names the main app.
    // Resolve only a self-reference or a direct link to that unique main.
    var resolved = [Int: Int]()
    for (row, responsible) in zip(rows, owners) where !row.mainExecutable
      && !row.standaloneTool && row.separateFramework == nil {
      if let path = row.bundlePath, let candidates = mains[path], candidates.count == 1,
        responsible == row.id || responsible == candidates[0].id {
        resolved[row.id] = candidates[0].id
      }
    }
    return zip(rows, owners).map { row, responsible in
      let pid = resolved[responsible] ?? responsible
      var copy = row
      guard !copy.standaloneTool, copy.separateFramework == nil else { return copy }
      // Excluding the monitor itself must not swallow separate system services
      // launched on its behalf. Other apps still include their external helpers.
      if pid == ownPID, row.bundlePath == nil { return copy }
      if !row.mainExecutable, let bundle = row.bundlePath, let candidates = mains[bundle],
        candidates.count == 1, pid == row.id || !roots.contains(pid)
      {
        copy.ownerAppPID = candidates[0].id
      } else if roots.contains(pid), row.bundlePath == nil || row.bundlePath == apps[pid] {
        // A separately bundled app launched by another app keeps its own row.
        // Unbundled runtimes and helpers still belong to the responsible app.
        copy.ownerAppPID = pid
      }
      return copy
    }
  }
  var launchTime: UInt64?
  var representativePID: Int?
  var displayPID: Int { representativePID ?? id }
  var executableName: String
  // ps comm supplies the executable only. Never collect the argument list.
  let executablePath: String?
  func matchesSearch(_ query: String) -> Bool {
    name.localizedCaseInsensitiveContains(query)
      || executableName.localizedCaseInsensitiveContains(query)
      || String(id) == query || String(displayPID) == query
  }
  static func nameOrder(_ a: Proc, _ b: Proc) -> Bool {
    let result = a.name.localizedCaseInsensitiveCompare(b.name)
    return result == .orderedSame ? a.displayPID < b.displayPID : result == .orderedAscending
  }
  var milliwatts: Double?
  var powerScore: Double?
  let residentBytes: Int64
  var advancedCPUTime = false
  var metricsAvailable = true
  var secondaryName: String? {
    let nestedApp = ownerAppPID == id
      && executablePath?.hasSuffix(".app/Contents/MacOS/" + executableName) == true
    guard mainExecutable || nestedApp || executableName.hasSuffix("_Extension"),
      name.trimmingCharacters(in: .controlCharacters).caseInsensitiveCompare(
        executableName.replacingOccurrences(of: "_", with: " ")) != .orderedSame,
      !name.lowercased().hasSuffix(" " + executableName.lowercased()),
      !(name == "Microsoft Teams" && executableName == "MSTeams")
    else { return nil }
    return executableName
  }
  var accessibleName: String { secondaryName.map { name + ", " + $0 } ?? name }
  mutating func applyAppName(_ localized: String?) {
    if executableName == "netbird" && bundlePath == nil {
      name = "NetBird"
      return
    }
    guard mainExecutable, let localized, !localized.isEmpty else { return }
    switch executableName {
    case "ControlCenter" where localized == "Control Centre": name = "Control Center"
    case "NotificationCenter" where localized == "Notification Centre": name = "Notification Center"
    default: name = localized
    }
  }
  // Keep click targets stationary under the pointer while readings continue to update.
  static func refreshingMetrics(_ ordered: [Proc], from current: [Proc]) -> [Proc] {
    let latest = Dictionary(uniqueKeysWithValues: current.map { (ProcessPin($0), $0) })
    return ordered.map { row in
      var result = row
      guard let sample = latest[ProcessPin(row)] else {
        result.metricsAvailable = false
        result.cpu = 0
        result.rss = 0
        result.powerScore = nil
        result.milliwatts = nil
        return result
      }
      result.metricsAvailable = true
      result.cpu = sample.cpu
      result.rss = sample.rss
      result.powerScore = sample.powerScore
      result.milliwatts = sample.milliwatts
      return result
    }
  }
  // Rank memory after grouping. Test activity before rounding for display:
  // even a sub-0.05% burst appears for its sample, then drops on the next idle one.
  static func dashboardRows(_ rows: [Proc], ownPID: Int = Int(getpid())) -> Set<Int> {
    let others = rows.filter { $0.id != ownPID }
    var ids = Set(others.sorted(by: largestFirst).prefix(100).map(\.id))
    for row in others where row.cpu > 0 || row.advancedCPUTime { ids.insert(row.id) }
    return ids
  }
  struct Counter {
    let start: UInt64
    let energy: Int64
    var cpuTicks: UInt64 = 0
    var sampledAt: TimeInterval?
    func elapsed(since prior: Counter?, fallback: Double) -> Double {
      guard let old = prior?.sampledAt, let sampledAt else { return fallback }
      return sampledAt - old
    }
    static let secondsPerTick: Double = {
      var timebase = mach_timebase_info_data_t()
      mach_timebase_info(&timebase)
      return Double(timebase.numer) / Double(timebase.denom) / 1e9
    }()
    func utilization(since old: Counter?, seconds: Double) -> Double? {
      guard let old, old.start == start, cpuTicks >= old.cpuTicks, seconds > 0 else { return nil }
      return Double(cpuTicks - old.cpuTicks) * Self.secondsPerTick * 100 / seconds
    }
    func power(since previous: Counter?, seconds: Double) -> Double? {
      guard let previous, previous.start == start, energy >= previous.energy, seconds > 0 else {
        return nil
      }
      return Double(energy - previous.energy) / seconds / 1_000_000
    }
  }
  init?(_ line: Substring) { self.init(line, fallback: nil) }
  init?(_ line: Substring, fallback: SystemFootprints?) {
    let fields = line.split(maxSplits: 3, whereSeparator: { $0.isWhitespace })
    guard fields.count == 4, let pid = Int(fields[0]), let ram = Int64(fields[1]),
      let usage = Double(fields[2])
    else { return nil }
    residentBytes = ram * 1024
    id = pid
    let physical = processMemory(Int32(pid))
    cpu = usage
    var path = String(fields[3]).trimmingCharacters(in: .whitespaces)
    if path.hasPrefix("Contents/") {
      var buffer = [CChar](repeating: 0, count: 4096)
      if trafficExecutable(Int32(pid), &buffer, 4096) != 0 {
        let full = String(cString: buffer)
        if full.hasSuffix(".app/" + path) { path = full }
      }
    }
    executablePath = path.hasPrefix("/") ? path : nil
    executableName = URL(fileURLWithPath: path).lastPathComponent
    rss =
      physical > 0
      ? physical : (fallback?.bytes(pid: pid, executable: executableName) ?? residentBytes)
    if let range = path.range(of: ".app/") {
      let bundle = String(path[..<range.lowerBound]) + ".app"
      bundlePath = bundle
      mainExecutable = path == bundle + "/Contents/MacOS/" + executableName
      if let marker = path.range(of: ".framework/Versions/") {
        let base = String(path[..<marker.upperBound])
        if let version = path[marker.upperBound...].split(separator: "/").first,
          version.first?.isNumber == true,
          let current = try? fm.destinationOfSymbolicLink(atPath: base + "Current"),
          URL(fileURLWithPath: current).lastPathComponent != String(version)
        {
          separateFramework = base + version
        }
      }
      name = URL(fileURLWithPath: bundle).deletingPathExtension().lastPathComponent
      if path.contains(".appex/Contents/MacOS/"),
        executableName.localizedCaseInsensitiveContains("widget")
      {
        // A widget may run without the containing application. Preserve the full
        // executable name for search and only shorten the visible process label.
        var short = [CChar](repeating: 0, count: 64)
        name =
          processShortName(Int32(pid), &short, 64) != 0
          ? (String(validatingUTF8: short) ?? executableName) : executableName
      }
    } else {
      name = URL(fileURLWithPath: path).lastPathComponent
      if Self.standaloneName(executableName) != nil {
        standaloneTool = true
        name = executableName.capitalized
      }
    }
  }
  static func largestFirst(_ a: Proc, _ b: Proc) -> Bool {
    a.rss == b.rss ? a.id < b.id : a.rss > b.rss
  }
  static func grouped(_ processes: [Proc]) -> [Proc] {
    Dictionary(grouping: processes, by: \.groupKey).values.compactMap { members in
      guard
        var main = members.first(where: { $0.id == $0.ownerAppPID })
          ?? members.min(by: { $0.id < $1.id })
      else { return nil }
      // Keep the owner identity for grouping. Display the largest member in the inspector.
      main.representativePID =
        main.ownerAppPID == main.id ? main.id : members.sorted(by: Proc.largestFirst).first?.id
      for item in members where item.id != main.id {
        main.rss += item.rss
        main.cpu += item.cpu
        main.advancedCPUTime = main.advancedCPUTime || item.advancedCPUTime
        if let score = item.powerScore { main.powerScore = (main.powerScore ?? 0) + score }
        if let extra = item.milliwatts { main.milliwatts = (main.milliwatts ?? 0) + extra }
      }
      return main
    }
  }
}
struct ProcessInspection: Identifiable {
  let group: Proc
  let members: [Proc]
  var id: Int { group.id }
  init(group: Proc, snapshot: [Proc]) {
    self.group = group
    members = snapshot.filter { $0.groupKey == group.groupKey }.sorted(by: Proc.largestFirst)
  }
}
enum MetricStream: Int32 { case label, panel, dashboard, diagnostic }

struct Sample {
  var link = NetworkLink()
  var immediateFree: Int64 = 0
  var appMemory: Int64 { max(0, memory.anonymous - memory.purgeable) }
  var sensors = SensorValues()
  var memory = MemoryDetails()
  var transfer = Traffic()
  var batteryCondition = BatteryCondition()
  var driveFailing = false
  var highDiskActivity = false
  var diskIO = DiskTraffic()
  var diskTime: TimeInterval = 0
  var cores = [Double]()
  var gpuCores = 0
  var model = "Mac"
  static func number(_ name: String) -> Int {
    var value: Int32 = 0
    var len = 4
    return sysctlbyname(name, &value, &len, nil, 0) == 0 ? Int(value) : 0
  }
  static let buildNumber: String = {
    var bytes = [CChar](repeating: 0, count: 128)
    var count = bytes.count
    return sysctlbyname("kern.osversion", &bytes, &count, nil, 0) == 0
      ? String(cString: bytes) : "—"
  }()
  static let efficiencyCores = number("hw.perflevel1.logicalcpu")
  var uptimeSeconds: TimeInterval = 0
  var uptime: Int { Int(uptimeSeconds) }
  var swap: Int64 = 0
  var chip = "Mac"
  var loads = [Double]()
  var load: Double { loads.first ?? 0 }
  var pressure = 1

  var cpu = 0.0, gpu: Double?, ram = 0.0, free: Int64 = 0, capacity: Int64 = 0, net: UInt64 = 0,
    time = Date(), power = "—", processes = [Proc]()
  var members = [Proc]()
  var dashboardIDs = Set<Int>()
  var processTimes = [ProcessPin: String]()
  var counters = [Int: Proc.Counter]()
  // A power interval can finish between two process snapshots. Merge only
  // verified member identities and keep the current row order and labels.
  mutating func applyPower(_ power: ProcessPower, now: TimeInterval) {
    var totals = [String: Double]()
    for index in members.indices {
      let score = power.score(members[index], now: now)
      members[index].powerScore = score
      if let score { totals[members[index].groupKey, default: 0] += score }
    }
    for index in processes.indices {
      processes[index].powerScore = totals[processes[index].groupKey]
    }
  }
  static func hardware(_ stream: MetricStream) -> Sample {
    var s = Sample()
    s.cpu = cpuUsage(stream.rawValue)
    var readings = [Double](repeating: 0, count: 256)
    let n = coreUsage(&readings, 256, stream.rawValue)
    s.cores = Array(readings.prefix(Int(n)))
    s.sensors = readSensors()
    s.batteryCondition = BatteryCondition.read()
    s.uptimeSeconds = StatusReading.bootUptime()
    var swap = xsw_usage()
    var len = MemoryLayout<xsw_usage>.size
    if sysctlbyname("vm.swapusage", &swap, &len, nil, 0) == 0 { s.swap = Int64(swap.xsu_used) }
    var pressure: Int32 = 0
    len = 4
    if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &len, nil, 0) == 0 {
      s.pressure = Int(pressure)
    }
    var chip = [CChar](repeating: 0, count: 128)
    len = 128
    if sysctlbyname("machdep.cpu.brand_string", &chip, &len, nil, 0) == 0 {
      s.chip = String(cString: chip).replacingOccurrences(of: "Apple ", with: "")
    }
    len = 128
    if sysctlbyname("hw.model", &chip, &len, nil, 0) == 0 { s.model = String(cString: chip) }
    var loads = [Double](repeating: 0, count: 3)
    let loadCount = getloadavg(&loads, 3)
    s.loads = Array(loads.prefix(max(0, Int(loadCount))))
    s.memory = memoryDetails()
    s.ram = Double(s.appMemory + s.memory.wired + s.memory.compressed)
    s.link = NetworkLink.read()
    s.diskIO = diskTraffic()
    s.diskTime = ProcessInfo.processInfo.systemUptime
    s.transfer = traffic()
    s.net = s.transfer.received + s.transfer.sent
    let disk = StorageReading.read()
    s.free = disk.available
    s.capacity = disk.capacity
    s.immediateFree = disk.immediate
    let gpu = GPUReading.read()
    s.gpu = gpu.usage
    s.gpuCores = gpu.cores
    return s
  }

  static func read(
    previous: [Int: Proc.Counter] = [:], since: Date? = nil, fallback: SystemFootprints? = nil,
    previousTimes: [ProcessPin: String] = [:], powerSample: ProcessPower? = nil
  ) -> Sample {
    var s = hardware(.diagnostic)
    s.driveFailing = DriveCondition.readFailure()
    let battery = command("/usr/bin/pmset", ["-g", "batt"]).1
    s.power = battery.split(separator: "'").dropFirst().first.map(String.init) ?? "—"
    if let r = battery.range(of: "[0-9]+%", options: .regularExpression) {
      s.power = String(battery[r]) + " · " + s.power
    }
    s.copyProcesses(from: processList(previous: previous, since: since, fallback: fallback,
      previousTimes: previousTimes, powerSample: powerSample))
    return s
  }

  mutating func copyProcesses(from other: Sample) {
    processes = other.processes
    members = other.members
    dashboardIDs = other.dashboardIDs
    processTimes = other.processTimes
    counters = other.counters
  }

  static func processList(previous: [Int: Proc.Counter], since: Date?, fallback: SystemFootprints?,
    previousTimes: [ProcessPin: String], powerSample: ProcessPower? = nil) -> Sample {
    var s = Sample()
    // ps also reports cumulative CPU time for services with no readable rusage counters.
    // Compare the original field to avoid parsing locale-specific time formats.
    var observed = [Int: String]()
    var processes = command("/bin/ps", ["-A", "-o", "time=,pid=,rss=,%cpu=,comm="]).1.split(
      separator: "\n"
    ).compactMap { line -> Proc? in
      let fields = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
      guard fields.count == 2, let row = Proc(fields[1], fallback: fallback) else { return nil }
      observed[row.id] = String(fields[0])
      return row
    }
    let seconds = s.time.timeIntervalSince(since ?? s.time)
    for index in processes.indices {
      let pid = processes[index].id
      var start: UInt64 = 0
      var ticks: UInt64 = 0
      let energy = processSample(Int32(pid), &start, &ticks)
      if energy >= 0 {
        let counter = Proc.Counter(start: start, energy: energy, cpuTicks: ticks,
          sampledAt: ProcessInfo.processInfo.systemUptime)
        let duration = counter.elapsed(since: previous[pid], fallback: seconds)
        if let usage = counter.utilization(since: previous[pid], seconds: duration) {
          processes[index].cpu = usage
        }
        s.counters[pid] = counter
        processes[index].launchTime = start
        processes[index].milliwatts = counter.power(since: previous[pid], seconds: duration)
      }
    }
    processes = Proc.attributed(processes) { Int(responsibleApp(Int32($0))) }
    let now = ProcessInfo.processInfo.systemUptime
    for index in processes.indices {
      processes[index].powerScore = powerSample?.score(processes[index], now: now)
      let key = ProcessPin(processes[index])
      guard let current = observed[key.pid] else { continue }
      s.processTimes[key] = current
      if let previousTime = previousTimes[key] {
        processes[index].advancedCPUTime = previousTime != current
      }
    }
    s.members = processes
    var appNames = [Int: String]()
    for app in NSWorkspace.shared.runningApplications {
      appNames[Int(app.processIdentifier)] = app.localizedName
    }
    s.processes = Proc.grouped(processes).map { group in
      var row = group
      if row.ownerAppPID == nil, !row.mainExecutable, let path = row.bundlePath,
        path.hasPrefix("/Applications/"), row.name == URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
        let display = Bundle(path: path)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
        !display.isEmpty {
        row.name = display
      }
      row.applyAppName(appNames[row.id])
      return row
    }
    return s
  }
}
// Serialize expensive process enumeration and reuse it across simultaneous views.
// No periodic work runs in this actor when both views are closed.
actor ProcessFeed {
  static let shared = ProcessFeed()
  private var last: Sample?
  private var footprints: SystemFootprints?

  func read() -> Sample {
    if let last, Self.reusable(last.time, now: Date()) { return last }
    footprints = SystemFootprints.refresh(footprints)
    let recent = last.flatMap { DashboardCache.fresh($0.time, now: Date()) ? $0 : nil }
    var result = Sample.processList(previous: recent?.counters ?? [:], since: recent?.time,
      fallback: footprints, previousTimes: recent?.processTimes ?? [:])
    result.dashboardIDs = Proc.dashboardRows(result.processes)
    last = result
    return result
  }

  static func reusable(_ sampled: Date, now: Date) -> Bool {
    let elapsed = now.timeIntervalSince(sampled)
    return elapsed >= 0 && elapsed < 1.8
  }
}

// Reuse the same physical interval when Status and the compact panel are visible.
// Process lists and actions stay local to the receiving view.
actor HardwareFeed {
  static let shared = HardwareFeed()
  private var last: (Sample, TimeInterval)?
  private var driveReading: (failed: Bool, time: TimeInterval)?
  private var checkingDrive = false
  private func refreshDrive() async {
    let failed = await Task.detached(priority: .utility) { DriveCondition.readFailure() }.value
    driveReading = (failed, ProcessInfo.processInfo.systemUptime)
    checkingDrive = false
  }
  static func reusable(age: TimeInterval) -> Bool { (0..<0.75).contains(age) }
  func read() -> Sample {
    let now = ProcessInfo.processInfo.systemUptime
    if let last, Self.reusable(age: now - last.1) { return last.0 }
    // Keep the subprocess off the dashboard's sampling path.
    if !checkingDrive && (driveReading.map { now - $0.time >= 300 } ?? true) {
      checkingDrive = true
      Task { await refreshDrive() }
    }
    var sample = Sample.hardware(.dashboard)
    sample.driveFailing = driveReading?.failed == true
    if let previous = last?.0 {
      sample.highDiskActivity = StatusReading.highDiskActivity(
        from: previous.diskIO, to: sample.diskIO, elapsed: sample.diskTime - previous.diskTime)
    }
    last = (sample, now)
    return sample
  }
}

// Energy and frequency probes can take hundreds of milliseconds. Run them
// during the interval between frames and share the result between windows.
actor ChipFeed {
  static let shared = ChipFeed()
  private var previous: (ChipEnergy, TimeInterval, ChipClocks)?
  private var reading = (ChipPower(), ClockReadout())

  func read(chip: String) -> (ChipPower, ClockReadout) {
    let now = ProcessInfo.processInfo.systemUptime
    if let previous, now - previous.1 < 0.75 { return reading }
    let energy = chipEnergy()
    let instant = ProcessInfo.processInfo.systemUptime
    let clocks = chip == "M2" ? chipClocks() : ChipClocks()
    if let previous, instant - previous.1 <= 15 {
      reading = (ChipPower.delta(energy, previous.0, instant - previous.1),
        ClockReadout.delta(clocks, previous.2))
    } else {
      reading = (ChipPower(), ClockReadout())
    }
    previous = (energy, instant, clocks)
    return reading
  }
}

struct Metric: View {
  let title: String, value: String, detail: String, history: [Double], tint: Color
  var badge: String = ""
  var note: String = ""
  var secondary: [Double] = []
  var spokenReading: String {
    [
      title == "MEMORY" ? "Memory" : title, value.replacingOccurrences(of: "%", with: " %"), badge,
      detail,
    ]
    .filter { !$0.isEmpty }.joined(separator: ", ")
  }
  var iconTint: Color {
    switch title {
    case "CPU": Color(rgb: 0x5dbca6)
    case "FREE SPACE": Color(rgb: 0x82b9e4)
    case "THERMAL": Color(rgb: 0x65cbb6)
    case "FAN": Color(rgb: 0xe0b16d)
    default: tint
    }
  }
  @ViewBuilder var body: some View {
    if title == "CPU" || title == "GPU" || title == "MEMORY" {
      card.accessibilityRepresentation { Text(verbatim: spokenReading) }
    } else {
      card
    }
  }
  private var card: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 7) {
        Image(
          systemName: [
            "CPU": "cpu", "GPU": "display", "MEMORY": "memorychip", "FREE SPACE": "internaldrive",
            "NETWORK": "globe", "FAN": "fan", "THERMAL": "thermometer.medium",
          ][title] ?? "sun.max"
        ).foregroundStyle(iconTint)
        Text(localized(title)).tracking(0.78).foregroundStyle(
          title == "HEALTH" ? tint : Color.white.opacity(0.83))
        Spacer()
        if !badge.isEmpty {
          Text(localized(badge)).foregroundStyle(
            badge == "Pressure high" ? Color(rgb: 0xeac682) : Color.white.opacity(0.82)
          ).padding(.horizontal, 5).padding(.vertical, 2).background(
            .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
        }
      }.font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.83))
      Spacer()
      Readout(title: title, value: value)
      Spacer()
      if !note.isEmpty {
        Text(note).font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(
          .white.opacity(0.8)
        ).padding(.trailing, 94)
      } else if title == "CPU" {
        GeometryReader { g in
          HStack(alignment: .bottom, spacing: 2) {
            ForEach(history.indices, id: \.self) { i in
              RoundedRectangle(cornerRadius: 1.5).fill(
                (i < Sample.efficiencyCores ? Color(rgb: 0x319ee6) : Color(rgb: 0x38ae87)).gradient
              ).opacity(0.85)
                .frame(height: max(1, g.size.height * history[i] / 100)).help(
                  "Core \(i+1) · \(Int(history[i]))%")
            }
          }.frame(height: g.size.height, alignment: .bottom)
        }.frame(height: 34)
      } else if title == "FAN" {
        SessionControls(session: .fan, wifi: false)
      } else if history.count == 1 && ["FREE SPACE", "THERMAL"].contains(title) {
        GeometryReader { geometry in
          Capsule().fill(title == "THERMAL" ? tint.opacity(0.14) : .white.opacity(0.11)).overlay(
            alignment: .leading
          ) {
            Capsule().fill(tint.opacity(0.86)).frame(
              width: geometry.size.width * min(1, max(0, history[0] / 100)))
          }
        }.frame(height: 8).padding(.top, 25)
      } else {
        ZStack {
          StatusLine(values: history, tint: tint, samples: 40)
          if !secondary.isEmpty {
            StatusLine(values: secondary, tint: Color(rgb: 0x35b8a1), samples: 40)
          }
        }.frame(height: 34)
      }
      Spacer()
      Text(detail).font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(
        .white.opacity(0.76))
    }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 15)
    .frame(maxWidth: .infinity).background(
      .white.opacity(0.041), in: RoundedRectangle(cornerRadius: 14)
    ).overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.034)))
  }
}
// Window-scoped only. Sampling stops when the tab closes. Never restore menus,
// selections or process actions from an older snapshot.
final class DashboardCache: ObservableObject {
  struct Snapshot {
    var sample: Sample
    let histories: [[Double]]
    let downHistory: [Double], upHistory: [Double]
    let diskRead: String, diskWrite: String
    let peaks: [(Date, Double)]
    var watts: ChipPower, clocks: ClockReadout
  }
  // A dashboard on another display can be visible while another app has focus.
  // The anchor belongs to this window only and must not retain its view tree.
  weak var anchor: NSView?
  @MainActor var shouldThrottle: Bool {
    guard let window = anchor?.window else { return false }
    return Self.shouldThrottle(visible: window.isVisible, minimized: window.isMiniaturized,
      exposed: window.occlusionState.contains(.visible))
  }
  static func shouldThrottle(visible: Bool, minimized: Bool, exposed: Bool) -> Bool {
    !visible || minimized || !exposed
  }
  var last: Snapshot?
  // The power sampler finishes between dashboard refreshes. Keep its latest interval
  // across tab switches. ProcessPower checks both sample age and process identity.
  var processPower: ProcessPower?
  static func fresh(_ sampled: Date, now: Date) -> Bool {
    let age = now.timeIntervalSince(sampled)
    return age >= 0 && age < 15
  }
  func recent() -> Snapshot? {
    guard let last, Self.fresh(last.sample.time, now: Date()) else { return nil }
    return last
  }
}
private struct DashboardAnchor: NSViewRepresentable {
  let cache: DashboardCache
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    cache.anchor = view
    return view
  }
  func updateNSView(_ view: NSView, context: Context) { cache.anchor = view }
}

struct Dashboard: View {
  let bannerVisible: Bool
  let cache: DashboardCache
  @State private var ready = false
  init(bannerVisible: Bool, cache: DashboardCache, inspected: Binding<ProcessInspection?>) {
    _inspected = inspected
    self.bannerVisible = bannerVisible
    self.cache = cache
    if let snapshot = cache.recent() {
      _ready = State(initialValue: true)
      var restored = snapshot.sample
      if let power = cache.processPower {
        restored.applyPower(power, now: ProcessInfo.processInfo.systemUptime)
      }
      _s = State(initialValue: restored)
      _histories = State(initialValue: snapshot.histories)
      _downHistory = State(initialValue: snapshot.downHistory)
      _upHistory = State(initialValue: snapshot.upHistory)
      _down = State(initialValue: Int64(snapshot.downHistory.last ?? 0))
      _up = State(initialValue: Int64(snapshot.upHistory.last ?? 0))
      _diskRead = State(initialValue: snapshot.diskRead)
      _diskWrite = State(initialValue: snapshot.diskWrite)
      _peaks = State(initialValue: snapshot.peaks)
      _watts = State(initialValue: snapshot.watts)
      _clocks = State(initialValue: snapshot.clocks)
    }
  }
  @State private var watts = ChipPower()
  @State private var clocks = ClockReadout()
  @State private var held: Sample?
  @State private var pins = Set<ProcessPin>()
  @State private var hoveredProcess: ProcessPin?
  @State private var openActions: ProcessPin?
  @State private var contextTarget: ProcessMenuTarget?
  @State private var quitRequest: ProcessQuitRequest?
  @State private var quitFailed = false
  @SessionSetting("allStatusProcesses") private var includeAll = false
  var visible: [Proc] {
    let matchedHelpers =
      filter.isEmpty
      ? Set<String>()
      : Set(
        (held ?? s).members.compactMap { member in
          member.executableName.localizedCaseInsensitiveContains(filter)
            || String(member.id) == filter
            ? member.groupKey : nil
        })
    let snapshot = held ?? s
    return snapshot.processes.filter { row in
      if !includeAll && row.id == Int(getpid()) { return false }
      if filter.isEmpty {
        return includeAll || snapshot.dashboardIDs.contains(row.id)
          || pins.contains(ProcessPin(row))
      }
      return matchedHelpers.contains(row.groupKey)
        || row.matchesSearch(filter)
    }
  }
  @ObservedObject private var cooling = ControlSession.fan
  @State var s = Sample()
  @State var histories = [[Double]](repeating: [], count: 5)
  @State var rate: Int64 = 0
  @State var sort = "MEM"
  @State var filter = ""
  @State var showHealth = false
  @Binding private var inspected: ProcessInspection?
  func inspect(_ process: Proc) {
    inspected = ProcessInspection(group: process, snapshot: (held ?? s).members)
  }
  @State private var showCPU = false
  @State private var showGPU = false
  @State private var showPressure = false
  @State private var showSpeeds = false
  @State var showMemory = false
  @State var showSensors = false
  @State var showNetwork = false
  @State var showStorage = false
  @SessionSetting("networkUpload") var upload = false
  @State private var diskRead = ""
  @State private var diskWrite = ""
  var diskRate: String { diskRead.isEmpty ? "" : "Read " + diskRead + " · Write " + diskWrite }
  @State private var opened = Date()
  @State var down: Int64 = 0
  @State var up: Int64 = 0
  @State var upHistory = [Double]()
  @State var downHistory = [Double]()
  var networkHistory: [Double] { upload ? upHistory : downHistory }
  var cpuDetails: some View {
    let peak = s.sensors.cpuMax > 0 ? "    Max " + degrees(s.sensors.cpuMax) + "C" : ""
    return StatusDetail(rows: [
      ("CPU Temperature", s.sensors.cpu > 0 ? degrees(s.sensors.cpu) + "C" + peak : "—"),
      ("CPU Power", StatusReading.detailPower(watts.cpu)),
      ("Performance Core Frequency", clocks.performanceValue),
      ("Efficiency Core Frequency", clocks.efficiencyValue),
      ("Load Average", StatusReading.loadAverages(s.loads)),
    ])
  }
  var gpuDetails: some View {
    StatusDetail(rows: [
      ("GPU Temperature", s.sensors.gpu > 0 ? degrees(s.sensors.gpu) + "C" : "—"),
      ("GPU Power", StatusReading.detailPower(watts.gpu)),
      ("GPU Frequency", clocks.gpuValue),
    ])
  }
  var pressureDetails: some View {
    StatusDetail(rows: [
      ("App Memory", StatusReading.panelMemory(s.appMemory)),
      ("Wired Memory", StatusReading.panelMemory(s.memory.wired)),
      ("Compressed", StatusReading.panelMemory(s.memory.compressed)),
      ("Memory Power", StatusReading.detailPower(watts.dram)),
    ])
  }
  var memoryHelp: String { StatusReading.memoryHelp(s, dram: watts.dram) }
  var memoryDetailsPanel: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Memory").font(.headline)
        Spacer()
        Button {
          showMemory = false
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }.buttonStyle(.plain).accessibilityLabel("Close memory details")
          .keyboardShortcut(.cancelAction)
      }
      Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 8) {
        GridRow {
          Text("App Memory")
          Text(StatusReading.panelMemory(s.appMemory))
        }
        GridRow {
          Text("Active")
          Text(StatusReading.panelMemory(s.memory.active))
        }
        GridRow {
          Text("Wired")
          Text(StatusReading.panelMemory(s.memory.wired))
        }
        GridRow {
          Text("Compressed")
          Text(StatusReading.panelMemory(s.memory.compressed))
        }
        GridRow {
          Text("Inactive")
          Text(StatusReading.panelMemory(s.memory.inactive))
        }
        GridRow {
          Text("Free")
          Text(StatusReading.panelMemory(s.memory.freePages))
        }
        Divider()
        GridRow {
          Text("Swap used")
          Text(StatusReading.panelMemory(s.swap))
        }
        if let dram = watts.dram {
          GridRow {
            Text("DRAM power")
            Text(ChipPower.label(dram))
          }
        }
        GridRow {
          Text("Memory pressure")
          Text(localized(s.pressure == 1 ? "Normal" : s.pressure == 2 ? "Warning" : "Critical"))
        }
      }.monospacedDigit()
    }.padding(20)
  }
  @State var peaks = [(Date, Double)]()
  @State var descending = true
  @State var search = false
  private func endSearch() {
    focus = false
    filter = ""
    search = false
  }
  @FocusState var focus: Bool
  var healthDetails: some View {
    let v = info.operatingSystemVersion
    return StatusDetail(
      rows: [
        ("Chip", s.chip.hasPrefix("M") && s.chip != "Mac" ? "Apple " + s.chip : s.chip),
        ("CPU Cores", String(s.cores.count)),
        ("GPU Cores", s.gpuCores > 0 ? String(s.gpuCores) : "—"),
        ("Memory", "\(info.physicalMemory >> 30) GB"),
        // Reserve this row before the first energy interval arrives. Adding a
        // GridRow while AppKit presents the popover can trigger nested resizing.
        ("Neural Engine Power", watts.ane.map { String(format: "%.2f W", $0) } ?? "—"),
        (
          "macOS",
          "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
            + " (" + Sample.buildNumber + ")"
        ),
        ("Model Identifier", s.model), ("Uptime", StatusReading.uptime(s.uptime)),
      ]).accessibilityElement(children: .contain).accessibilityLabel(localized("This Mac"))
  }
  let info = ProcessInfo.processInfo
  var thermal: String {
    switch info.thermalState {
    case .nominal: return "Normal"
    case .fair: return "Fair"
    case .serious: return "Serious"
    default: return "Critical"
    }
  }
  var sorted: [Proc] {
    let order = visible.sorted { a, b in
      switch sort {
      case "PWR": return (a.powerScore ?? -1) > (b.powerScore ?? -1)
      case "PID": return a.displayPID > b.displayPID
      case "NAME": return Proc.nameOrder(b, a)
      case "% CPU": return a.cpu > b.cpu
      default: return a.rss > b.rss
      }
    }
    let rows = ProcessPin.ordered(descending ? order : Array(order.reversed()), pins: pins)
    return held == nil ? rows : Proc.refreshingMetrics(rows, from: s.processes)
  }
  func percent(_ n: Double) -> String { n < 0 ? "—" : String(format: "%.0f%%", n) }
  func degrees(_ x: Double) -> String { x > 0 ? "\(Int(x.rounded()))°" : "—" }
  var cpuInfo: String {
    "\(info.activeProcessorCount) cores · Load avg " + String(format: "%.1f", s.load)
  }
  var gpuInfo: String { s.gpuCores == 0 ? s.chip + " graphics" : "\(s.gpuCores) cores" }
  var health: Int { s.score }
  private func healthCard(width w: CGFloat) -> some View {
    let chip = s.chip
    let rating = StatusReading.healthRating(health)
    let uptime = MonitorText.uptime(s.uptime)
    let note = localized(s.healthNote)
    let description = [localized("HEALTH"), String(health), rating, note, uptime]
      .joined(separator: ", ")
    // The complete card is the button label, so VoiceOver has one stop.
    return Button { showHealth.toggle() } label: {
      Metric(
        title: "HEALTH",
        value: "\(health)  " + rating,
        detail: uptime,
        history: [],
        tint: Color(rgb: health >= 85 ? 0x68ddbd : health >= 65 ? 0xeac682 : 0xf9837e),
        badge: chip,
        note: note
      )
      .overlay(alignment: .trailing) {
        Globe("sun").brightness(0.08).saturation(0.81).hueRotation(.degrees(9))
          .opacity(0.9).frame(width: 87, height: 87)
          .padding(.trailing, 25).offset(
            y: 16
          )
          .allowsHitTesting(false)
      }.frame(width: w)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: description))
    .popover(isPresented: $showHealth,
      attachmentAnchor: .point(UnitPoint(x: 0.92, y: 0.20)), arrowEdge: .bottom) {
      healthDetails
    }
  }
  var summary: some View {
    let cpu = degrees(s.sensors.cpu)
    let gpu = degrees(s.sensors.gpu)
    let fan = s.sensors.maxRPM > 0 ? 100 * s.sensors.rpm / s.sensors.maxRPM : 0
    let used = 100 * (1 - Double(s.free) / Double(max(1, s.capacity)))
    let cpuLoad = StatusReading.loadLabel(histories[0], current: s.cpu)
    let gpuLoad = StatusReading.loadLabel(histories[1], current: s.gpu ?? -1)
    return GeometryReader { g in
      let w = g.size.width * 0.31
      VStack(spacing: 12) {
        HStack(spacing: 12) {
          healthCard(width: w)
          Metric(
            title: "CPU", value: percent(s.cpu),
            detail: cpuLoad
              + " · " + (watts.cpu.map(ChipPower.label) ?? cpuInfo), history: s.cores, tint: .mint,
            badge: cpu + "C"
          ).help(
            cpuLoad + " · " + cpuInfo + "\nGreen: performance cores, blue: efficiency cores"
              + clocks.efficiency
              + clocks.performance
          )
          .statusBadge("CPU details", value: cpu + "C", open: $showCPU) { cpuDetails }
          Metric(
            title: "GPU", value: percent(s.gpu ?? -1),
            detail: gpuLoad + " · "
              + (watts.gpu.map(ChipPower.label) ?? gpuInfo),
            history: histories[1], tint: Color(rgb: 0xe0a366), badge: gpu + "C"
          ).help(gpuLoad + " · " + gpuInfo + clocks.gpu)
            .statusBadge("GPU details", value: gpu + "C", open: $showGPU) { gpuDetails }
          Metric(
            title: "MEMORY", value: percent(100 * s.ram / Double(info.physicalMemory)),
            detail: StatusReading.memoryDetail(used: s.ram, swap: s.swap), history: histories[2],
            tint: Color(rgb: 0xeac682), badge: s.pressure > 1 ? "Pressure high" : "Pressure normal"
          )
          .help(memoryHelp)
          .contextMenu { Button("Memory details") { showMemory = true } }
          .popover(isPresented: $showMemory) { memoryDetailsPanel }
          .statusBadge(
            "Memory details", value: s.pressure > 1 ? "Pressure high" : "Pressure normal",
            open: $showPressure
          ) { pressureDetails }
        }
        HStack(spacing: 12) {
          Metric(
            title: "THERMAL", value: cpu + " CPU    " + gpu + " GPU",
            detail: s.chip + " · 5-min peak " + degrees(peaks.map { $0.1 }.max() ?? 0) + "C",
            history: [s.sensors.cpu], tint: Color(rgb: 0x4bc19d),
            badge: thermal
          ).frame(width: w)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(localized("Thermal state"))
            .accessibilityValue(
              [
                thermal, cpu + "C CPU", gpu + "C GPU",
                "5-min peak " + degrees(peaks.map { $0.1 }.max() ?? 0) + "C",
              ].joined(separator: ", ")
            )
            .statusBadge("Temperature sensors", value: thermal, open: $showSensors) {
              StatusDetail(rows: [
                ("Storage Temperature", degrees(s.sensors.storage) + "C"),
                ("Wi-Fi Temperature", degrees(s.sensors.wifi) + "C"),
              ])
            }
          Metric(
            title: "FREE SPACE", value: String(format: "%.0f GB", Double(s.free) / 1e9),
            detail: StatusReading.storageDetail(
              capacity: s.capacity, free: s.free, rates: diskRate,
              elapsed: s.time.timeIntervalSince(opened)), history: [used],
            tint: used >= 85 ? Color(rgb: 0xf9837e) : Color(rgb: 0xe8bb7d),
            badge: String(format: "%.0f GB", Double(s.capacity) / 1e9)
          )
          .accessibilityElement(
            children: .combine
          ).accessibilityLabel("Free space")
          .accessibilityValue(
            StatusReading.storageDescription(capacity: s.capacity, free: s.free, rates: diskRate)
          )
          .contextMenu { Button("Storage breakdown") { showStorage = true } }
          .statusBadge(
            "Disk activity", value: String(format: "%.0f GB", Double(s.capacity) / 1e9),
            open: $showSpeeds
          ) {
            StatusDetail(rows: [
              ("Read Speed", diskRead.isEmpty ? "—" : diskRead),
              ("Write Speed", diskWrite.isEmpty ? "—" : diskWrite),
            ])
          }
          .popover(isPresented: $showStorage) {
            StatusDetail(rows: [
              ("Used", size(max(0, s.capacity - s.free))), ("Available", size(s.free)),
              ("Immediately free", size(s.immediateFree)),
              ("Reclaimable estimate", size(max(0, s.free - s.immediateFree))),
              ("Capacity", size(s.capacity)), ("Activity", diskRate),
            ], valueWidth: 235)
          }
          Metric(
            title: "NETWORK", value: StatusReading.rate(upload ? up : down),
            detail: (upload ? "Download " : "Upload ") + StatusReading.rate(upload ? down : up),
            history: StatusReading.normalized(downHistory, against: upHistory),
            tint: Color(rgb: 0x3c9fdf), badge: s.link.kind,
            secondary: StatusReading.normalized(upHistory, against: downHistory)
          )
          .contentShape(Rectangle()).onTapGesture { upload.toggle() }
          .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
          .accessibilityAction { upload.toggle() }
          .accessibilityLabel("Network")
          .accessibilityValue(
            (upload ? "Upload " : "Download ") + StatusReading.rate(upload ? up : down) + ", "
              + s.link.kind + (upload ? ", Download " : ", Upload ")
              + StatusReading.rate(upload ? down : up)
          )
          .help("Switch between download and upload")
          .contextMenu {
            Button(localized("Network & Speed Test")) { NetworkWindow.shared.show() }
          }
          .overlay(alignment: .topTrailing) {
            Button {
              showNetwork.toggle()
            } label: {
              Color.clear.frame(width: 85, height: 36).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(localized("Network details")).help(localized("Network details"))
              .padding(6).popover(
                isPresented: $showNetwork
              ) {
                StatusDetail(rows: [
                  ("Link", s.link.kind), ("Interface", s.link.device), ("IPv4", s.link.ipv4),
                  ("Speed", s.link.speed), ("Signal", s.link.signal), ("Proxy", s.link.proxy),
                ], valueWidth: 170)
              }
          }
          .overlay(alignment: .bottomTrailing) {
            SessionControls(session: .wifi, wifi: true).padding(.trailing, 10).padding(.bottom, 9)
          }
          Metric(
            title: "FAN", value: s.sensors.rpm > 0 ? Int(s.sensors.rpm).formatted() + " RPM" : "—",
            detail: cooling.status.isEmpty ? localized("Managed by macOS") : cooling.status, history: [fan],
            tint: .orange,
            badge: fan > 0 ? "Speed " + percent(fan) : "Auto")
        }
      }
    }.frame(height: 344)
  }
  private func processLabel(_ p: Proc) -> some View {
    HStack(spacing: 8) {
      Group {
        if let bundle = p.bundlePath {
          Image(nsImage: NSWorkspace.shared.icon(forFile: bundle)).resizable().frame(
            width: 19, height: 19)
        } else if let icon = NSRunningApplication(processIdentifier: pid_t(p.id))?.icon {
          Image(nsImage: icon).resizable().frame(width: 19, height: 19)
        } else {
          Image(systemName: "gearshape.fill").resizable().scaledToFit()
            .foregroundStyle(.white.opacity(0.74)).padding(2)
            .frame(width: 16, height: 16).background(.white.opacity(0.23), in: RoundedRectangle(cornerRadius: 4))
        }
      }.frame(width: 19, height: 19)
      HStack(spacing: 7) {
        Text(p.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).layoutPriority(1)
        if let secondary = p.secondaryName {
          Text(secondary).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      Spacer()
      Text(p.metricsAvailable ? StatusReading.memory(p.rss) : "—").foregroundStyle(.white.opacity(0.84)).lineLimit(1).frame(
        width: 104, alignment: .trailing)
      HStack(spacing: 4) {
        Capsule().fill(.white.opacity(0.09)).frame(width: 48, height: 6).overlay(
          alignment: .leading
        ) {
          Capsule().fill(
            p.cpu >= 100
              ? Color(rgb: 0xef7974)
              : p.cpu >= 40 ? Color(rgb: 0xeac682).opacity(0.85) : Color.white.opacity(0.55)
          ).frame(width: p.cpu > 0 ? max(1, 48 * min(1, p.cpu / 100)) : 0, height: 6)
        }
        Text(p.metricsAvailable ? String(format: "%.1f", p.cpu) : "—").foregroundStyle(
          p.cpu >= 100 ? Color(rgb: 0xef7974) : p.cpu >= 40 ? Color(rgb: 0xeac682) : Color.white.opacity(0.78)
        ).frame(width: 49, alignment: .trailing)
      }.frame(width: 159, alignment: .trailing)
      Text(p.powerScore.map { String(format: "%.1f", $0) } ?? "—")
        .foregroundStyle((p.powerScore ?? 0) >= 100 ? Color(rgb: 0xeac682) : Color.white.opacity(0.78))
        .frame(
          width: 108, alignment: .trailing
        ).help(
          p.milliwatts.map { String(format: "%.1f mW", $0) }
            ?? (p.powerScore == nil ? "Power unavailable" : "macOS process power score"))
      Text(String(p.displayPID)).foregroundStyle(.white.opacity(0.78)).frame(width: 110, alignment: .trailing)
    }.contentShape(Rectangle())
  }
  private func processRow(_ p: Proc) -> some View {
    let identity = ProcessPin(p)
    let pinned = pins.contains(identity)
    let powerLabel = p.powerScore.map { String(format: ", Power score %.1f", $0) } ?? ""
    let value = p.metricsAvailable ? String(format: "CPU %.1f, MEM ", p.cpu) + StatusReading.memory(p.rss) + powerLabel : localized("Unavailable")
    return HStack(spacing: 8) {
      Button {
        inspect(p)
      } label: {
        processLabel(p)
      }.buttonStyle(.plain).help("Why is this running?")
        .accessibilityLabel(p.accessibleName + " PID " + String(p.displayPID) + ",")
        .accessibilityValue(value)
      Button {
        openActions = identity
      } label: {
        Image(systemName: "ellipsis").frame(width: 26, height: 21).contentShape(
          Rectangle())
      }.foregroundStyle(.white.opacity(0.72)).accessibilityLabel(Text(localized(pinned ? "Pinned process actions" : "Process actions")))
        .popover(
          isPresented: Binding(
            get: { openActions == identity }, set: { if !$0 { openActions = nil } }),
          arrowEdge: .bottom
        ) {
          ProcessActions(
            row: p, pinned: pinned,
            pin: {
              if !pins.insert(identity).inserted { pins.remove(identity) }
            }, inspect: { inspect(p) }, confirm: { quitRequest = $0 })
        }
    }.disabled(!p.metricsAvailable).font(.system(size: 11.5, weight: .regular)).monospacedDigit().frame(height: 30)
      .padding(.leading, 22).padding(.trailing, 11)
      .contentShape(Rectangle())
      .onHover { inside in
        if inside { hoveredProcess = identity }
        else if hoveredProcess == identity { hoveredProcess = nil }
      }
      .background {
        if pinned || hoveredProcess == identity || openActions == identity {
          (pinned ? Color.mint.opacity(0.20) : Color.white.opacity(0.075))
        }
      }
      .overlay(alignment: .leading) {
        let tint: Color = pinned ? .mint : p.cpu >= 100 ? Color(rgb: 0xef7974)
          : p.cpu >= 40 ? Color(rgb: 0xeac682) : .white.opacity(0.06)
        Rectangle().fill(tint).frame(width: 3, height: 15).offset(x: 12)
          .allowsHitTesting(false)
      }
  }
  private func rowMenu(_ target: ProcessMenuTarget) -> some View {
    let identity = ProcessPin(target.row)
    return ProcessActions(
      row: target.row, pinned: pins.contains(identity),
      pin: {
        if !pins.insert(identity).inserted { pins.remove(identity) }
      },
      inspect: {
        inspected = ProcessInspection(group: target.row, snapshot: target.members)
      }, confirm: { quitRequest = $0 }, closeMenu: { contextTarget = nil }
    )
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
    .background(
      Button("Dismiss", action: { contextTarget = nil }).keyboardShortcut(.cancelAction).opacity(0)
        .accessibilityHidden(true))
  }
  private var processHeader: some View {
    HStack(spacing: 8) {
      if search {
        HStack(spacing: 10) {
          Image(systemName: "magnifyingglass")
          TextField("Search apps", text: $filter).textFieldStyle(.plain).focused($focus)
            .accessibilityLabel(localized("Search apps")).font(.system(size: 12, weight: .medium)).tracking(0)
            .task {
              try? await Task.sleep(for: .milliseconds(45))
              if !Task.isCancelled && search { focus = true }
            }.onExitCommand { endSearch() }
          Button {
            endSearch()
          } label: {
            Image(systemName: "xmark.circle.fill")
          }.accessibilityLabel("Clear").keyboardShortcut(contextTarget == nil ? .cancelAction : nil)
        }.frame(width: 265).padding(.leading, 1)
      } else {
        Button("NAME (\(visible.count))") {
          descending = sort == "NAME" ? !descending : false
          sort = "NAME"
        }.contextMenu {
          Toggle("Show all processes", isOn: $includeAll)
          Button("Open Activity Monitor") {
            NSWorkspace.shared.open(
              URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
          }
        }.foregroundStyle(sort == "NAME" ? Color.white : Color.white.opacity(0.72))
          .accessibilityValue(sort == "NAME" ? (descending ? "Descending" : "Ascending") : "")
          .help("Sort by name. Right-click to include idle services.")
      }
      Spacer()
      ForEach(["MEM", "% CPU", "PWR", "PID"], id: \.self) { key in
        Button(key) {
          descending = sort == key ? !descending : true
          sort = key
        }.frame(
          width: key == "% CPU" ? 159 : key == "PID" ? 110 : key == "PWR" ? 108 : 104, alignment: .trailing
        ).foregroundStyle(sort == key ? Color.white : Color.white.opacity(0.72))
          .accessibilityValue(sort == key ? (descending ? "Descending" : "Ascending") : "")
          .help(
            key == "% CPU"
              ? "Sort by % CPU\n100% is one fully busy core"
              : key == "PWR"
                ? "Sort by PWR\nmacOS process power score, including helpers" : "Sort by " + key)
      }
      Button {
        if search { focus = true } else { search = true }
      } label: {
        Image(systemName: "magnifyingglass").frame(width: 26).opacity(search ? 0 : 1)
      }.keyboardShortcut("f", modifiers: .command).accessibilityHidden(search)
        .accessibilityLabel(localized("Search apps")).help(
        "Search apps (⌘F)")
    }.font(.system(size: 10.5, weight: .bold)).tracking(0.8).foregroundStyle(.white.opacity(0.76))
  }
  var body: some View {
    Group {
      if ready {
        content
      } else {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.background(DashboardAnchor(cache: cache).allowsHitTesting(false).accessibilityHidden(true))
      .task { await monitor() }
      .task { await refreshProcesses() }
      .task(id: !s.members.isEmpty) {
        guard !s.members.isEmpty else { return }
        while !Task.isCancelled {
          if let power = cache.processPower {
            let delay = power.delayBeforeRead(now: ProcessInfo.processInfo.systemUptime)
            if delay > 0 {
              do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
          }
          let members = s.members
          let result = await Task.detached(priority: .utility) { ProcessPower.read(members) }.value
          guard !Task.isCancelled else { return }
          cache.processPower = result
          s.applyPower(result, now: ProcessInfo.processInfo.systemUptime)
          cache.last?.sample = s
          if result.delayBeforeRead(now: ProcessInfo.processInfo.systemUptime) == 0 {
            // Do not spin when top is unavailable.
            do { try await Task.sleep(for: .seconds(13)) } catch { return }
          }
        }
      }
  }
  private var content: some View {
    VStack(spacing: 12) {
      summary
      VStack(spacing: 0) {
        processHeader.padding(.leading, 23).padding(.trailing, 11).frame(height: 24)
        Rectangle().fill(.white.opacity(0.04)).frame(height: 1)
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(sorted) { p in
              processRow(p).anchorPreference(key: ProcessRowFrames.self, value: .bounds) {
                [ProcessPin(p): $0]
              }
            }
          }.padding(.bottom, bannerVisible ? 55 : 0)
        }.overlayPreferenceValue(ProcessRowFrames.self) { anchors in
          GeometryReader { proxy in
            let frames = anchors.mapValues { proxy[$0] }
            SecondaryClickSurface { point in
              let snapshot = held ?? s
              guard
                let row = snapshot.processes.first(where: {
                  frames[ProcessPin($0)]?.contains(point) == true
                })
              else { return false }
              openActions = nil
              contextTarget = ProcessMenuTarget(row: row, point: point, members: snapshot.members)
              return true
            }
            if let target = contextTarget {
              Color.clear.contentShape(Rectangle()).onTapGesture { contextTarget = nil }
              rowMenu(target)
                .offset(
                  x: min(target.point.x, max(0, proxy.size.width - 198)),
                  y: min(target.point.y, proxy.size.height - (bannerVisible ? 288 : 238)))
            }
          }
        }.onHover { inside in
          held = inside && !s.processes.isEmpty ? s : nil
          if !inside { hoveredProcess = nil }
        }
      }.background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.035)).allowsHitTesting(false))
    }.padding(12).alert(item: $quitRequest) { request in
      Alert(
        title: Text(request.prompt.title),
        message: Text(request.explanation),
        primaryButton: .destructive(Text(request.prompt.action)) {
          guard let app = request.target else {
            quitFailed = true
            return
          }
          if DryRun.preview("Quit app", app.localizedName ?? "Application") { return }
          quitFailed = !(request.forced ? app.forceTerminate() : app.terminate())
        }, secondaryButton: .cancel(Text(localized("Cancel"))))
    }.alert("Could not quit this app. Check Activity Monitor.", isPresented: $quitFailed) {
      Button("OK") {}
    }
  }
  @MainActor private func refreshProcesses() async {
    while !Task.isCancelled {
      let rows = await ProcessFeed.shared.read()
      guard !Task.isCancelled else { return }
      s.copyProcesses(from: rows)
      if let power = cache.processPower {
        s.applyPower(power, now: ProcessInfo.processInfo.systemUptime)
      }
      cache.last?.sample.copyProcesses(from: s)
      if !pins.isEmpty { pins.formIntersection(s.processes.map(ProcessPin.init)) }
      if let target = contextTarget,
        !s.processes.contains(where: { ProcessPin($0) == ProcessPin(target.row) })
      { contextTarget = nil }
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      for _ in 0..<12 {
        if !cache.shouldThrottle { break }
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      }
    }
  }

  @MainActor private func monitor() async {
    var gpuInterval = [Double?]()
    while !Task.isCancelled {
      let gpuPoints = gpuInterval
      var next = await HardwareFeed.shared.read()
      guard !Task.isCancelled else { return }
      next.gpu = GPUReading.mean(gpuPoints + [next.gpu])
      async let points = GPUReading.interval()
      let chip = await ChipFeed.shared.read(chip: next.chip)
      guard !Task.isCancelled else { return }
      // No suspension between changing the power, thermal and CPU readings.
      (watts, clocks) = chip
      next.copyProcesses(from: s)
      let interval = Transfer.physical(from: s.transfer, to: next.transfer,
        elapsed: next.time.timeIntervalSince(s.time))
      rate = Int64(interval?.sum ?? 0)
      let rates = StatusReading.diskRates(
        from: s.diskIO, to: next.diskIO, elapsed: next.diskTime - s.diskTime)
      diskRead = rates?.read ?? ""
      diskWrite = rates?.written ?? ""
      down = Int64(interval?.down ?? 0)
      up = Int64(interval?.up ?? 0)
      downHistory = Array((downHistory + [Double(down)]).suffix(40))
      upHistory = Array((upHistory + [Double(up)]).suffix(40))
      peaks.removeAll { next.time.timeIntervalSince($0.0) > 300 }
      peaks.append((next.time, max(next.sensors.cpu, next.sensors.gpu)))
      s = next
      let values = [
        s.cpu, s.gpu ?? 0, 100 * s.ram / Double(info.physicalMemory),
        100 * (1 - Double(s.free) / Double(max(1, s.capacity))), Double(rate),
      ]
      for i in values.indices {
        histories[i].append(values[i])
        if histories[i].count > 40 { histories[i].removeFirst() }
      }
      MenuController.shared.dashboard = cache
      cache.last = DashboardCache.Snapshot(
        sample: next, histories: histories,
        downHistory: downHistory, upHistory: upHistory, diskRead: diskRead, diskWrite: diskWrite,
        peaks: peaks, watts: watts, clocks: clocks)
      ready = true
      gpuInterval = await points
      for _ in 0..<16 {
        guard !Task.isCancelled else { return }
        if !cache.shouldThrottle { break }
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      }
    }
  }
}
