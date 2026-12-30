#if TESTING
import Foundation

/// Replay historical boundary cases through the live projections, without AX captures.
enum SyntheticHistory {
  static func run() throws {
    let root = try SessionTests.makeExactPathRoot()
    defer { try? fm.removeItem(at: root) }
    func item(_ path: String, _ group: String) throws -> Item {
      let url = root.appendingPathComponent(path)
      try fm.createDirectory(at: url, withIntermediateDirectories: true)
      return Item(url, group, reportedBytes: 0)!
    }
    func filter(_ rows: [Item], _ mode: String, _ name: String, reverse: Bool = false) -> [String] {
      ResultsFilter(mode: mode, filter: name, words: [], showMole: true,
        preferences: UpdateReminders(Data()), sort: "Last Used", reverse: reverse)
        .apply(to: rows).map(\.id)
    }

    // Same display names and dates must not collapse independent installation paths.
    let apps = try (0..<68).map { i -> Item in
      var row = try item("install-\(100+i)/Tool\(i / 2).app", "Applications")
      row.lastUsed = i >= 66 ? .distantPast : Date(timeIntervalSince1970: Double(i / 2 + 1))
      return row
    }
    let expected = apps.map(\.id)
    precondition(filter(Array(apps.reversed()), "Uninstall", "All") == expected)
    precondition(filter(apps, "Uninstall", "All", reverse: true) == Array(expected.reversed()))

    // Empty receipt markers are local placeholders. No store requests or installers.
    let offers = try (0..<13).map { i -> Item in
      var row = try item("Offer\(i).app", "Updates Available")
      if i < 6 {
        let folder = row.url.appendingPathComponent("Contents/_MASReceipt")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("receipt"))
        row.storefrontIdentified = true
      }
      row.release = Release(version: "2", homepage: URL(string: "https://example.invalid")!,
                            cask: i == 6 ? "sublime-text" : "tool-\(i)")
      return row
    }
    precondition(filter(offers, "Updates", "Outdated").count == 13)
    precondition(Set(filter(offers, "Updates", "App Store")) == Set(offers.prefix(6).map(\.id)))
    precondition(filter(offers, "Updates", "External") == [offers[6].id])
    precondition(offers.filter(\.inAppUpdate).map(\.id) == [offers[6].id])

    // Same-name registrations must retain per-path permissions, including unknown.
    let services = try (0..<26).map { i -> Item in
      try item("service-\(i)/Helper.app", "Allow in the background")
    }
    let records = services.enumerated().map { i, row in
      BackgroundApp(url: row.url, allowed: i == 25 ? nil : i.isMultiple(of: 2))
    }
    let projected = services.map {
      StartupScanData.project($0, service: nil, registrations: Array(records.reversed()))
    }
    precondition(projected.map(\.startupPermission) == records.map(\.allowed))
    precondition(filter(projected, "Startup", "Enabled").count == 13)
    precondition(filter(projected, "Startup", "Disabled").count == 12)
    precondition(filter(projected, "Startup", "Manageable").isEmpty)

    let sizes: [Int64] = [0, 1, 999_999, 1_000_000, 2_000_000]
    let disk = try sizes.enumerated().map { i, bytes -> Item in
      var row = try item("folder-\(i)", "Disk")
      row.inventorySize = bytes
      return row
    }
    let collapsed = DiskCollector.overviewRows(disk, expanded: false)
    precondition(collapsed.visible.map(\.diskBytes) == [0, 1_000_000, 2_000_000])
    precondition(collapsed.small.map(\.diskBytes) == [1, 999_999])
    let expanded = DiskCollector.overviewRows(disk, expanded: true)
    precondition(expanded.visible.map(\.id) == disk.map(\.id) && expanded.small.isEmpty)
    print("PASS Synthetic history — inventory, update routes, startup permissions and disk grouping")
  }
}
#endif
