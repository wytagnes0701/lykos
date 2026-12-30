import SwiftUI

// Only explicitly installed formulae are removable here. The size estimate
// includes their exclusive runtime dependencies, never shared dependencies.
enum InstalledTools {
  static let group = "Homebrew formula"
  private struct Receipt: Decodable {
    struct Dependency: Decodable { let fullName: String }
    let installedOnRequest: Bool
    let runtimeDependencies: [Dependency]
  }
  static func valid(_ name: String) -> Bool {
    name.range(of: #"^[a-z0-9][a-z0-9+@._-]*\z"#, options: .regularExpression) != nil
  }
  static func scan(prefix: URL) -> [Item] {
    let cellar = prefix.appendingPathComponent("Cellar")
    guard Catalog.directory(cellar) else { return [] }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    var roots = [String: Set<String>]()
    var versions = [String: [String]]()
    for rack in children(cellar) {
      if Task.isCancelled { return [] }
      let name = rack.lastPathComponent
      guard valid(name), Catalog.directory(rack) else { continue }
      for keg in children(rack) where Catalog.directory(keg) {
        let file = keg.appendingPathComponent("INSTALL_RECEIPT.json")
        guard Stamp(file)?.directory == false, CleanRules.canonical(file),
          let data = try? Data(contentsOf: file),
          let receipt = try? decoder.decode(Receipt.self, from: data),
          receipt.installedOnRequest
        else { continue }
        versions[name, default: []].append(keg.lastPathComponent)
        roots[name, default: []].formUnion(
          receipt.runtimeDependencies.map(\.fullName).filter(valid))
      }
    }
    var uses = [String: Int]()
    for deps in roots.values { for dep in deps { uses[dep, default: 0] += 1 } }
    var result = [Item]()
    for (name, deps) in roots where name != "mole" {
      var partial: Int32 = 0
      var bytes: Int64 = 0
      let exclusive = deps.filter { uses[$0] == 1 && roots[$0] == nil }
      for part in [name] + Array(exclusive) {
        if Task.isCancelled { return [] }
        let folder = cellar.appendingPathComponent(part)
        guard Catalog.directory(folder) else { continue }
        var incomplete: Int32 = 0
        bytes += footprint(folder.path, &incomplete, { Task.isCancelled ? 1 : 0 })
        if incomplete != 0 { partial = 1 }
      }
      if var item = Item(
        cellar.appendingPathComponent(name), group, reportedBytes: bytes, incomplete: partial != 0)
      {
        item.installedVersion = versions[name]?.sorted().joined(separator: ", ")
        result.append(item)
      }
    }
    return result.sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
  }
  static func arguments(_ requests: [Item], current: [Item]) throws -> [String] {
    guard !requests.isEmpty,
      requests.allSatisfy({ request in
        request.group == group && valid(request.name) && request.name != "mole" && !request.partial
          && current.contains {
            $0.id == request.id && !$0.partial && $0.stamp == request.stamp
              && $0.installedVersion == request.installedVersion && $0.group == group
          }
      })
    else { throw CocoaError(.fileReadUnknown) }
    return ["uninstall", "--formula"] + requests.map(\.name)
  }
  static func uninstall(_ requests: [Item]) throws {
    try DryRun.requireLive()
    guard let prefix = PackageUpdate.prefix else { throw CocoaError(.fileNoSuchFile) }
    let args = try arguments(requests, current: scan(prefix: prefix))
    _ = try PackageUpdate.brew(prefix, args)
  }
}

extension Item {
  var vendorUninstall: Bool { app && bundleID?.lowercased() == "com.teamviewer.teamviewer" }
}

struct InstalledToolRows: View {
  @ObservedObject var store: Store
  let items: [Item]
  let searching: Bool
  var body: some View {
    let open = searching || store.packagesExpanded
    VStack(spacing: 0) {
      Button {
        if !searching { store.packagesExpanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          Text("Command Line Tools").fontWeight(.semibold)
          Text(String(items.count)).foregroundStyle(.secondary)
          if !searching {
            Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2)
          }
          Spacer()
          Text(size(items.reduce(0) { $0 + $1.bytes })).foregroundStyle(.secondary)
        }.font(.system(size: 12)).contentShape(Rectangle())
      }.accessibilityLabel("Command Line Tools").accessibilityValue(
        "\(items.count) " + (open ? "Collapse" : "Expand"))
      if open {
        ForEach(items) { item in
          let checked = store.selection.contains(item.id)
          Button {
            if checked { store.selection.remove(item.id) } else { store.selection.insert(item.id) }
          } label: {
            HStack(spacing: 14) {
              Image(systemName: "terminal").font(.system(size: 19, weight: .medium)).frame(
                width: 32, height: 32
              ).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
              VStack(alignment: .leading, spacing: 5) {
                Text(item.name).font(.system(size: 13, weight: .semibold))
                Text("Homebrew  ·  " + item.amount).font(.system(size: 11.5)).foregroundStyle(
                  .secondary)
              }
              Spacer()
              Image(systemName: checked ? "checkmark.square.fill" : "square").font(
                .system(size: 17)
              ).foregroundStyle(checked ? Color(rgb: 0xe9a18d) : .secondary)
            }.frame(height: 68).contentShape(Rectangle())
          }.disabled(item.partial).accessibilityLabel(item.name + ", Homebrew, " + item.amount)
            .accessibilityValue(checked ? "Selected" : "").help(
              "Estimated size includes dependencies used only by this tool.")
        }
      }
    }.padding(.horizontal, 16).padding(.top, 16)
  }
}
