import Charts
import SwiftUI

@MainActor final class TrafficModel: ObservableObject {
  static let shared = TrafficModel(background: true)
  private let sampler = NetworkSampler()
  private let io = DispatchQueue(label: "local.burrow.network.archive", qos: .utility)
  private let background: Bool
  private var loading: Task<Void, Never>?
  private var revision = 0
  private var summaryTask: Task<Void, Never>?
  @Published private(set) var busy = false
  private var saving = false
  @Published var range = 0 { didSet { update(force: true) } }
  @Published private(set) var points = [Transfer]()
  @Published private(set) var headerRate: Transfer?
  private var interface = Traffic()
  private var totalsBaseline = Traffic()
  private var chartTask: Task<Void, Never>?
  // Chart cadence must not depend on nettop, icon lookup or archive decoding.
  private func startChart() {
    chartTask?.cancel()
    interface = Traffic()
    headerRate = nil
    points = []
    chartTask = Task(priority: .utility) {
      var last = ProcessInfo.processInfo.systemUptime
      while !Task.isCancelled {
        let token = generation
        let sample = await Task.detached(priority: .utility) { traffic() }.value
        guard !Task.isCancelled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if generation == token { updateInterface(sample, elapsed: now - last) }
        last = now
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
    }
  }
  @discardableResult func updateInterface(_ sample: Traffic, elapsed: Double) -> Transfer? {
    defer { interface = sample }
    let bytes = Transfer.interfaceBytes(from: interface, to: sample, elapsed: elapsed)
    headerRate = bytes?.since(Transfer(), seconds: elapsed)
    if elapsed > 3 || headerRate == nil { points = [] }
    if let headerRate { points = Array(points.suffix(59)) + [headerRate] }
    return bytes
  }
  @Published var rows = [(String, Transfer)]()
  @Published var error = ""
  @Published private(set) var accounting = TrafficAccounting()
  private var liveAccounting = TrafficAccounting()
  @Published var retain = false { didSet { if !retain && !visible { stop() } } }
  var icons = [String: NSImage]()
  private var history = [TrafficBucket]()
  @Published private(set) var savesHistory = false
  @Published private(set) var storageError = ""
  private let archive: TrafficArchive
  private var lastSave = 0.0
  private var dirty = false
  init(archive: TrafficArchive = .local, background: Bool = false, now: TimeInterval = Date().timeIntervalSince1970) {
    self.archive = archive
    self.background = background
    if background {
      busy = true
      loading = Task {
        defer { busy = false }
        do {
          if let saved = try await Task.detached(priority: .utility, operation: {
            try archive.load(now: now)
          }).value {
            history = saved
            savesHistory = true
            busy = false
            dirty = true
            flushHistory()
            update(force: true)
          }
        } catch { storageError = error.localizedDescription }
      }
      return
    }
    do {
      if let saved = try archive.load(now: now) {
        history = saved
        savesHistory = true
        // Prune expired records even if no new traffic arrives.
        if !DryRun.active { try archive.save(saved) }
      }
    } catch { storageError = error.localizedDescription }
  }
  private func enqueue(_ enabled: Bool, explicit: Bool) {
    if explicit { busy = true }
    saving = true
    revision += 1
    let token = revision
    let snapshot = history
    dirty = false
    lastSave = ProcessInfo.processInfo.systemUptime
    io.async { [archive] in
      let result = Result {
        if enabled { try archive.save(snapshot) } else { try archive.reset() }
      }
      DispatchQueue.main.async { [self] in
        guard revision == token else { return }
        saving = false
        if explicit { busy = false }
        switch result {
        case .success:
          savesHistory = enabled
          storageError = ""
        case .failure(let error):
          dirty = true
          storageError = error.localizedDescription
        }
      }
    }
  }
  func setSaving(_ enabled: Bool) {
    if DryRun.preview("Network", enabled ? "Save history" : "Remove history") { return }
    if background {
      guard !busy else { return }
      TrafficBucket.prune(&history, now: Date().timeIntervalSince1970)
      enqueue(enabled, explicit: true)
      return
    }
    do {
      TrafficBucket.prune(&history, now: Date().timeIntervalSince1970)
      if enabled { try archive.save(history) } else { try archive.reset() }
      savesHistory = enabled
      storageError = ""
      lastSave = ProcessInfo.processInfo.systemUptime
      dirty = false
    } catch { storageError = error.localizedDescription }
  }
  func flushHistory() {
    guard !DryRun.active else { return }
    guard savesHistory && dirty && !busy else { return }
    if background { enqueue(true, explicit: false) } else { setSaving(true) }
  }
  func finishSaving() {
    flushHistory()
    io.sync {}
  }
  func record(_ changes: [String: Transfer], measured: Transfer? = nil,
    missingApps: Bool = false, proxy: [String: Transfer] = [:], at time: TimeInterval) {
    liveAccounting = .interval(changes, measured: measured)
    if !proxy.isEmpty { liveAccounting.proxy = proxy }
    if missingApps { liveAccounting.missingAppSamples = true }
    guard !DryRun.active else { return }
    TrafficBucket.merge(changes, measured: measured, missingApps: missingApps, proxy: proxy, at: time, into: &history)
    dirty = true
    if savesHistory && !saving && ProcessInfo.processInfo.systemUptime - lastSave >= 60 {
      lastSave = ProcessInfo.processInfo.systemUptime
      flushHistory()
    }
  }
  private var live = [String: Transfer]()
  private var sortDates = [String: Date]()
  private var senders = TrafficSenders()
  private var task: Task<Void, Never>?
  private var visible = false
  private var previous: NetworkSnapshot?
  private var lastSample: TimeInterval?
  private var generation = 0
  private var lastRangeTime = 0.0
  func clear() {
    if DryRun.preview("Network", "Clear history") { return }
    guard !busy else { return }
    generation += 1
    previous = nil
    lastSample = nil
    history = []
    dirty = true
    if savesHistory { flushHistory() } else if !storageError.isEmpty { setSaving(false) }
    interface = Traffic()
    headerRate = nil
    points = []
    live = [:]
    liveAccounting = TrafficAccounting()
    senders = TrafficSenders()
    sortDates = [:]
    icons = [:]
    update(force: true)
  }
  func update(force: Bool = false) {
    let now = Date().timeIntervalSince1970
    var values = live
    if range != 0 {
      if !force && (0..<5).contains(now - lastRangeTime) { return }
      lastRangeTime = now
      if background {
        summaryTask?.cancel()
        if force { rows = []; accounting = TrafficAccounting() }
        let snapshot = history, selected = range
        summaryTask = Task {
          let result = await Task.detached(priority: .utility) {
            let summary = TrafficBucket.summary(snapshot, range: selected, now: now)
            return (Self.sortedRows(summary.apps), summary.accounting)
          }.value
          guard !Task.isCancelled, range == selected else { return }
          rows = result.0
          accounting = result.1
        }
        return
      }
      (values, accounting) = TrafficBucket.summary(history, range: range, now: now)
    }
    if range == 0 {
      summaryTask?.cancel()
      accounting = liveAccounting
      rows = TrafficSenders.ranked(values, seen: sortDates)
      return
    }
    rows = Self.sortedRows(values)
  }
  nonisolated static func sortedRows(_ values: [String: Transfer]) -> [(String, Transfer)] {
    values.sorted { a, b in
      if a.value.sum != b.value.sum { return a.value.sum > b.value.sum }
      return a.key < b.key
    }.map { ($0.key, $0.value) }
  }
  func open() {
    let previousCount = history.count
    TrafficBucket.prune(&history, now: Date().timeIntervalSince1970)
    if history.count != previousCount {
      dirty = true
      flushHistory()
    }
    visible = true
    startChart()
    task?.cancel()
    generation += 1
    if lastSample == nil {
      live = [:]
    }
    range = 0
    task = Task(priority: .utility) {
      await loading?.value
      while !Task.isCancelled {
        let snapshot = generation
        let began = ProcessInfo.processInfo.systemUptime
        let (next, changes, device, now, images) = await sampler.sample(previous: previous,
          excluding: SpeedCheck.shared.measuringPID, cached: Set(icons.keys), visible: visible)
        if Task.isCancelled { return }
        if snapshot != generation { continue }
        let elapsed = now - (lastSample ?? now)
        let measured = Transfer.interfaceBytes(from: totalsBaseline, to: device, elapsed: elapsed)
        totalsBaseline = device
        error = next.counters.isEmpty ? "Network counters unavailable. Retrying…" : ""
        if icons.count > 256 { icons.removeAll() }
        icons.merge(images, uniquingKeysWith: { old, _ in old })
        let observed = Date()
        live = [:]
        if let previous, elapsed > 0 && elapsed < 90 {
          for (key, name) in changes.names {
            senders.note(key, name: name, birth: next.births[key], now: observed)
          }
          sortDates = senders.idleNames(births: next.births, now: observed)
          live = sortDates.mapValues { _ in Transfer() }
          for (name, bytes) in changes.apps { live[name] = bytes.since(Transfer(), seconds: elapsed) }
          record(changes.apps, measured: measured,
            missingApps: previous.incomplete || next.incomplete || changes.missing,
            proxy: changes.proxy, at: observed.timeIntervalSince1970)
          liveAccounting.proxy = liveAccounting.proxy?.mapValues { $0.since(Transfer(), seconds: elapsed) }
        } else {
          liveAccounting = TrafficAccounting(partial: true)
          sortDates = senders.idleNames(births: next.births, now: observed)
          live = sortDates.mapValues { _ in Transfer() }
        }
        if visible { update() }
        previous = next
        lastSample = now
        let remaining = (visible ? 1.0 : 30.0) - (ProcessInfo.processInfo.systemUptime - began)
        do { try await Task.sleep(for: .seconds(max(0.2, remaining))) } catch { return }
      }
    }
  }
  func sleeping() {
    flushHistory()
    generation += 1
    lastSample = nil
    previous = nil
    live = [:]
    liveAccounting = TrafficAccounting()
    headerRate = nil
    interface = Traffic()
    points = []
    update(force: true)
  }
  func close() {
    visible = false
    chartTask?.cancel()
    chartTask = nil
    summaryTask?.cancel()
    flushHistory()
    if !retain { stop() }
  }
  private func stop() {
    task?.cancel()
    task = nil
    previous = nil
    lastSample = nil
    live = [:]
    liveAccounting = TrafficAccounting()
    interface = Traffic()
    points = []
    headerRate = nil
  }
}

@MainActor final class SpeedCheck: ObservableObject {
  static let shared = SpeedCheck()
  @Published private(set) var finished: Date?
  @Published private(set) var started: Date?
  @Published private(set) var successful = false
  @Published private(set) var readings = [String: String]()
  @Published private(set) var previousResult = [String: String]()
  @Published var output = ""
  @Published var running = false
  private var process: Process?
  private var retiring = [ObjectIdentifier: Process]()
  var awaitingExit: Bool { !retiring.isEmpty }
  private var reader: Task<(String, [String: String]), Never>?
  var measuringPID: pid_t? {
    guard let process, process.isRunning else { return nil }
    return process.processIdentifier
  }
  nonisolated static let arguments = ["-c", "-s", "-M", "30"]
  private let makeProcess: () -> Process
  private let timeLimit: Duration
  private var watchdog: Task<Void, Never>?
  init(timeLimit: Duration = .seconds(40), makeProcess: @escaping () -> Process = {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
    process.arguments = SpeedCheck.arguments
    return process
  }) { self.makeProcess = makeProcess; self.timeLimit = timeLimit }
  func start() {
    if DryRun.preview("Speed Test", "/usr/bin/networkQuality -c -s -M 30") { return }
    guard !running else { return }
    if successful { previousResult = readings }
    readings = [:]
    finished = nil
    successful = false
    started = nil
    let test = makeProcess()
    let pipe = Pipe()
    test.standardOutput = pipe
    test.standardError = pipe
    do { try test.run() } catch {
      output = error.localizedDescription
      return
    }
    running = true
    started = Date()
    process = test
    output = ""
    watchdog = Task { [weak self, timeLimit] in
      do { try await Task.sleep(for: timeLimit) } catch { return }
      guard let self, self.process === test else { return }
      self.cancel()
      self.output = localized("Speed test timed out. Try again.")
    }
    // A descendant can inherit stdout. Never wait for EOF on a blocking
    // descriptor after the measured process has exited or was cancelled.
    let drain = Task.detached(priority: .utility) {
      let handle = pipe.fileHandleForReading
      let fd = handle.fileDescriptor
      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 8192)
      let flags = fcntl(fd, F_GETFL)
      if flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 {
        while !Task.isCancelled {
          let n = Darwin.read(fd, &buffer, buffer.count)
          if n > 0 {
            guard data.count + n <= 1_048_576 else { data.removeAll(); break }
            data.append(contentsOf: buffer.prefix(n))
          } else if n < 0 && errno == EINTR {
            continue
          } else if n < 0 && errno == EAGAIN && test.isRunning {
            try? await Task.sleep(for: .milliseconds(25))
          } else { break }
        }
      }
      try? handle.close()
      test.waitUntilExit()
      let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      return (text, SpeedReadings.parse(text))
    }
    reader = drain
    Task {
      let (text, parsed) = await drain.value
      retiring.removeValue(forKey: ObjectIdentifier(test))
      guard process === test else { return }
      reader = nil
      watchdog?.cancel()
      watchdog = nil
      finished = Date()
      readings = parsed
      successful = test.terminationReason == .exit && test.terminationStatus == 0
        && readings["Download"] != nil && readings["Upload"] != nil
      if !successful { readings = [:] }
      output = text.isEmpty ? "No measurements returned. Check your connection." : text
      running = false
      process = nil
    }
  }
  func cancel() {
    guard running else { return }
    watchdog?.cancel()
    watchdog = nil
    if let child = process, child.isRunning {
      retiring[ObjectIdentifier(child)] = child
      let pid = child.processIdentifier
      child.terminate()
      // Capture this run only. A retry may already have replaced process.
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
        guard pid > 1, child.isRunning, child.processIdentifier == pid else { return }
        _ = Darwin.kill(pid, SIGKILL)
      }
    }
    reader?.cancel()
    reader = nil
    process = nil
    started = nil
    running = false
    output = "Test cancelled."
  }
}
@MainActor final class NetworkWindow: NSObject, NSWindowDelegate {
  static let shared = NetworkWindow()
  private var panel: NSPanel?
  private override init() {
    super.init()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
  }
  @objc private func sleeping() {
    SpeedCheck.shared.cancel()
    TrafficModel.shared.sleeping()
  }
  func closeWindow() { panel?.close() }
  func show() {
    if let panel {
      panel.makeKeyAndOrderFront(nil)
      return
    }
    let screen = NSScreen.main ?? NSScreen.screens[0]
    let area = screen.visibleFrame
    let height = min(684, area.height - 12)
    let frame = NSRect(x: area.maxX - 352, y: area.maxY - height - 6, width: 340, height: height)
    let window = FloatingNetwork(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.level = .floating
    window.delegate = self
    window.title = "Network & Speed Test"
    panel = window
    window.contentView = NSHostingView(
      rootView: NetworkView().focusEffectDisabled().frame(width: 340, height: height).preferredColorScheme(.dark))
    window.setFrame(frame, display: true)
    window.makeKeyAndOrderFront(nil)
    TrafficModel.shared.open()
  }
  func windowDidResignKey(_ notification: Notification) {
    DispatchQueue.main.async { [weak self] in
      guard let panel = self?.panel, !panel.isKeyWindow, panel.attachedSheet == nil,
        NSApp.modalWindow == nil
      else { return }
      panel.close()
    }
  }
  func windowWillClose(_ notification: Notification) {
    TrafficModel.shared.close()
    panel = nil
  }
}
final class FloatingNetwork: NSPanel {
  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { close() }
}
