import SwiftUI

struct TaskFacts {
  let pid: Int
  let snapshot: ProcessSnapshot
  let executable: String
  let directory: String
  var parentName = ""
  var ancestors: [String] = []
  var service = ""
  var reason = ""
  var serviceLabel: String {
    guard service.hasPrefix("application.") else { return service }
    let full = String(service.dropFirst("application.".count))
    let parts = full.split(separator: ".")
    guard parts.count > 3, parts.suffix(2).allSatisfy({ UInt64($0) != nil }) else { return full }
    return parts.suffix(3).joined(separator: ".")
  }
  var fileCapacity: String {
    snapshot.descriptorCapacity > 0 ? String(snapshot.descriptorCapacity) : localized("Unavailable")
  }
  var descriptorHelp: String {
    let count = snapshot.descriptors < 0 ? localized("Unavailable") : String(snapshot.descriptors)
    return localized("macOS descriptor list capacity") + "  " + fileCapacity + "\n"
      + localized("Open descriptors") + "  " + count
  }
  var owner: String { snapshot.owner == getuid() ? NSUserName() : "UID " + String(snapshot.owner) }
  var started: Date { Date(timeIntervalSince1970: Double(snapshot.start)) }
  static func read(_ pid: Int) -> TaskFacts? {
    guard pid > 0, pid <= Int(Int32.max) else { return nil }
    var info = ProcessSnapshot()
    var path = [CChar](repeating: 0, count: 4096)
    var folder = path
    guard inspectTask(Int32(pid), &info, &path, &folder, 4096) == 1 else { return nil }
    return Self(
      pid: pid, snapshot: info, executable: String(cString: path),
      directory: String(cString: folder))
  }
  static func load(_ pid: Int) -> TaskFacts? {
    guard var facts = read(pid) else { return nil }
    if let parent = read(Int(facts.snapshot.parent)), !parent.executable.isEmpty {
      facts.parentName = URL(fileURLWithPath: parent.executable).lastPathComponent
    } else if facts.snapshot.parent == 1 {
      facts.parentName = "launchd"
    }
    var cursor = facts.snapshot.parent
    var seen = Set([Int32(pid)])
    while cursor > 0, seen.insert(cursor).inserted, facts.ancestors.count < 4 {
      if cursor == 1 {
        facts.ancestors.insert("launchd 1", at: 0)
        break
      }
      guard let parent = read(Int(cursor)) else {
        facts.ancestors.insert("PID " + String(cursor), at: 0)
        break
      }
      let name =
        parent.executable.isEmpty
        ? "PID" : URL(fileURLWithPath: parent.executable).lastPathComponent
      facts.ancestors.insert(name + " " + String(cursor), at: 0)
      cursor = parent.snapshot.parent
    }
    if facts.snapshot.parent == 1 {
      for row in command("/bin/launchctl", ["list"]).1.split(separator: "\n") {
        let fields = row.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
        if fields.count == 3 && Int(fields[0]) == pid {
          facts.service = String(fields[2])
          if facts.snapshot.owner == getuid(), !facts.service.contains("/") {
            let result = command("/bin/launchctl", ["blame", "gui/\(getuid())/\(facts.service)"])
            if result.0, let line = result.1.split(separator: "\n").first {
              facts.reason = String(line.prefix(160))
            }
          }
          break
        }
      }
    }
    return facts
  }
  static func inspect(_ row: Proc) -> (TaskFacts?, ProcessOverview?) {
    let facts = load(row.id)
    let overview = facts == nil ? ProcessOverview.read(row) : nil
    // The sampled PID may have been reused before or during the lookup.
    // Protected services without a launch time remain display-only.
    guard row.launchTime == nil || row.hasCurrentLifetime else { return (nil, nil) }
    return (facts, overview)
  }
  func matches(_ other: TaskFacts) -> Bool {
    pid == other.pid && snapshot.start == other.snapshot.start
      && snapshot.micros == other.snapshot.micros
      && snapshot.owner == other.snapshot.owner && executable == other.executable
  }
  @MainActor func terminableApp() -> NSRunningApplication? {
    guard snapshot.owner == getuid(), pid != getpid(), pid > 1,
      let app = NSRunningApplication(processIdentifier: pid_t(pid)),
      app.activationPolicy == .regular,
      let path = app.bundleURL?.path, !path.hasPrefix("/System/"), !app.isTerminated,
      let current = Self.read(pid), matches(current)
    else { return nil }
    return app
  }
  var metadata: [(String, String)] {
    let io =
      snapshot.ioAvailable == 1
      ? localized("Read {value}", size(Int64(clamping: snapshot.readBytes))) + " · "
        + localized("Write {value}", size(Int64(clamping: snapshot.writtenBytes)))
      : localized("Unavailable")
    let age = max(0, Int(-started.timeIntervalSinceNow))
    let duration =
      age >= 86400
      ? "\(age/86400)d \(age%86400/3600)h"
      : age < 3600 ? "\(age/60)m" : "\(age/3600)h \(age%3600/60)m"
    return [
      ("Threads", String(snapshot.threads)),
      ("Open Files", snapshot.descriptors < 0 ? localized("Unavailable") : String(snapshot.descriptors)),
      ("Started", duration),
      (
        "Parent",
        parentName.isEmpty ? "PID \(snapshot.parent)" : "\(parentName) · \(snapshot.parent)"
      ),
      ("launchd service", service.isEmpty ? "—" : service), ("Disk I/O", io),
      ("Executable", executable.isEmpty ? localized("Unavailable") : executable),
      ("Working Directory", directory.isEmpty ? localized("Unavailable") : directory),
    ]
  }
}

