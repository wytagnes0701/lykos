import SwiftUI

struct PackageUpdate: Identifiable, Equatable {
  enum Source: String { case formula, cask, standalone }
  let source: Source
  let name: String
  let installed: String
  let latest: String
  let detail: String
  var id: String { source.rawValue + "/" + name }
  var title: String { source == .standalone ? "Codex" : name }

  static func filtered(_ packages: [Self], filter: String, query: String) -> [Self] {
    packages.filter { package in
      (filter == "All" || filter == "Outdated"
        || (filter == "Homebrew" && package.source != .standalone))
        && (query.isEmpty || package.name.localizedCaseInsensitiveContains(query))
    }
  }

  static func parse(_ data: Data, prefix: URL) throws -> [Self] {
    struct Entry: Decodable {
      let name: String
      let installed_versions: [String]
      let current_version: String
      let pinned: Bool?
    }
    struct Report: Decodable {
      let formulae: [Entry]
      let casks: [Entry]
    }
    let report = try JSONDecoder().decode(Report.self, from: data)
    var result = [Self]()
    var seen = Set<String>()
    for (source, entries) in [(Source.formula, report.formulae), (.cask, report.casks)] {
      for entry in entries {
        let name = entry.name
        guard entry.pinned != true,
          name.range(of: #"^[a-z0-9][a-z0-9+@._-]*\z"#, options: .regularExpression) != nil,
          let version = entry.installed_versions.last,
          !version.isEmpty, !version.contains("/"), version != ".", version != "..",
          !entry.current_version.isEmpty, version != entry.current_version,
          seen.insert(source.rawValue + name).inserted
        else { continue }
        var detail = "Homebrew"
        if source == .formula {
          let file = prefix.appendingPathComponent("Cellar/\(name)/\(version)/.brew/\(name).rb")
          if let stamp = Stamp(file), !stamp.directory,
            let text = try? String(contentsOf: file, encoding: .utf8),
            let line = text.split(separator: "\n").first(where: { $0.hasPrefix("  desc \"") })
          {
            detail = String(line.dropFirst(8).dropLast())
          }
        } else {
          let folder = prefix.appendingPathComponent("Caskroom/\(name)/\(version)")
          guard Catalog.directory(folder),
            !children(folder).contains(where: { $0.pathExtension == "app" }),
            children(prefix.appendingPathComponent("bin")).contains(where: {
              $0.resolvingSymlinksInPath().path.hasPrefix(folder.path + "/")
            })
          else { continue }
          detail = "Homebrew · Command-line utilities"
        }
        result.append(
          Self(
            source: source, name: name, installed: version, latest: entry.current_version,
            detail: detail))
      }
    }
    return result.sorted { $0.name < $1.name }
  }

  static var prefix: URL? {
    ["/opt/homebrew", "/usr/local"].map { URL(fileURLWithPath: $0) }.first {
      fm.isExecutableFile(atPath: $0.appendingPathComponent("bin/brew").path)
    }
  }
  static func brew(_ base: URL, _ args: [String]) throws -> Data {
    try DryRun.requireLive()
    let process = Process()
    process.executableURL = base.appendingPathComponent("bin/brew")
    process.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
    env["HOMEBREW_NO_ANALYTICS"] = "1"
    process.environment = env
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
    if args.first == "outdated" || args.first == "list" {
      DispatchQueue.global().asyncAfter(deadline: .now() + 22) {
        if process.isRunning { process.terminate() }
      }
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
    return data
  }
  static func standaloneVersion(root: URL) -> String? {
    let folder = root.appendingPathComponent(".codex/packages/standalone")
    let release = folder.appendingPathComponent("current").resolvingSymlinksInPath()
    let binary = root.appendingPathComponent(".local/bin/codex").resolvingSymlinksInPath()
    guard Catalog.directory(release),
      release.deletingLastPathComponent().path
        == folder.appendingPathComponent("releases").resolvingSymlinksInPath().path,
      binary.path == release.appendingPathComponent("bin/codex").path,
      fm.isExecutableFile(atPath: binary.path),
      release.lastPathComponent.range(
        of: #"^\d+\.\d+\.\d+-(aarch64|x86_64)-apple-darwin$"#, options: .regularExpression) != nil,
      let installed = release.lastPathComponent.split(separator: "-").first
    else { return nil }
    return String(installed)
  }
  static func standalone(latest: String, root: URL = home) -> Self? {
    guard let installed = standaloneVersion(root: root),
      latest.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil,
      latest.compare(String(installed), options: .numeric) == .orderedDescending
    else { return nil }
    return Self(
      source: .standalone, name: "codex", installed: String(installed), latest: latest,
      detail: "Own installer · OpenAI's terminal coding agent")
  }
  static func scan(codex: String?) throws -> [Self] {
    var rows = [Self]()
    if let base = prefix { rows = try parse(brew(base, ["outdated", "--json=v2"]), prefix: base) }
    if let codex, let own = standalone(latest: codex) { rows.insert(own, at: 0) }
    return rows
  }
  static func upgradeBrew(_ group: [Self], base: URL) throws -> Bool {
    try DryRun.requireLive()
    guard let first = group.first, first.source != .standalone,
      group.allSatisfy({ $0.source == first.source }) else { return false }
    let targets = [first.source == .formula ? "--formula" : "--cask"] + group.map(\.name)
    _ = try brew(base, ["upgrade"] + targets)
    let data = try brew(base, ["list", "--versions"] + targets)
    let rows = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
      .map { $0.split(whereSeparator: \.isWhitespace) }
    return group.allSatisfy { item in
      rows.contains { $0.first == Substring(item.name) && $0.dropFirst().contains(Substring(item.latest)) }
    }
  }
  static func perform(_ group: [Self]) throws -> Bool {
    try DryRun.requireLive()
    guard let item = group.first else { return false }
    if item.source == .standalone {
      guard group.count == 1, standalone(latest: item.latest) == item,
        command(home.appendingPathComponent(".local/bin/codex").path, ["update"]).0,
        let actual = standaloneVersion(root: home) else { return false }
      return actual.compare(item.latest, options: .numeric) != .orderedAscending
    }
    guard let base = prefix else { throw CocoaError(.fileNoSuchFile) }
    return try upgradeBrew(group, base: base)
  }

  struct Outcome {
    let message: String
    let remaining: [PackageUpdate]
  }

  static func upgrade(_ requested: [Self], codex: String?,
    inventory: (String?) throws -> [Self] = { try scan(codex: $0) },
    execute: ([Self]) throws -> Bool = perform
  ) -> Outcome {
    if DryRun.active { return Outcome(message: DryRun.banner, remaining: requested) }
    let changed = "Package versions changed. Refresh and review again."
    let failed = "Homebrew could not finish. Refresh to check installed versions."
    func refresh(_ message: String) -> Outcome {
      // Never offer stale rows for a retry if the inventory itself is unavailable.
      Outcome(message: message, remaining: (try? inventory(codex)) ?? [])
    }
    do {
      var current = try inventory(codex)
      guard !requested.isEmpty, Set(requested.map(\.id)).count == requested.count,
        requested.allSatisfy(current.contains) else {
        return Outcome(message: changed, remaining: current)
      }
      var completed = Set<String>()
      for source in [Source.formula, .cask, .standalone] {
        let group = requested.filter { $0.source == source }
        guard !group.isEmpty else { continue }
        // A dependency may have changed since the previous group was approved.
        guard group.allSatisfy(current.contains) else {
          return Outcome(message: changed, remaining: current)
        }
        // Finish and recheck a running provider command before honoring a stop.
        guard !Task.isCancelled else {
          return Outcome(message: localized("Stopped"), remaining: current)
        }
        guard try execute(group) else {
          return refresh(source == .standalone
            ? "Codex update failed. Refresh to check installed versions." : failed)
        }
        current = try inventory(codex)
        // Versions and descriptions may change while Homebrew is running.
        // Any requested ID still listed as outdated needs a new review.
        completed.formUnion(group.map(\.id))
        guard completed.isDisjoint(with: current.map(\.id)) else {
          return Outcome(message: changed, remaining: current)
        }
      }
      return Outcome(message: "Package updates finished. Refresh to check installed versions.",
                     remaining: current)
    } catch { return refresh(failed) }
  }
}

struct PackageRows: View {
  @ObservedObject private var simulation = DryRun.shared
  @ObservedObject var store: Store
  let packages: [PackageUpdate]
  private var expanded: Bool {
    get { store.packagesExpanded }
    nonmutating set { store.packagesExpanded = newValue }
  }
  @State private var pending = [PackageUpdate]()
  @State private var confirming = false
  var body: some View {
    let count = packages.count
    let names = packages.prefix(4).map(\.title).joined(separator: ", ")
    let header = "\(count) command-line " + (count == 1 ? "tool" : "tools")
    VStack(spacing: 0) {
      HStack {
        Button {
          expanded.toggle()
        } label: {
          HStack(spacing: 6) {
            Text(header).fontWeight(.semibold)
            if !expanded {
              Text("including " + names + (count > 4 ? " and more" : "")).foregroundStyle(
                .secondary
              ).lineLimit(1)
            }
            Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
          }
        }.accessibilityLabel(header).help(expanded ? "Collapse" : "Expand")
        Spacer()
        if store.upgradingPackages {
          Button(localized("Stop after current task")) {
            guard store.upgradingPackages else { return }
            store.objectWillChange.send()
            store.worker?.cancel()
          }.disabled(store.worker?.isCancelled != false)
        } else {
          Button(DryRun.title("Update All")) {
            if DryRun.active { store.upgradePackages(packages); return }
            pending = packages
            confirming = true
          }.accessibilityLabel("Update Packages (\(count))").foregroundStyle(Color(rgb: 0xe9a18d))
            .disabled(store.busy)
        }
      }.frame(height: 36)
      if expanded {
        ForEach(packages) { package in
          HStack(spacing: 18) {
            Text(package.title).fontWeight(.semibold)
            Text(package.detail).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Text(package.installed + "  →  " + package.latest).monospacedDigit()
          }.frame(height: 32).accessibilityElement(children: .combine)
        }
      }
    }.font(.system(size: 12)).padding(.horizontal, 16).padding(.vertical, 3)
      .background(.white.opacity(expanded ? 0.045 : 0), in: RoundedRectangle(cornerRadius: 12))
      .alert(
        pending.count == 1
          ? "Update \(pending[0].title)?" : "Update \(pending.count) command-line tools?",
        isPresented: $confirming
      ) {
        Button("Cancel", role: .cancel) {}
        Button("Update") { store.upgradePackages(pending) }
      } message: {
        Text(
          "Homebrew may upgrade dependencies. Standalone Codex uses its own updater.\n\n"
            + pending.map(\.title).joined(separator: ", "))
      }
  }
}
extension Store {
  func upgradePackages(_ requested: [PackageUpdate]) {
    if DryRun.preview(PreviewReport("Updates", requested.map { .init($0.source.rawValue, $0.installed + " → " + $0.latest, $0.title) })) { return }
    guard !busy, !upgradingPackages, !requested.isEmpty, requested.allSatisfy(packages.contains)
    else { return }
    let codex = packages.first { $0.source == .standalone }?.latest
    upgradingPackages = true
    guard let operation = ActiveOperations.beginPackageChange() else {
      upgradingPackages = false
      message = localized("Another update is running. Try again when it finishes.")
      return
    }
    worker = Task.detached(priority: .utility) { [self] in
      let result = PackageUpdate.upgrade(requested, codex: codex)
      await MainActor.run {
        ActiveOperations.finish(operation)
        worker = nil
        packages = result.remaining
        upgradingPackages = false
        message = result.message
      }
    }
  }
}
