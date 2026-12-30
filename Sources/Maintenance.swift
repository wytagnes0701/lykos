import SwiftUI

struct Job: Identifiable {
  let id: String, path: String, args: [String]
  static let repairs = [
    ("Restart Spotlight", "Spotlight"),
    ("Restart Notification Center", "NotificationCenter"),
    ("Restart input sources", "TextInputMenuAgent"),
    ("Restart Universal Clipboard", "sharingd"),
  ].map { Job(id: $0.0, path: "/usr/bin/killall", args: ["-u", NSUserName(), "-TERM", $0.1]) }
  static let extra = ["Dock", "SystemUIServer", "ControlCenter"].map {
    Job(id: "Restart " + $0, path: "/usr/bin/killall", args: ["-u", NSUserName(), "-TERM", $0])
  }
  static let startup = "Check login items and background services"
  static let windows = "Check old saved windows"
  static let permissions = "Check home folder permissions"
  static let periodic = "Run periodic maintenance"
  static let images = "Check mounted disk images"
  static let checks = Set([
    startup, windows, images, permissions, audit, "Check memory pressure", "Check Spotlight indexing",
    "Check local snapshots", "Check sleep assertions",
  ])
  static let compact = "Compact Mail and Messages data"
  static let purge = "Purge inactive physical memory"
  static let audit = "Check commands left by removed apps"
  static let registrations = "Remove deleted apps from Open With"
  // Stable ids keep saved reports compatible when the visible task name changes.
  var title: String {
    switch id {
    case "Refresh Quick Look generators": return "Rebuild QuickLook cache"
    case "Reset the thumbnail cache": return "Rebuild file thumbnails"
    default: return id
    }
  }
  var displayTitle: String { localized(title) }
  func outcome(success: Bool) -> String {
    if success { return "Completed" }
    // A diagnostic finding or a guarded database skip is not a failed command.
    return [Self.audit, Self.startup, Self.compact, Self.permissions].contains(id) ? "Needs attention" : "Failed"
  }
  var description: String {
    if path == "/usr/bin/killall" { return localized("Current user · {value}", args.last ?? "") }
    let text =
      switch id {
      case "Refresh Quick Look generators": "Reload Quick Look generators"
      case "Reset the thumbnail cache":
        "Reset the thumbnail cache so Finder regenerates previews on demand"
      case Self.compact: "Quit both apps first. Busy databases are skipped."
      case Self.audit: "Check personal command folders"
      case Self.purge, Self.periodic: "Requires administrator approval"
      case Self.startup: "Look for missing apps and broken launch agents"
      case Self.permissions: "Check ownership and access without changing files"
      case Self.windows: "Find saved window states older than 90 days"
      case Self.images: "List mounted read-only installers"
      case Self.registrations: "Refresh the Open With menu"
      default: ([path] + args).joined(separator: " ")
      }
    return localized(text)
  }
  func perform() -> (Bool, String) {
    guard !DryRun.active else { return (false, DryRun.banner) }
    switch id {
    case Self.startup: return Self.checkStartup(root: home, snapshot: StartupSnapshot.read())
    case Self.windows:
      let states: [URL]
      do { states = try Repairs.entries(home.appendingPathComponent("Library/Saved Application State")) }
      catch { return (false, error.localizedDescription) }
      let old = states.filter {
        Repairs.oldState($0) && !Exclusions.covers($0.path)
      }
      return (
        true,
        localized("{value} old saved window states. Use Review to inspect them.", String(old.count))
      )
    case Self.images:
      let result = command(path, args)
      guard result.0 else { return result }
      let images: [DiskImage]
      do { images = try DiskImage.parse(Data(result.1.utf8)).filter { $0.eligibleForReview() } }
      catch { return (false, error.localizedDescription) }
      return (
        true,
        localized(
          "{value} eligible disk images. Use Eject idle disk images to review them.",
          String(images.count))
      )
    case Self.compact: return Repairs.messagesAndMail()
    case Self.audit: return Repairs.auditLinks()
    case Self.permissions: return Self.checkPermissions(home)
    case Self.periodic:
      return SessionMode.authorize("/usr/sbin/periodic daily weekly monthly")
    case Self.purge: return SessionMode.authorize("/usr/sbin/purge")
    default: return command(path, args)
    }
  }
  static func checkPermissions(_ root: URL, uid: uid_t = getuid()) -> (Bool, String) {
    var info = stat()
    guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
      return (false, localized("Unavailable"))
    }
    let valid = info.st_uid == uid && access(root.path, R_OK | W_OK | X_OK) == 0
    return (valid, localized(valid ? "Completed" : "Needs attention"))
  }
  static func checkStartup(root: URL, snapshot: StartupSnapshot?) -> (Bool, String) {
    let definitions: [URL]
    do { definitions = try Repairs.entries(root.appendingPathComponent("Library/LaunchAgents")) }
    catch { return (false, error.localizedDescription) }
    let missing = definitions.filter {
      Repairs.missingTarget($0, root: root) && !Exclusions.covers($0.path)
    }
    let stale =
      snapshot?.permissions.keys.filter { path in
        guard path.hasPrefix("/Applications/") || path.hasPrefix(root.path + "/Applications/"),
          path.hasSuffix(".app"), !path.contains("\0"),
          URL(fileURLWithPath: path).standardizedFileURL.path == path
        else { return false }
        var info = stat()
        return lstat(path, &info) != 0 && errno == ENOENT
      }.sorted() ?? []
    var lines = [localized("{value} broken user launch agents.", String(missing.count))]
    if let snapshot {
      lines.append(
        localized("{value} missing background apps", String(stale.count)) + " · "
          + snapshot.checked.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Language.locale)))
    } else {
      lines.append(localized("No recent snapshot. Use Apps → Startup to load macOS records."))
    }
    lines +=
      missing.map(\.lastPathComponent).sorted()
      + stale.map { URL(fileURLWithPath: $0).lastPathComponent }
    return (missing.isEmpty && stale.isEmpty, lines.joined(separator: "\n"))
  }
  static let all =
    repairs + [
      Job(id: "Refresh Quick Look generators", path: "/usr/bin/qlmanage", args: ["-r"]),
      Job(id: "Reset the thumbnail cache", path: "/usr/bin/qlmanage", args: ["-r", "cache"]),
      Job(id: purge, path: "/usr/sbin/purge", args: []),
      Job(id: "Check memory pressure", path: "/usr/bin/memory_pressure", args: ["-Q"]),
      Job(id: compact, path: "/usr/sbin/lsof", args: []),
      Job(
        id: registrations,
        path:
          "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
        args: ["-gc"]),
      Job(id: audit, path: "/bin/ls", args: []),
      Job(id: startup, path: "/bin/ls", args: []),
      Job(id: windows, path: "/bin/ls", args: []),
      Job(id: permissions, path: "/usr/bin/stat", args: []),
      Job(id: periodic, path: "/usr/sbin/periodic", args: ["daily", "weekly", "monthly"]),
      Job(id: images, path: "/usr/bin/hdiutil", args: ["info", "-plist"]),
      Job(id: "Check Spotlight indexing", path: "/usr/bin/mdutil", args: ["-s", "/"]),
      Job(id: "Check indexing on all volumes", path: "/usr/bin/mdutil", args: ["-a", "-s"]),
      Job(id: "Check local snapshots", path: "/usr/bin/tmutil", args: ["listlocalsnapshots", "/"]),
      Job(id: "Check sleep assertions", path: "/usr/bin/pmset", args: ["-g", "assertions"]),
      Job(id: "Verify the startup disk", path: "/usr/sbin/diskutil", args: ["verifyVolume", "/"]),
      Job(id: "Check Homebrew configuration", path: "/opt/homebrew/bin/brew", args: ["doctor"]),
      Job(id: "Check for macOS updates", path: "/usr/sbin/softwareupdate", args: ["--list"]),
    ] + extra
}
@MainActor final class MaintenanceState: ObservableObject {
  private let defaults: UserDefaults
  static let outcomes = ["Completed", "Needs attention", "Failed", "Skipped"]
  private static let key = "lastMaintenanceSummary"
  @Published var finishedAt: Date?
  @Published var interrupted = false
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    guard let saved = defaults.dictionary(forKey: Self.key),
      let date = saved["date"] as? Date, date <= Date(),
      let statuses = saved["outcomes"] as? [String: String]
    else { return }
    let known = Set(Job.all.map(\.id))
    report = statuses.filter {
      known.contains($0.key) && Self.outcomes.contains($0.value)
    }
    if !report.isEmpty {
      finishedAt = date
      interrupted = saved["interrupted"] as? Bool ?? false
    }
  }
  func saveSummary(checkpoint plan: [Job]? = nil) {
    guard !DryRun.active else { return }
    let date = Date()
    let known = Set(Job.all.map(\.id))
    var outcomes = [String: String]()
    for (id, value) in report where known.contains(id) {
      let label = value.components(separatedBy: "\n")[0]
      if Self.outcomes.contains(label) { outcomes[id] = label }
    }
    // A restored in-flight operation may have changed the system. Do not
    // report success, rerun it, or persist its command output.
    if let plan {
      for job in plan where outcomes[job.id] == nil {
        outcomes[job.id] = report[job.id] == "Running…" ? "Needs attention" : "Skipped"
      }
    }
    guard !outcomes.isEmpty else { return }
    defaults.set(
      ["date": date, "outcomes": outcomes, "interrupted": interrupted || plan != nil], forKey: Self.key)
    if plan == nil { finishedAt = date }
  }
  // Capture exactly the confirmed jobs before scheduling anything. Keep the
  // execution loop shared with the fixture runner, including stop and recovery.
  @discardableResult
  func beginConfirmedRun(
    executable: @escaping (String) -> Bool = fm.isExecutableFile(atPath:),
    perform: @escaping @MainActor (Job) async -> (Bool, String) = { job in
      await Task.detached { job.perform() }.value
    }
  ) -> Task<Void, Never>? {
    let plan = Job.all.filter { selected.contains($0.id) }
    guard !running, !plan.isEmpty else { return nil }
    if DryRun.preview(PreviewReport("Optimize", plan.map { .init($0.section, $0.id, ([$0.path] + $0.args).joined(separator: " ")) })) { return nil }
    selected = Set(plan.map(\.id))
    finishedAt = nil
    interrupted = false
    stopping = false
    running = true
    report = [:]
    let operation = ActiveOperations.begin()
    return Task {
      defer { ActiveOperations.finish(operation) }
      for job in plan {
        if stopping || Task.isCancelled {
          interrupted = true
          report[job.id] = "Skipped"
          continue
        }
        guard executable(job.path) else {
          report[job.id] = "Skipped\n" + localized("This task is unavailable on this Mac.")
          continue
        }
        report[job.id] = "Running…"
        saveSummary(checkpoint: plan)
        let result = await perform(job)
        // AppleScript reports user cancellation of the administrator dialog as -128.
        if [Job.purge, Job.periodic].contains(job.id), !result.0, result.1.contains("(-128)") {
          report[job.id] = "Skipped\n" + localized("Stopped")
          stopping = true
          interrupted = true
        } else {
          report[job.id] = job.outcome(success: result.0) + "\n" + result.1
        }
        saveSummary(checkpoint: plan)
      }
      saveSummary()
      selected = []
      let count = completed
      if count > 0 {
        defaults.set(defaults.integer(forKey: "optimizedCount") + count, forKey: "optimizedCount")
      }
      Operations.record(operationSummary)
      stopping = false
      running = false
    }
  }
  func clearSummary() {
    if DryRun.preview("Optimize", "Clear report") { return }
    guard !running else { return }
    defaults.removeObject(forKey: Self.key)
    report = [:]
    finishedAt = nil
    interrupted = false
    selected = []
  }
  @Published var selected = Set<String>()
  @Published var running = false
  @Published var stopping = false
  func status(_ id: String) -> String {
    if let entry = report[id] { return String(entry.prefix { $0 != "\n" }) }
    // Tasks outside the confirmed plan remain selectable but have no outcome.
    return running && selected.contains(id) ? "Pending" : ""
  }
  func count(_ label: String) -> Int {
    report.keys.filter { status($0) == label }.count
  }
  var completed: Int { count("Completed") }
  var failed: Int { count("Failed") + count("Needs attention") }
  var needsReview: Bool {
    failed > 0 || (!report.isEmpty && completed == 0 && !running)
  }
  var operationSummary: String {
    let outcome = interrupted ? "stopped" : needsReview ? "needs attention" : "completed"
    return "Optimize \(outcome), completed \(completed), failed \(count("Failed")), "
      + "needs attention \(count("Needs attention")), skipped \(count("Skipped"))"
  }
  var progress: Double {
    let done = selected.filter { Self.outcomes.contains(status($0)) }.count
    return Double(done) / Double(max(1, selected.count))
  }
  var summary: String {
    Job.all.filter { report[$0.id] != nil }
      .map { $0.displayTitle + " — " + localized(status($0.id)) }.joined(separator: "\n")
  }
  var available: [Job] { Job.all.filter { fm.isExecutableFile(atPath: $0.path) } }
  var listed: [Job] {
    Job.all.filter {
      $0.id == Job.periodic || report[$0.id] != nil || selected.contains($0.id) || fm.isExecutableFile(atPath: $0.path)
    }
  }
  func visible(_ filter: String) -> [Job] {
    Job.groupedForReview(listed).filter { filter == "All" || status($0.id) == filter }
  }
  func retrySelection(_ filter: String, executable: (String) -> Bool = fm.isExecutableFile(atPath:))
    -> (status: String, ids: Set<String>)?
  {
    let statuses = filter == "All" ? ["Failed", "Needs attention"] : [filter]
    var fallback: (String, Set<String>)?
    for status in statuses where status == "Failed" || status == "Needs attention" {
      let matches = visible(status)
      let ids = Set(matches.filter { executable($0.path) }.map(\.id))
      if !ids.isEmpty { return (status, ids) }
      if !matches.isEmpty { fallback = (status, []) }
    }
    return fallback
  }
  var counts: String {
    var parts = [localized("{value} completed", String(completed))]
    if count("Failed") > 0 { parts.append(localized("{value} failed", String(count("Failed")))) }
    if count("Needs attention") > 0 {
      parts.append(localized("{value} need attention", String(count("Needs attention"))))
    }
    parts.append(localized("{value} skipped", String(count("Skipped"))))
    return parts.joined(separator: " · ")
  }
  @Published var report = [String: String]()
}
struct Maintenance: View {
  @ObservedObject private var simulation = DryRun.shared
  @ObservedObject var state: MaintenanceState
  let back: () -> Void
  @State var confirmed = false
  @State private var review: Repairs.Review?
  @State private var recovery = false
  @State var images = false
  @State private var links = false
  @State var copied = false
  @State private var filter = "All"
  @State private var hovered: String?
  @State private var expanded = Set<String>()
  var body: some View {
    VStack(spacing: 14) {
      HStack {
        Text(localized("Optimize details")).font(.system(size: 22, weight: .bold))
          .accessibilityAddTraits(.isHeader)
        Spacer()
        if let date = state.finishedAt {
          Text(
            (state.interrupted ? localized("Stopped") + " · " : "")
              + date.formatted(
                Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Language.locale))
          ).foregroundStyle(.secondary)
          Button(localized("Clear report")) {
            state.clearSummary()
            expanded.removeAll()
            filter = "All"
            copied = false
          }.buttonStyle(.bordered)
        }
        Button(action: back) { Image(systemName: "xmark.circle.fill").font(.title2) }.disabled(
          state.running
        ).accessibilityLabel(localized("Close")).help(localized("Close")).keyboardShortcut(
          .cancelAction)
      }
      HStack {
        Text(
          state.report.isEmpty && !state.running
            ? localized("Choose maintenance tasks to run")
            : state.counts
        ).foregroundStyle(.secondary)
        Spacer()
      }
      if state.running {
        HStack {
          ProgressView(value: state.progress).tint(.mint)
          Button(localized(state.stopping ? "Finishing current task…" : "Stop after current task"))
          {
            state.stopping = true
          }.disabled(state.stopping)
        }
      } else if !state.report.isEmpty {
        HStack {
          Button(localized(copied ? "Copied" : "Copy Report")) {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(state.summary, forType: .string)
          }
          Spacer()
          Picker(localized("Show tasks"), selection: $filter) {
            ForEach(["All"] + MaintenanceState.outcomes, id: \.self) { label in
              Text(localized(label)).tag(label)
            }
          }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 650)
          Spacer()
          if let retry = state.retrySelection(filter) {
            Button(
              localized(
                retry.status == "Failed" ? "Select failed tasks" : "Select tasks needing attention")
            ) {
              guard let current = state.retrySelection(retry.status), !current.ids.isEmpty else {
                return
              }
              filter = current.status
              state.selected = current.ids
            }.disabled(retry.ids.isEmpty)
          }
        }.buttonStyle(.bordered)
      }
      ScrollView {
        let jobs = state.visible(filter)
        if jobs.isEmpty && filter != "All" {
          VStack(spacing: 12) {
            Text(localized("No tasks in “{value}”", localized(filter))).foregroundStyle(.secondary)
            Button(localized("Show all tasks")) { filter = "All" }
          }.padding(32)
        }
        ForEach(Array(jobs.enumerated()), id: \.element.id) { index, job in
          if index == 0 || jobs[index - 1].section != job.section {
            HStack {
              Text(localized(job.section)).font(.headline).accessibilityAddTraits(.isHeader)
              Spacer()
            }.padding(.top, 16).padding(.bottom, 4)
            if job.section == "System maintenance" && filter == "All" {
              reviewActions
            }
          }
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Toggle(
                job.displayTitle,
                isOn: Binding(
                  get: { state.selected.contains(job.id) },
                  set: {
                    if $0 { state.selected.insert(job.id) } else { state.selected.remove(job.id) }
                  })
              ).toggleStyle(.checkbox).disabled(
                state.running || !fm.isExecutableFile(atPath: job.path))
              Spacer()
              if !fm.isExecutableFile(atPath: job.path) {
                Image(systemName: "exclamationmark.triangle")
                  .accessibilityLabel(localized("This task is unavailable on this Mac."))
                  .help(localized("This task is unavailable on this Mac."))
              }
              let status = state.status(job.id)
              Text(status.isEmpty ? job.description : localized(status))
                .font(.caption).multilineTextAlignment(.trailing)
                .foregroundStyle(
                  status == "Failed"
                    ? Color.red : status == "Needs attention" ? .orange : .secondary)
            }
            if let result = state.report[job.id],
              let output = result.split(separator: "\n", maxSplits: 1).dropFirst().first,
              !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
              DisclosureGroup(
                localized("Details"),
                isExpanded: Binding(
                  get: { expanded.contains(job.id) },
                  set: { if $0 { expanded.insert(job.id) } else { expanded.remove(job.id) } }
                )
              ) {
                Text(String(output)).textSelection(.enabled).font(.callout.monospaced())
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
          }.padding(.horizontal, 14).padding(.vertical, 12).background(
            .white.opacity(
              hovered == job.id ? 0.12 : state.selected.contains(job.id) ? 0.095 : 0.045),
            in: RoundedRectangle(cornerRadius: 9)
          )
          .onHover { inside in hovered = inside ? job.id : nil }
        }
      }
      HStack(spacing: 16) {
        Button(localized("Select checks")) {
          filter = "All"
          state.selected = Set(state.available.map(\.id)).intersection(Job.checks)
        }.disabled(state.running).help(
          localized("Select only local checks. No restarts, cache resets or database changes."))
        Button(localized("Clear selection")) { state.selected = [] }.disabled(
          state.running || state.selected.isEmpty)
        Spacer()
        Text(localized("{value} selected", String(state.selected.count))).foregroundStyle(
          .secondary)
        Button(DryRun.title(localized(state.running ? "Running…" : "Run selected tasks"))) {
          if DryRun.active { state.beginConfirmedRun() } else { confirmed = true }
        }.buttonStyle(Pill()).disabled(state.running || state.selected.isEmpty).opacity(
          state.running || state.selected.isEmpty ? 0.5 : 1
        )
        .alert(localized("Run selected maintenance?"), isPresented: $confirmed) {
          Button(localized("Cancel"), role: .cancel) {}
          Button(localized("Run selected tasks")) { run() }
        } message: {
          Text(
            (state.selected.isSubset(of: Job.checks)
              ? localized("These checks only inspect local information.")
              : localized(
                "Review your choices. Cache resets, service restarts and database changes take effect immediately."
              )) + " "
              + state.listed.filter { state.selected.contains($0.id) }.map(\.displayTitle).joined(
                separator: ", "))
        }
      }
    }.padding(26)
      .sheet(item: $review) { scope in RepairReview(review: scope) }
      .sheet(isPresented: $recovery) { OptimizeRecoveryReview() }
      .sheet(isPresented: $links) { CommandLinkReview() }
      .sheet(isPresented: $images) { ImageReview() }
  }

  private var reviewActions: some View {
    VStack(spacing: 8) {
      ForEach(Repairs.Review.allCases) { scope in
        reviewRow(scope.rawValue) { review = scope }
      }
      reviewRow("Eject idle disk images") { images = true }
      reviewRow("Broken command links") { links = true }
      reviewRow("Repairs and recovery") { recovery = true }
    }.disabled(state.running)
  }
  private func reviewRow(_ title: String, action: @escaping () -> Void) -> some View {
    HStack {
      Image(systemName: "list.bullet.rectangle").foregroundStyle(.secondary)
      Text(localized(title))
      Spacer()
      Button(localized("Review…"), action: action).buttonStyle(.bordered)
        .accessibilityLabel(localized(title) + " · " + localized("Review"))
        .help(localized("Review individual items separately from the selected tasks"))
    }.padding(.horizontal, 14).padding(.vertical, 8)
      .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
  }
  func run() {
    expanded.removeAll()
    copied = false
    filter = "All"
    state.beginConfirmedRun()
  }
}

extension Job {
  // Group only the review. Retain the original execution order.
  static func groupedForReview(_ jobs: [Job]) -> [Job] {
    let groups = Dictionary(grouping: jobs, by: \.section)
    var seen = Set<String>()
    return jobs.flatMap { job in
      seen.insert(job.section).inserted ? groups[job.section, default: []] : []
    }
  }
  var section: String {
    if Self.repairs.contains(where: { $0.id == id }) { return "Glitch fixes" }
    if Self.extra.contains(where: { $0.id == id }) { return "Additional interface services" }
    switch id {
    case Self.compact, Self.registrations, Self.audit: return "System databases"
    case Self.startup, Self.windows, Self.images: return "System maintenance"
    case "Check Spotlight indexing", "Check indexing on all volumes": return "Spotlight search"
    case "Refresh Quick Look generators", "Reset the thumbnail cache", Self.purge,
      "Check memory pressure":
      return "Quick Look & memory"
    default: return "System maintenance"
    }
  }
}