// Display-only fallback for system services without proc_taskallinfo access.
// Never turn this snapshot into a TaskFacts identity or a termination target.
struct ProcessOverview {
  let owner: String
  let parent: Int
  let elapsed: String
  let children: Int
  let executable: String

  var metadata: [(String, String)] {
    [
      ("Parent", parent == 1 ? "launchd 1" : "PID " + String(parent)),
      ("Children", String(children)), ("Started", elapsed), ("Executable", executable),
    ]
  }

  init?(_ line: String, row: Proc, children: Int) {
    let fields = line.split(maxSplits: 4, whereSeparator: { $0.isWhitespace })
    guard fields.count == 5, Int(fields[0]) == row.id, let parent = Int(fields[1]),
      let path = row.executablePath, fields[4] == path, children >= 0 else { return nil }
    let parts = fields[3].split(separator: "-")
    guard let time = parts.last, parts.count <= 2 else { return nil }
    let clock = time.split(separator: ":")
    guard (2...3).contains(clock.count), clock.allSatisfy({ Int($0) != nil }),
      let days = Int(parts.count == 2 ? parts[0] : "0"),
      let hours = Int(clock.count == 3 ? clock[0] : "0"),
      let minutes = Int(clock[clock.count - 2]) else { return nil }
    elapsed = days > 0 ? "\(days)d \(hours)h" : hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    self.parent = parent
    self.children = children
    owner = String(fields[2])
    executable = path
  }

  static func read(_ row: Proc) -> Self? {
    guard row.id > 0, row.executablePath != nil else { return nil }
    let result = command("/bin/ps", ["-p", String(row.id), "-o", "pid=,ppid=,user=,etime=,comm="])
    guard result.0, let line = result.1.split(separator: "\n").first else { return nil }
    let parents = command("/bin/ps", ["-A", "-o", "ppid="])
    guard parents.0 else { return nil }
    return Self(String(line), row: row, children: parents.1.split(whereSeparator: { $0.isWhitespace })
      .filter { Int($0) == row.id }.count)
  }
}

struct ProcessInspectorOverlay: ViewModifier {
  @Binding var inspection: ProcessInspection?
  func body(content: Content) -> some View {
    content
      .disabled(inspection != nil)
      .allowsHitTesting(inspection == nil)
      .accessibilityHidden(inspection != nil)
      .overlay {
        if let item = inspection {
          GeometryReader { proxy in
            ZStack {
              Color.black.opacity(0.20).onTapGesture { inspection = nil }
              ProcessDetails(group: item.group, members: item.members) { inspection = nil }
                .id(item.id).buttonStyle(.plain)
                .frame(maxHeight: max(1, proxy.size.height - 48))
                .accessibilityAddTraits(.isModal)
            }
          }.ignoresSafeArea()
        }
      }
  }
}

private struct InspectorAction: ButtonStyle {
  @Environment(\.isEnabled) var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 11.5, weight: .semibold))
      .lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 12).frame(minHeight: 24)
      .background(.white.opacity(configuration.isPressed ? 0.16 : 0.075), in: Capsule())
      .contentShape(Capsule()).opacity(enabled ? 1 : 0.45)
  }
}

// The inspector owns a fixed snapshot. Keep its first rows mounted and insert
// only the remaining indices, without passing a changing ArraySlice to SwiftUI.
struct InspectorMemberLayout {
  let initial: Range<Int>
  let remaining: Range<Int>
  init(count: Int) {
    let split = min(6, count)
    initial = 0..<split
    remaining = split..<count
  }
}

private struct InspectorMembers: View {
  let members: [Proc]
  let selectedID: Int?
  let select: (Proc) -> Void
  @State private var expanded = false

