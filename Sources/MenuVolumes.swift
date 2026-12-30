import SwiftUI

struct MonitorVolume: Identifiable, Equatable {
  let mount: String
  let device: Int32
  let uuid: String?
  let image: DiskImage?
  var id: String { mount }
  var name: String { URL(fileURLWithPath: mount).lastPathComponent }

  static func allowed(_ url: URL, protected: [String]) -> Bool {
    url.deletingLastPathComponent().path == "/Volumes"
      && url.standardizedFileURL.path == url.path && !Exclusions.covers(url.path, in: protected)
  }

  static func mounted() -> [Self] {
    let manager = FileManager.default
    let protected =
      Exclusions.paths + [Bundle.main.bundlePath, manager.homeDirectoryForCurrentUser.path]
    let keys: Set<URLResourceKey> = [
      .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsEjectableKey, .volumeUUIDStringKey,
    ]
    let volumes =
      manager.mountedVolumeURLs(
        includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes
      )?.filter { allowed($0, protected: protected) } ?? []
    guard !volumes.isEmpty else { return [] }
    guard let images = try? DiskImage.mounted() else { return [] }
    return volumes.compactMap { url -> Self? in
      guard let stamp = Stamp(url), stamp.directory,
        let values = try? url.resourceValues(forKeys: keys), values.volumeIsLocal == true
      else { return nil }
      let image = images.first { $0.mount == url.path }
      if let image {
        guard !Exclusions.covers(image.path) else { return nil }
      } else {
        guard values.volumeIsInternal == false, values.volumeIsEjectable == true,
          values.volumeUUIDString != nil
        else { return nil }
        // Virtual images must go through the read-only, single-mount review above.
        let info = command("/usr/sbin/diskutil", ["info", "-plist", url.path])
        guard info.0,
          let fields = try? PropertyListSerialization.propertyList(
            from: Data(info.1.utf8), format: nil) as? [String: Any],
          fields["VirtualOrPhysical"] as? String == "Physical",
          fields["MountPoint"] as? String == url.path
        else { return nil }
      }
      return Self(
        mount: url.path, device: stamp.device, uuid: values.volumeUUIDString, image: image)
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  func eject() -> String? {
    guard !DryRun.active else { return DryRun.banner }
    guard Self.mounted().contains(self) else {
      return localized("{value} changed or is no longer available.", name)
    }
    if let image {
      let result = image.eject()
      return result.0 ? nil : "\(name) — \(result.1)"
    }
    do {
      try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: mount))
      return nil
    } catch { return "\(name) — \(error.localizedDescription)" }
  }
}

struct MonitorEject: View {
  @ObservedObject private var simulation = DryRun.shared
  @State private var volumes = [MonitorVolume]()
  @State private var selection = [MonitorVolume]()
  @State private var failure = ""
  @State private var busy = false
  @State private var revision = 0
  var body: some View {
    Group {
      if !volumes.isEmpty {
        Menu {
          ForEach(volumes) { volume in
            Button(DryRun.title(volume.name)) { selection = [volume] }
          }
          if volumes.count > 1 {
            Divider()
            Button(DryRun.title("Eject All")) { selection = volumes }
          }
        } label: {
          Image(systemName: "eject").frame(width: 18, height: 18)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .disabled(busy).accessibilityLabel("Eject").help("Eject external disks or disk images")
      } else {
        Color.clear.frame(width: 0, height: 0)
      }
    }
    .onReceive(
      NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)
    ) { _ in revision += 1 }
    .onReceive(
      NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)
    ) { _ in revision += 1 }
    .task(id: revision) {
      let next = await Task.detached(priority: .utility) { MonitorVolume.mounted() }.value
      if !Task.isCancelled { volumes = next }
    }
    .alert(
      "Eject selected volumes?",
      isPresented: Binding(
        get: { !selection.isEmpty }, set: { if !$0 { selection = [] } }), presenting: selection
    ) { targets in
      Button("Cancel", role: .cancel) {}
      Button(DryRun.title("Eject")) {
        if DryRun.preview("Eject", targets.map(\.mount).joined(separator: "\n")) { return }
        busy = true
        Task {
          failure = await Task.detached(priority: .userInitiated) {
            targets.compactMap { $0.eject() }.joined(separator: "\n")
          }.value
          busy = false
          revision += 1
        }
      }
    } message: { targets in
      Text(targets.map(\.name).joined(separator: "\n"))
    }
    .alert(
      "Could not eject",
      isPresented: Binding(
        get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })
    ) {
      Button("OK") {}
    } message: {
      Text(failure)
    }
  }
}
