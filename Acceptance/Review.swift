import SwiftUI

// Offscreen only. The transfer hook never moves a file. It simulates stopping
// inside a reviewed batch so the progress overlay gets rendered before cleanup.
@main struct ReviewAcceptance {
  @MainActor static func main() async throws {
    _ = NSApplication.shared
    // The first power interval and uptime changes must not resize a live Health popover.
    func health(_ power: String, _ uptime: String) -> StatusDetail {
      StatusDetail(rows: [
        ("Chip", "Apple M2"), ("CPU Cores", "8"), ("GPU Cores", "10"),
        ("Memory", "16 GB"), ("Neural Engine Power", power), ("macOS", "26.1 (25B78)"),
        ("Model Identifier", "Mac14,3"), ("Uptime", uptime),
      ])
    }
    let host = NSHostingView(rootView: health("—", "1 min"))
    let initial = host.fittingSize
    precondition(initial.height > 180 && initial.width > 180)
    for value in ["0.00 W", "12.34 W", "—"] {
      host.rootView = health(value, "119 hrs, 59 min")
      host.layoutSubtreeIfNeeded()
      precondition(host.fittingSize == initial)
    }
    for (label, reading) in [("CPU Power", "23.12 W"), ("GPU Frequency", "1.4 GHz"),
                              ("Memory Power", "2.31 W"), ("Read Speed", "112.3 MB/s"),
                              ("Signal", "−70 dBm"), ("Activity", "Read 10 MB/s · Write 34 MB/s")] {
      let width: CGFloat = label == "Activity" ? 235 : 138
      host.rootView = StatusDetail(rows: [(label, "")], valueWidth: width)
      let size = host.fittingSize
      precondition(size.width >= width && size.height >= 39)
      for sample in [reading, "", "—"] {
        host.rootView = StatusDetail(rows: [(label, sample)], valueWidth: width)
        host.layoutSubtreeIfNeeded()
        precondition(host.fittingSize == size)
      }
    }
    let id = "Burrow-Review-" + UUID().uuidString
    let root = fm.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    let prefs = UserDefaults(suiteName: id)!
    defer {
      prefs.removePersistentDomain(forName: id)
      try? fm.removeItem(at: root)
    }
    let store = Store(summaryKind: .clean, defaults: prefs)
    for i in 0..<3 {
      let url = root.appendingPathComponent("Test file with a long name " + String(repeating: "a", count: 80) + String(i))
      try Data(repeating: 42, count: 4096).write(to: url)
      store.rows.append(Item(url, "Application caches")!)
      store.selection.insert(url.path)
    }
    func render() {
      for name in [NSAppearance.Name.aqua, .darkAqua] {
        let panel = NSHostingView(rootView: Confirmation(store: store, visible: .constant(true))
          .environment(\.locale, Language.locale))
        panel.appearance = NSAppearance(named: name)
        panel.setFrameSize(panel.fittingSize)
        panel.layoutSubtreeIfNeeded()
        let rect = panel.bounds
        precondition(rect.width == 580 && rect.height == 380)
        let bitmap = panel.bitmapImageRepForCachingDisplay(in: rect)!
        panel.cacheDisplay(in: rect, to: bitmap)
        precondition(bitmap.pixelsWide >= 580 && bitmap.pixelsHigh >= 380)
      }
    }
    render()
    store.fixtureMove = { [weak store] _ in
      guard let store else { preconditionFailure() }
      precondition(store.removing && ActiveOperations.isBusy)
      render()
      store.stopAfterCurrentRemoval()
      render()
      throw CocoaError(.fileWriteNoPermission)
    }
    defer { store.fixtureMove = nil }
    await store.remove(quit: false)
    precondition(store.removalProgress == 1 && store.rows.count == 3 && !ActiveOperations.isBusy)
    print("PASS —",Language.current,"confirmation, running, stopping and denied recovery")
    if Language.current == "en" {
      let report = HardwareStatus.Report.read()
      print("Equipment",report.fans,report.control,report.charging)
    }
  }
}