  private func row(_ member: Proc) -> some View {
    Button {
      select(member)
    } label: {
      HStack {
        Text(member.executableName).lineLimit(1)
        Spacer()
        Text(String(member.id)).frame(width: 60, alignment: .trailing)
        Text(String(format: "%.1f%%", member.cpu)).frame(width: 58, alignment: .trailing)
        Text(StatusReading.memory(member.rss)).frame(width: 74, alignment: .trailing)
      }.contentShape(Rectangle()).foregroundStyle(member.id == selectedID ? Color.mint : .white)
    }.accessibilityLabel(member.executableName + " PID " + String(member.id))
      .accessibilityValue(String(format: "%.1f%%, ", member.cpu) + StatusReading.memory(member.rss))
      .help("Why is this running?")
  }

  var body: some View {
    let layout = InspectorMemberLayout(count: members.count)
    VStack(spacing: 8) {
      ForEach(layout.initial, id: \.self) { index in row(members[index]) }
      if expanded {
        ForEach(layout.remaining, id: \.self) { index in row(members[index]) }
      }
      if !layout.remaining.isEmpty {
        let count = layout.remaining.count
        let more = count == 1 ? localized("1 more process")
          : localized("{value} more processes", String(count))
        Button {
          expanded.toggle()
        } label: {
          HStack {
            Text(expanded ? localized("Show fewer processes") : more)
            Spacer()
            if !expanded {
              Text(StatusReading.memory(layout.remaining.reduce(Int64(0)) { $0 + members[$1].rss }))
            }
          }.contentShape(Rectangle())
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

struct ProcessDetails: View {
  @ObservedObject private var simulation = DryRun.shared
  let group: Proc
  let members: [Proc]
  let close: () -> Void
  @State private var selected: Proc?
  @State private var facts: TaskFacts?
  @State private var overview: ProcessOverview?
  @State private var ready = false
  @State private var forced = false
  @State private var confirming = false
  @State private var failure = ""
  @State private var copied = false
  var current: Proc {
    selected ?? members.first(where: { $0.id == group.displayPID }) ?? members.first ?? group
  }
  var title: String { selected?.executableName ?? group.name }
  var summary: String {
    let count = selected == nil && members.count > 1 ? localized("{value} processes", String(members.count)) + " · " : "PID \(current.id) · "
    let totals = selected ?? group
    return count + String(format: "CPU %.1f%% · MEM ", totals.cpu)
      + StatusReading.memory(totals.rss)
      + ((facts?.owner ?? overview?.owner).map { " · " + $0 } ?? "")
      + (facts?.snapshot.parent == 1 || overview?.parent == 1
        ? " · " + localized("Managed by a macOS background service")
        : (members.count > 1 ? " · " + localized("Part of {value}", group.name) : ""))
  }
  var activeTarget: NSRunningApplication? {
    guard let facts, facts.pid == current.id, current.hasCurrentLifetime,
      let app = facts.terminableApp(),
      let bundle = current.bundlePath, app.bundleURL?.path == bundle
    else { return nil }
    return app
  }
  var location: String { facts?.executable ?? current.executablePath ?? current.bundlePath ?? "" }
  func field(_ pair: (String, String), help: String? = nil) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(localized(pair.0)).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(0.72))
      Text(pair.1).font(
        .system(
          size: 11.5,
          design: pair.0 == "Executable" || pair.0 == "Working Directory" ? .monospaced : .default)
      ).lineLimit(pair.0 == "Executable" ? 3 : 1).truncationMode(.middle).textSelection(.enabled)
        .help(help ?? pair.1)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  private var titleBar: some View {
    HStack {
      if !location.isEmpty {
        Image(nsImage: NSWorkspace.shared.icon(forFile: group.bundlePath ?? location)).resizable()
          .frame(
            width: 34, height: 34)
      }
      Text(title).font(.system(size: 18, weight: .bold, design: .rounded))
        .lineLimit(1).accessibilityAddTraits(.isHeader)
      Spacer()
      Button(action: close) {
        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
          .frame(width: 28, height: 28).background(.white.opacity(0.085), in: Circle())
          .contentShape(Circle())
      }.accessibilityLabel("Close").keyboardShortcut(.cancelAction)
    }
  }
  private var detailRows: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 13) {
        if selected != nil {
          Button {
            selected = nil
            copied = false
          } label: {
            Label(group.name, systemImage: "chevron.left").lineLimit(1)
          }.foregroundStyle(.cyan)
        }
        if let facts {
          HStack {
            if !facts.ancestors.isEmpty {
              let path = facts.ancestors.joined(separator: "  ›  ")
              Text(path).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary).help(path)
              Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            Text(current.executableName).lineLimit(1).fontWeight(.semibold)
            Text(String(current.id)).foregroundStyle(.secondary)
          }
          let fields = facts.metadata
          HStack {
            field(fields[0])
            field(("Open Files", facts.fileCapacity), help: facts.descriptorHelp)
            field(fields[2])
            Spacer(minLength: 120)
          }.padding(.vertical, 5)
          if !facts.service.isEmpty {
            HStack {
              if !facts.reason.isEmpty { field(("launchd reason", facts.reason)) }
              field(("launchd service", facts.serviceLabel), help: facts.service)
            }
          }
          field(fields[5]).padding(.vertical, 4)
          field(fields[6])
          field(fields[7]).padding(.vertical, 4)
        } else if let overview {
          HStack {
            Text(overview.parent == 1 ? "launchd 1" : "PID " + String(overview.parent))
              .foregroundStyle(.white.opacity(0.75))
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
            Text(current.executableName).fontWeight(.semibold)
            Text(String(current.id)).foregroundStyle(.white.opacity(0.75))
          }
          HStack {
            field(("Children", String(overview.children)))
            field(("Started", overview.elapsed))
            Spacer(minLength: 260)
          }.padding(.vertical, 5)
          field(("Executable", overview.executable))
        } else if ready {
          if let executable = current.executablePath {
            field(("Executable", executable))
          }
          Text("This process exited or its details are unavailable.").foregroundStyle(.secondary)
        } else {
          ProgressView().controlSize(.small)
        }
        if members.count > 1 {
          Text("Processes").font(.caption.bold()).foregroundStyle(.white.opacity(0.72))
          InspectorMembers(members: members, selectedID: selected?.id) { member in
            copied = false
            selected = member
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  private var actions: some View {
    HStack {
      Spacer()
      Button(localized(copied ? "Copied" : "Copy Summary")) {
        let paste = NSPasteboard.general
        paste.clearContents()
        let metadata = facts?.metadata ?? overview?.metadata ?? []
        var rows = metadata.map { localized($0.0) + "  " + $0.1 }
        if metadata.isEmpty, let executable = current.executablePath {
          rows.append(localized("Executable") + "  " + executable)
        }
        if let facts {
          if !facts.reason.isEmpty { rows.append(localized("launchd reason") + "  " + facts.reason) }
          rows.insert(
            (facts.ancestors + [current.executableName + " " + String(current.id)]).joined(
              separator: " › "), at: 0)
        }
        if selected == nil && members.count > 1 {
          rows += members.map {
            $0.executableName + " · PID " + String($0.id) + " · " + StatusReading.memory($0.rss)
          }
        }
        copied = paste.setString(
          ([title + " · PID " + String(current.id), summary] + rows).joined(separator: "\n"),
          forType: .string)
      }.disabled(!ready)
      Button("Show in Finder") {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: location)])
      }.disabled(location.isEmpty)
      if facts != nil {
        Group {
          Button(DryRun.title("Terminate")) {
            forced = false
            confirming = true
          }
          Button(DryRun.title("Force Quit")) {
            forced = true
            confirming = true
          }.foregroundStyle(.red)
        }.disabled(activeTarget == nil)
      }
    }.buttonStyle(InspectorAction())
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      titleBar
      Rectangle().fill(.white.opacity(0.06)).frame(height: 1).padding(.horizontal, -20)
      Text(summary).help(summary).font(.system(size: 11.5)).lineLimit(1).foregroundStyle(.white.opacity(0.75))
      detailRows
      if !failure.isEmpty { Text(failure).foregroundStyle(.orange) }
      actions
    }.font(.system(size: 12)).padding(.horizontal, 20).padding(.vertical, 19)
    .frame(width: 580).frame(maxHeight: members.count > 1 ? 674 : 450)
    .background(
      LinearGradient(colors: [Color(rgb: 0x504e3d), Color(rgb: 0x302b21), Color(rgb: 0x29251c)],
                     startPoint: .top, endPoint: .bottom).opacity(0.77),
      in: RoundedRectangle(cornerRadius: 22))
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
    .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.1)).allowsHitTesting(false))
    .shadow(color: .black.opacity(0.25), radius: 22, y: 8)
    .task(id: ProcessPin(current)) {
      facts = nil
      overview = nil
      ready = false
      failure = ""
      copied = false
      let row = current
      let (value, fallback) = await Task.detached(priority: .utility) {
        TaskFacts.inspect(row)
      }.value
      guard !Task.isCancelled else { return }
      facts = value
      overview = fallback
      ready = true
    }
    .alert(ProcessQuitPrompt(name: title, forced: forced).title, isPresented: $confirming) {
      Button("Cancel", role: .cancel) {}
      Button(DryRun.title(ProcessQuitPrompt(name: title, forced: forced).action), role: .destructive) {
        if DryRun.preview("Quit app", activeTarget?.localizedName ?? "Application") { return }
        guard let app = activeTarget, forced ? app.forceTerminate() : app.terminate()
        else {
          failure = localized("Could not quit this app. Check Activity Monitor.")
          return
        }
        close()
      }
    } message: {
      Text(ProcessQuitPrompt(name: title, forced: forced).explanation)
    }
  }
}
