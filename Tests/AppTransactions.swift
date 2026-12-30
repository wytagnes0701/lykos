#if TESTING
import Cocoa

enum AppTransactionTests {
  @MainActor static func run() async throws {
    let root = try SessionTests.makeExactPathRoot()
    defer { try? fm.removeItem(at: root) }
    let id = "org.burrow.test" + UUID().uuidString
    func folder(_ path: String) throws -> URL {
      let url = root.appendingPathComponent(path)
      try fm.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }
    func plist(_ data: [String: Any], _ file: URL) throws {
      try PropertyListSerialization.data(fromPropertyList: data, format: .xml, options: 0).write(to: file)
    }
    func bundle(_ path: String, _ version: String, _ identifier: String) throws -> URL {
      let contents = try folder(path + "/Contents")
      try plist(["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version,
                 "CFBundlePackageType": "APPL"], contents.appendingPathComponent("Info.plist"))
      return contents.deletingLastPathComponent()
    }
    let app = try bundle("Fixture.app", "1.0", id)
    let agents = try folder("Library/LaunchAgents")
    let agent = agents.appendingPathComponent(id + ".helper.plist")
    try plist(["Label": id + ".helper", "ProgramArguments": [app.path + "/Contents/MacOS/Helper"]], agent)
    let unrelated = agents.appendingPathComponent(id + ".foreign.plist")
    try plist(["Label": id + ".foreign", "Program": "/usr/bin/true"], unrelated)
    let prefs = try folder("Library/Preferences").appendingPathComponent(id + ".plist")
    try plist(["Example": true], prefs)
    let cache = try folder("Library/Caches/" + id)
    try Data("cache".utf8).write(to: cache.appendingPathComponent("sample"))
    let owner = Item(app, "Applications")!
    let data = Scan.extras(owner, root: root, inventory: [app])
    precondition(Set(data.map(\.id)) == Set([prefs.path, cache.path, agent.path]))
    precondition(data.filter { $0.recommendedForUninstall(exclusions: []) }.map(\.id) == [cache.path])
    let trash = try folder("MockTrash")
    let record = root.appendingPathComponent("journal")
    let journal = RemovalJournal(file: record, trash: trash)
    let suite = "LykosMock-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = Store(defaults: defaults)
    store.fixtureJournal = journal
    await store.remove(quit: false)
    precondition(!store.removing && store.removalTotal == 0 && !ActiveOperations.isBusy)
    store.rows = [owner] + data
    store.related[owner.id] = data
    store.selection = Set(store.rows.map(\.id))
    let approved = store.chosen.map(Store.ReviewedTarget.init)
    store.removing = true
    await store.remove(quit: false, reviewed: approved)
    precondition(store.removing && store.removalTotal == 0 && !journal.pending)
    store.removing = false
    var transfers = 0
    store.fixtureMove = { url in
      precondition(url.path.hasPrefix(root.path + "/"))
      try fm.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString))
      precondition(store.removing && ActiveOperations.isBusy)
      transfers += 1
      if transfers == 2 { store.stopAfterCurrentRemoval() }
    }
    await store.remove(quit: false)
    precondition(transfers == 0 && !journal.pending)
    await store.remove(quit: false, reviewed: store.chosen.map(Store.ReviewedTarget.init))
    precondition(transfers == 2 && journal.pending && Stamp(app) == nil)
    precondition(store.removalProgress == 2 && store.removalTotal == 4)
    precondition(store.selection.isEmpty && store.rows.count == 2 && store.cleaningPath == nil)
    precondition(!store.removing && !store.stoppingRemoval && !ActiveOperations.isBusy)
    precondition(defaults.integer(forKey: "trashCount") == 2 && defaults.integer(forKey: "uninstalledCount") == 1)
    let reopened = RemovalJournal(file: record, trash: trash)
    let review = try reopened.load()
    _ = try folder("Fixture.app")
    precondition((try? reopened.restore(review)) == nil && reopened.pending)
    try fm.moveItem(at: app, to: root.appendingPathComponent("conflict"))
    try reopened.restore(review)
    precondition(review.allSatisfy { $0.matches($0.url) } && !reopened.pending && Stamp(unrelated) != nil)
    store.rows = [owner] + data
    store.selection = Set(store.rows.map(\.id))
    await store.remove(quit: false, reviewed: store.chosen.map(Store.ReviewedTarget.init))
    precondition(transfers == 6 && !journal.pending && Stamp(unrelated) != nil)
    precondition(store.removalProgress == 4 && store.removalTotal == 4 && store.rows.isEmpty)
    precondition(!store.removing && !ActiveOperations.isBusy && store.selection.isEmpty && store.cleaningPath == nil)
    precondition(defaults.integer(forKey: "trashCount") == 6 && defaults.integer(forKey: "uninstalledCount") == 2)
    print("PASS Transaction mock — empty, re-entry, interrupted and restored state, progress and history")
    print("PASS Uninstall mock — explicit review, agent ownership, settings, cache, interruption, conflict and recovery")

    let current = try bundle("Old.app", "1.0", id)
    let candidate = try bundle("New.app", "2.0", id)
    let foreign = try bundle("Other.app", "2.0", id + ".other")
    let old = Stamp(current)!
    let release = Release(version: "2.0", homepage: URL(string: "https://example.com")!)
    // Use real fixture bundles but fixed catalog data, without starting a lookup.
    let newer = Release(version: "3.0", homepage: release.homepage)
    let userApps = root.appendingPathComponent("Applications")
    let local = userApps.appendingPathComponent("Old.app")
    let catalog = ["/Applications/Old.app": release]
    precondition(UpdateScanData.available(for: local, releases: catalog, userApplications: userApps)?.version == "2.0")
    precondition(UpdateScanData.available(for: current, releases: catalog, userApplications: userApps) == nil)
    let both = catalog.merging([local.path: newer]) { _, latest in latest }
    precondition(UpdateScanData.available(for: local, releases: both, userApplications: userApps)?.version == "3.0")
    let records = [id: release, "other": release]
    let candidates = UpdateScanData.candidates(originals: records, catalog: [id: newer], selected: [id])
    precondition(candidates.count == 1 && candidates[id]?.version == "3.0")
    precondition(UpdateScanData.refreshed(catalog: [id: release], pages: [id: newer])[id]?.version == "3.0")
    precondition(UpdateScanData.refreshed(catalog: [:], pages: [:]).isEmpty)

    var first = Item(current, "Updates Available")!
    var second = Item(foreign, "Updates Available")!
    first.storefrontIdentified = true
    first.resolveStoreLookup(nil)
    precondition(first.release == nil && !first.catalogued)
    first.release = newer
    second.release = release
    first.measuredAppSize = 200
    second.measuredAppSize = 50
    let rows = [first, second]
    let reminders = UpdateReminders(Data())
    func resultIDs(_ mode: String, filter: String = "All", terms: [String] = [],
                   reverse: Bool = false, preferences: UpdateReminders) -> [String] {
      ResultsFilter(mode: mode, filter: filter, words: terms, showMole: false,
        preferences: preferences, sort: "App Size", reverse: reverse).apply(to: rows).map(\.id)
    }
    let ignored = UpdateReminders(reminders.setting(first, ignored: true))
    precondition(resultIDs("Updates", preferences: reminders) == [second.id, first.id])
    precondition(resultIDs("Updates", reverse: true, preferences: reminders) == [first.id, second.id])
    precondition(resultIDs("Updates", filter: "Ignored", preferences: ignored) == [first.id])
    precondition(resultIDs("Updates", preferences: ignored) == [second.id])
    var selection = UpdateSelection()
    selection.set([first], selected: true)
    precondition(resultIDs("Uninstall", terms: ["other"], preferences: ignored) == [second.id])
    precondition(resultIDs("Updates", terms: ["old"], preferences: reminders) == [first.id])
    precondition(selection.ids == [first.id])
    print("PASS Projection mock — catalog precedence, lookup failure, filters, query, order and selection")
    func valid(_ url: URL) -> Bool {
      AppInstall.accepts(url, id: id, previous: "1.0", release: release)
    }
    precondition(!valid(current) && !valid(foreign) && valid(candidate))
    precondition((try? AppInstall.exchange(current, original: old, staged: foreign, verify: valid, idle: { _ in true })) == nil)
    do {
      try AppInstall.exchange(current, original: old, staged: candidate,
        verify: { valid($0) && $0.path != current.path }, idle: { _ in true })
      preconditionFailure("Readback failure accepted")
    } catch InstallFailure.rolledBack {}
    precondition(Stamp(current) == old && valid(candidate))
    try AppInstall.exchange(current, original: old, staged: candidate, verify: valid, idle: { _ in true })
    precondition(valid(current) && Stamp(candidate) == old)
    let zip = root.appendingPathComponent("fixture.zip")
    precondition(command("/usr/bin/ditto", ["-c", "-k", "--keepParent", current.path, zip.path]).0)
    let extracted = try AppInstall.extract(zip, to: folder("Staging"), appName: current.lastPathComponent)
    precondition(valid(extracted))
    let parked = try bundle("Parked.app", "1.0", id)
    try ManagedUpgrade.restoreApp(current, saved: parked, id: id)
    precondition(Item.readVersion(current) == "1.0" && valid(parked))
    let missing = root.appendingPathComponent("Missing.app")
    try ManagedUpgrade.restoreApp(missing, saved: current, id: id)
    precondition(Item.readVersion(missing) == "1.0")
    do {
      try ManagedUpgrade.restoreApp(foreign, saved: missing, id: id)
      preconditionFailure("Overwrote a different app")
    } catch InstallFailure.retained(let saved) { precondition(saved == missing) }
    let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    for bad in ["http://example.org/a.zip", "https://user@example.org/a.zip", "https://example.org:81/a.zip"] {
      precondition(Installer(["url": bad, "sha256": digest]) == nil)
    }
    let installer = Installer(["url": "https://example.org/a.zip", "sha256": digest])!
    do {
      _ = try await installer.download(name: "Mock", to: root) { _ in
        let file = root.appendingPathComponent("temp")
        try Data("abc".utf8).write(to: file)
        return (file, HTTPURLResponse(url: URL(string: "http://example.org/a.zip")!, statusCode: 200,
          httpVersion: nil, headerFields: nil)!)
      }
      preconditionFailure("Downgraded transfer accepted")
    } catch URLError.badServerResponse {}
    print("PASS Updates mock — source, redirect, identity, version, install and rollback")
  }
}
#endif
