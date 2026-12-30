import SwiftUI

extension Proc {
  var hasCurrentLifetime: Bool {
    guard let launchTime, launchTime > 0, let pid = Int32(exactly: id), pid > 0 else { return false }
    var current: UInt64 = 0
    return processEnergy(pid, &current) >= 0 && current == launchTime
  }
  var revealPath: String? {
    if let path = bundlePath ?? executablePath { return path }
    guard id == displayPID, let facts = TaskFacts.read(id), hasCurrentLifetime else { return nil }
    return facts.executable
  }
}

// Follow the group leader across samples even when another helper becomes largest.
struct ProcessPin: Hashable {
  let key: String
  let pid: Int
  let start: UInt64?
  let executable: String
  init(_ row: Proc) {
    key = row.groupKey
    pid = row.id
    start = row.launchTime
    executable = row.executableName
  }
  static func ordered(_ rows: [Proc], pins: Set<Self>) -> [Proc] {
    guard !pins.isEmpty else { return rows }
    var pinned = [Proc]()
    var rest = [Proc]()
    for row in rows {
      if pins.contains(Self(row)) { pinned.append(row) } else { rest.append(row) }
    }
    return pinned + rest
  }
}

struct ProcessQuitPrompt {
  let name: String
  let forced: Bool

  var title: String { localized(forced ? "Force quit {value}?" : "Quit {value}?", name) }
  var action: String { localized(forced ? "Force Quit" : "Terminate") }
  var explanation: String {
    localized(forced ? "Unsaved work will be lost." : "The app will be asked to quit normally.")
  }
}

struct ProcessQuitRequest: Identifiable {
  var prompt: ProcessQuitPrompt { ProcessQuitPrompt(name: name, forced: forced) }
  var explanation: String { "PID " + String(facts.pid) + " · " + prompt.explanation }
  let id = UUID()
  let facts: TaskFacts
  let path: String
  let name: String
  let forced: Bool
  @MainActor var target: NSRunningApplication? {
    guard let app = facts.terminableApp(), app.bundleURL?.path == path else { return nil }
    return app
  }
  @MainActor static func make(_ row: Proc, forced: Bool) -> Self? {
    // Never redirect a helper's displayed PID to its parent application.
    guard row.id == row.displayPID, let path = row.bundlePath,
      let facts = TaskFacts.read(row.id), row.hasCurrentLifetime
    else { return nil }
    let request = Self(facts: facts, path: path, name: row.name, forced: forced)
    return request.target == nil ? nil : request
  }
}

struct ProcessActions: View {
  let row: Proc
  let pinned: Bool
  let pin: () -> Void
  let inspect: () -> Void
  let confirm: (ProcessQuitRequest) -> Void
  var closeMenu: (() -> Void)? = nil
  @Environment(\.dismiss) private var dismiss
  @State private var hover = ""
  private func action(
    _ title: String, _ icon: String, enabled: Bool = true,
    perform: @escaping () -> Void
  ) -> some View {
    Button {
      if let closeMenu { closeMenu() } else { dismiss() }
      perform()
    } label: {
      HStack(spacing: 8) {
        Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary)
        Text(localized(title)).font(.system(size: 13, weight: .medium)).lineLimit(1)
          .minimumScaleFactor(0.72)
        Spacer(minLength: 0)
      }.padding(.horizontal, 7).frame(height: 28)
        .background(
          .white.opacity(hover == title && enabled ? 0.11 : 0),
          in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(!enabled)
      .onHover { inside in hover = inside ? title : "" }
  }
  func copy(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
  }
  var body: some View {
    let path = row.revealPath ?? ""
    let quit = ProcessQuitRequest.make(row, forced: false)
    VStack(spacing: 0) {
      action(pinned ? "Unpin Row" : "Pin Row", pinned ? "pin.slash" : "pin", perform: pin)
      Divider().padding(.vertical, 4)
      action("Why is this running?", "lightbulb", perform: inspect)
      action("Reveal in Finder", "folder", enabled: !path.isEmpty) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
      }
      Divider().padding(.vertical, 4)
      action("Copy Process Name", "doc.on.doc") { copy(row.name) }
      action("Copy PID", "number.square") { copy(String(row.displayPID)) }
      Divider().padding(.vertical, 4)
      action("Terminate", "rectangle.portrait.and.arrow.right", enabled: quit != nil) {
        if let quit { confirm(quit) }
      }
      action("Force Quit", "xmark.octagon", enabled: quit != nil) {
        if let request = ProcessQuitRequest.make(row, forced: true) { confirm(request) }
      }
    }.frame(width: 185).padding(6)
  }
}

struct ProcessMenuTarget {
  let row: Proc
  let point: CGPoint
  let members: [Proc]
}

struct ProcessRowFrames: PreferenceKey {
  static let defaultValue: [ProcessPin: Anchor<CGRect>] = [:]
  static func reduce(
    value: inout [ProcessPin: Anchor<CGRect>], nextValue: () -> [ProcessPin: Anchor<CGRect>]
  ) {
    value.merge(nextValue()) { _, new in new }
  }
}
