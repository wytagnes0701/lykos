import SwiftUI

struct DiskImage: Identifiable, Equatable {
  let path: String
  let mount: String
  let node: String
  var id: String { mount }
  static func parse(_ data: Data) throws -> [Self] {
    guard
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any], let list = info["images"] as? [[String: Any]]
    else { throw CocoaError(.fileReadCorruptFile) }
    return list.compactMap { entry in
      guard let path = entry["image-path"] as? String, path.hasPrefix("/"),
        path.lowercased().hasSuffix(".dmg"),
        entry["writeable"] as? Bool == false,
        let entities = entry["system-entities"] as? [[String: Any]]
      else { return nil }
      let volumes = entities.filter { $0["mount-point"] != nil }
      guard volumes.count == 1, let mount = volumes.first?["mount-point"] as? String,
        URL(fileURLWithPath: mount).deletingLastPathComponent().path == "/Volumes",
        URL(fileURLWithPath: mount).standardizedFileURL.path == mount,
        let node = volumes.first?["dev-entry"] as? String,
        node.range(of: #"^/dev/disk[0-9]+(s[0-9]+)*\z"#, options: .regularExpression) != nil
      else { return nil }
      return Self(path: path, mount: mount, node: node)
    }
  }
  static func mounted() throws -> [Self] {
    let result = command("/usr/bin/hdiutil", ["info", "-plist"])
    guard result.0 else { throw CocoaError(.fileReadUnknown) }
    return try parse(Data(result.1.utf8))
  }
  func eligibleForReview(bundlePath: String = Bundle.main.bundlePath) -> Bool {
    !Exclusions.covers(path) && !Exclusions.covers(mount) && !bundlePath.hasPrefix(mount + "/")
  }
  func eject() -> (Bool, String) {
    guard (try? Self.mounted().contains(self)) == true, eligibleForReview()
    else { return (false, "Image changed or excluded. Refresh and review again.") }
    return command("/usr/bin/hdiutil", ["detach", node])
  }
}

struct ImageReview: View {
  @ObservedObject private var simulation = DryRun.shared
  @Environment(\.dismiss) var dismiss
  @State private var images = [DiskImage]()
  @State private var pending: DiskImage?
  @State private var message = ""
  @State private var busy = false
  @State private var loadError = ""
  func reload() {
    busy = true
    Task {
      loadError = ""
      do {
        images = try await Task.detached {
          try DiskImage.mounted().filter { $0.eligibleForReview() }
        }.value
      }
      catch {
        images = []
        loadError = error.localizedDescription
      }
      busy = false
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(localized("Eject idle disk images")).font(.title2.bold())
        Spacer()
        Button(localized("Refresh")) { reload() }.disabled(busy)
        Button(localized("Done")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
      }
      Text(
        localized("Only read-only DMGs with one mounted volume appear. Close apps and files on the volume first. Busy volumes will not be forced to eject.")
      ).foregroundStyle(.secondary)
      if busy { ProgressView() } else if !loadError.isEmpty { Text(loadError) } else if images.isEmpty { Text(localized("No eligible disk images found.")) }
      ScrollView {
        ForEach(images) { image in
          HStack {
            VStack(alignment: .leading) {
              Text(URL(fileURLWithPath: image.mount).lastPathComponent).bold()
              Text(image.path).font(.caption).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button(localized("Show in Finder")) {
              NSWorkspace.shared.selectFile(image.mount, inFileViewerRootedAtPath: "/Volumes")
            }
            Button(DryRun.title(localized("Eject…"))) { if !DryRun.preview("Eject", image.mount) { pending = image } }
          }.padding(.vertical, 9)
        }.disabled(busy)
      }
      Text(message).textSelection(.enabled)
    }.frame(width: 600, height: 360).padding(24).onAppear { reload() }.interactiveDismissDisabled(
      busy
    )
    .alert(
      localized("Eject disk image?"),
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
      presenting: pending
    ) { image in
      Button(localized("Cancel"), role: .cancel) {}
      Button(localized("Eject")) {
        busy = true
        Task {
          let result = await Task.detached { image.eject() }.value
          message = result.0 ? localized("Ejected {value}", image.mount) : result.1
          if result.0 { Operations.record("Ejected one disk image") }
          reload()
        }
      }
    } message: { image in
      Text(image.mount)
    }
  }
}

extension Repairs {
  static let corrupt = "Corrupted app preferences"
  static func malformed(_ url: URL, root: URL = home, now: Date = Date()) -> Bool {
    let name = url.deletingPathExtension().lastPathComponent
    guard
      url.deletingLastPathComponent().path
        == root.appendingPathComponent("Library/Preferences").path,
      url.pathExtension == "plist",
      name.range(of: #"^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+){2,}\z"#, options: .regularExpression)
        != nil,
      !name.lowercased().hasPrefix("com.apple."), name != Bundle.main.bundleIdentifier,
      url.resolvingSymlinksInPath().path == url.path,
      let stamp = Stamp(url), !stamp.directory,
      now.timeIntervalSince1970 - Double(stamp.seconds) > 86400,
      let attr = try? fm.attributesOfItem(atPath: url.path),
      attr[.ownerAccountID] as? UInt32 == getuid(),
      attr[.referenceCount] as? Int == 1, let bytes = attr[.size] as? Int64, bytes < 4_000_000,
      let data = try? Data(contentsOf: url), data.count == bytes, Stamp(url) == stamp
    else { return false }
    do {
      _ = try PropertyListSerialization.propertyList(from: data, format: nil)
      return false
    } catch {
      return command("/usr/bin/plutil", ["-lint", "--", url.path]).0 == false && Stamp(url) == stamp
    }
  }
}
