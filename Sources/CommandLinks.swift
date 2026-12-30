import SwiftUI

struct CommandLink: Identifiable, Equatable {
  let url: URL
  let destination: String
  private let inode: UInt64
  private let device: Int32
  private let parentInode: UInt64
  var id: String { url.path }

  private init?(_ url: URL, root: URL) {
    let parent = url.deletingLastPathComponent()
    guard
      ["bin", ".local/bin"].contains(where: { Catalog.canonical(root.appendingPathComponent($0)) == Catalog.canonical(parent) }
      ),
      Catalog.directory(parent), !Exclusions.covers(url.path), let folder = Stamp(parent)
    else { return nil }
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK,
      info.st_uid == getuid(), info.st_nlink == 1,
      let target = try? fm.destinationOfSymbolicLink(atPath: url.path)
    else { return nil }
    var endpoint = stat()
    guard stat(url.path, &endpoint) != 0, errno == ENOENT else { return nil }
    self.url = url
    destination = target
    inode = info.st_ino
    device = info.st_dev
    parentInode = folder.inode
  }
  static func scan(root: URL = home) throws -> [Self] {
    try ["bin", ".local/bin"].flatMap { path -> [Self] in
      let dir = root.appendingPathComponent(path)
      return try Repairs.entries(dir).compactMap { Self($0, root: root) }
    }.sorted { $0.id < $1.id }
  }
  func recycle(
    root: URL = home,
    move: (URL) throws -> Void = { try fm.trashItem(at: $0, resultingItemURL: nil) }
  ) throws {
    try DryRun.requireLive()
    guard Self(url, root: root) == self else { throw CocoaError(.fileWriteNoPermission) }
    try move(url)
  }
}

struct CommandLinkReview: View {
  @ObservedObject private var simulation = DryRun.shared
  @Environment(\.dismiss) private var dismiss
  @State private var links = [CommandLink]()
  @State private var pending: CommandLink?
  @State private var message = ""
  @State private var checking = true
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(localized("Broken command links")).font(.title2.bold())
        Spacer()
        Button(localized("Done")) { dismiss() }.keyboardShortcut(.cancelAction)
      }
      Text(
        localized("Targets can be temporarily unavailable, especially on external drives. Only the link itself will move to Trash.")
      ).foregroundStyle(.secondary)
      if checking {
        ProgressView()
      } else if links.isEmpty && message.isEmpty {
        Text(localized("No broken user command links found."))
      }
      ScrollView {
        ForEach(links) { link in
          HStack {
            VStack(alignment: .leading) {
              Text(link.id).lineLimit(1).truncationMode(.middle)
              Text("→ " + link.destination).lineLimit(1).truncationMode(.middle).foregroundStyle(
                .secondary)
            }.help(link.id + "\n" + link.destination)
            Spacer()
            Button {
              NSWorkspace.shared.activateFileViewerSelecting([link.url])
            } label: {
              Image(systemName: "folder")
            }.help(localized("Show in Finder"))
            Button(DryRun.title(localized("Move link to Trash…"))) { if !DryRun.preview("Move link to Trash", link.id) { pending = link } }.buttonStyle(.bordered)
          }.padding(.vertical, 6)
        }
      }
      Text(message).foregroundStyle(.secondary)
    }.padding(24).frame(width: 650, height: 400)
      .task {
        do { links = try await Task.detached(priority: .utility) { try CommandLink.scan() }.value }
        catch { message = error.localizedDescription }
        checking = false
      }
      .alert(item: $pending) { link in
        Alert(
          title: Text(localized("Move this link to Trash?")),
          message: Text(link.id + "\n→ " + link.destination),
          primaryButton: .destructive(Text(localized("Move link to Trash"))) {
            do {
              try link.recycle()
              links.removeAll { $0.id == link.id }
              message = localized("Moved {value} to Trash.", link.url.lastPathComponent)
            } catch {
              message = "Could not move this link. Reopen the review to check its current state."
            }
          }, secondaryButton: .cancel())
      }
  }
}
