import SwiftUI

struct LykosBuild: Comparable {
  let version: String
  let build: String
  let url: URL
  let identifier: String
  var label: String { "v" + version + " (" + build + ")" }

  private static func parts(_ value: String) -> [Int]? {
    let fields = value.split(separator: ".", omittingEmptySubsequences: false)
    guard (1...4).contains(fields.count),
      fields.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) && Int($0) != nil })
    else { return nil }
    return fields.compactMap { Int($0) } + Array(repeating: 0, count: 4 - fields.count)
  }
  private let order: [Int]
  let preview: Bool

  private static func release(_ version: String, channel: Any?) -> (order: [Int], preview: Bool)? {
    let fields = version.lowercased().split(separator: "-", omittingEmptySubsequences: false)
    guard fields.count <= 2, let base = parts(String(fields[0])) else { return nil }
    let stages = ["alpha", "beta", "preview", "rc", "stable"]
    var stage = "stable"
    var sequence = 0
    if fields.count == 2 {
      guard let prefix = stages.dropLast().first(where: { fields[1].hasPrefix($0) }) else { return nil }
      stage = prefix
      var suffix = fields[1].dropFirst(prefix.count)
      if !suffix.isEmpty {
        if suffix.first == "." { suffix = suffix.dropFirst() }
        guard suffix.allSatisfy(\.isNumber), let number = Int(suffix) else { return nil }
        sequence = number
      }
    }
    if let channel {
      guard let name = (channel as? String)?.lowercased(), fields.count == 1 || name == stage
      else { return nil }
      stage = name
    }
    guard let rank = stages.firstIndex(of: stage) else { return nil }
    return (base + [rank, sequence], stage != "stable")
  }
  static func < (lhs: Self, rhs: Self) -> Bool { lhs.order.lexicographicallyPrecedes(rhs.order) }
  static func == (lhs: Self, rhs: Self) -> Bool { lhs.order == rhs.order }

  static func read(_ url: URL) -> Self? {
    let file = url.appendingPathComponent("Contents/Info.plist")
    guard url.pathExtension == "app", Catalog.directory(url),
      Catalog.directory(url.appendingPathComponent("Contents")),
      Catalog.directory(url.appendingPathComponent("Contents/MacOS")), CleanRules.regular(file),
      let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_048_576,
      let data = try? Data(contentsOf: file),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let identifier = info["CFBundleIdentifier"] as? String,
      let version = info["CFBundleShortVersionString"] as? String,
      let release = release(version, channel: info["LykosReleaseChannel"]),
      let build = info["CFBundleVersion"] as? String, let revision = parts(build),
      info["CFBundleExecutable"] as? String == "Lykos",
      CleanRules.regular(url.appendingPathComponent("Contents/MacOS/Lykos"))
    else { return nil }
    return Self(version: version, build: build, url: url, identifier: identifier,
                order: release.order + revision, preview: release.preview)
  }
  func newest(in folder: URL, includePreviews: Bool = false) throws -> Self? {
    let entries = try fm.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    return entries.compactMap { candidate -> Self? in
      guard candidate.path != url.path, let item = Self.read(candidate),
        item.identifier == identifier, includePreviews || !item.preview, item > self
      else { return nil }
      return item
    }.max()
  }
}

struct LocalUpdateCheck: View {
  @SessionSetting("previewUpdates") private var previewUpdates = false
  @State private var folder = Bundle.main.bundleURL.deletingLastPathComponent()
    .appendingPathComponent("Releases")
  @State private var latest: LykosBuild?
  @State private var message = ""
  @State private var checking = true
  @State private var request = UUID()
  private let installed = LykosBuild.read(Bundle.main.bundleURL)

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 14) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
        VStack(alignment: .leading, spacing: 4) {
          Text(appWindowName).font(.title2.bold())
          Text(installed?.label ?? localized("Version unavailable")).foregroundStyle(.secondary)
        }
        Spacer()
        if checking { ProgressView().controlSize(.small) }
      }
      Text(localized(previewUpdates ? "Local releases including previews" : "Local releases")).font(.headline)
      Text((folder.path as NSString).abbreviatingWithTildeInPath).font(
        .system(.caption, design: .monospaced)
      ).lineLimit(2).textSelection(.enabled)
      Text(message).fixedSize(horizontal: false, vertical: true)
      Text(
        localized("This build checks local app versions only. Verify the source before installing a new copy.")
      ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button(localized("Choose Folder…")) {
          let panel = NSOpenPanel()
          panel.canChooseFiles = false
          panel.canChooseDirectories = true
          panel.allowsMultipleSelection = false
          if panel.runModal() == .OK, let selected = panel.url {
            folder = selected
            request = UUID()
          }
        }
        Button(localized("Check Again")) { request = UUID() }
        Spacer()
        if let latest {
          Button(localized("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([latest.url]) }
        }
      }.buttonStyle(.bordered).disabled(checking)
    }.task(id: request) {
      checking = true
      latest = nil
      message = localized("Checking for newer builds…")
      defer { checking = false }
      guard let installed else {
        message = localized("Unable to read the installed version.")
        return
      }
      let target = folder
      do {
        let includePreviews = previewUpdates
        let found = try await Task.detached(priority: .utility) {
          try installed.newest(in: target, includePreviews: includePreviews)
        }
          .value
        guard !Task.isCancelled else { return }
        latest = found
        message =
          found.map {
            localized("Newer local build found  {value}", $0.label)
              + ($0.preview ? " · " + localized("Preview") : "")
          }
          ?? localized("No newer build of this edition was found in this folder.")
      } catch {
        message =
          (error as? CocoaError)?.code == .fileReadNoSuchFile
          ? localized("No Releases folder found. Choose a folder containing a newer copy of this app.")
          : error.localizedDescription
      }
    }
  }
}

struct AboutPanel: View {
  @ObservedObject var tools: ToolState
  @State private var credits = false
  private let planets: [(String, String, Int, String)] = [
    (
      "Earth", "earth_daymap", 0x53a4da,
      "Mountain rain washes old dust away.\nThe ebbing tide leaves all things new."
    ),
    ("Mars", "mars", 0xe06b48, "Red dust drifts across the plains.\nA fresh trail leads away."),
    (
      "Mercury", "mercury", 0xbfb4ac,
      "Closest to the sun, swiftest in flight.\nThe lightest touch, and nothing stalls."
    ),
    (
      "Jupiter", "jupiter", 0xe4ab79, "A giant turns beneath its clouds.\nSee what fills your disk."
    ),
    (
      "Sun", "sun", 0xffb727,
      "Light travels through the dark.\nEach pulse tells us how the day is going."
    ),
  ]
  var body: some View {
    GeometryReader { geo in
      let height = min(686, geo.size.height - 36)
      let row = (height - 186) / 5
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 18) {
          WolfMark(ink: .black).padding(12)
            .frame(width: 88, height: 88).background(.white, in: Circle())
            .accessibilityLabel("Lykos")
          VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
              Text("Lykos").font(.system(size: 31, weight: .bold, design: .serif))
                .accessibilityAddTraits(.isHeader)
              Text(
                "v" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
              ).font(.system(size: 12, design: .monospaced))
              if PersonalEdition.active {
                Text("Personal Edition").font(.caption.weight(.medium)).foregroundStyle(.secondary)
              }
            }
            Text(localized("Small steps, quiet work.\nA little more room on your Mac.")).font(
              .system(size: 14, weight: .medium, design: .serif)
            ).lineSpacing(4)
          }
        }.frame(height: 116)
        Spacer(minLength: 0)
        ForEach(planets.indices, id: \.self) { index in
          let p = planets[index]
          HStack(spacing: 18) {
            Globe(p.1)
              .saturation(p.1 == "sun" ? 1.35 : 1)
              .brightness(p.1 == "sun" ? 0.15 : (p.1 == "jupiter" ? 0.09 : 0))
              .frame(width: 61, height: 61).frame(width: 88)
              .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
            VStack(alignment: .leading, spacing: 5) {
              Text(localized(p.0)).font(.system(size: 18, weight: .bold, design: .serif))
                .foregroundStyle(Color(rgb: p.2))
              Text(localized(p.3)).font(.system(size: 14, weight: .medium, design: .serif))
                .lineSpacing(4).lineLimit(2).minimumScaleFactor(0.78)
            }
          }.frame(height: row).accessibilityElement(children: .combine)
        }
      }.foregroundStyle(.white.opacity(0.75)).padding(.horizontal, 40).padding(.top, 22).padding(
        .bottom, 20
      )
      .frame(width: 540, height: height, alignment: .topLeading)
      .background(ToolPanelFill())
      .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.09)))
      .overlay(alignment: .topTrailing) {
        Button(action: tools.close) {
          Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(
            width: 28, height: 28
          ).background(.white.opacity(0.1), in: Circle())
        }.accessibilityLabel(localized("Close")).padding(18)
      }
      .overlay(alignment: .bottomTrailing) {
        Button {
          credits.toggle()
        } label: {
          Image(systemName: "info.circle").foregroundStyle(.secondary).frame(width: 28, height: 28)
        }.accessibilityLabel(localized("Planet credits")).padding(14)
          .popover(isPresented: $credits) {
            VStack(alignment: .leading, spacing: 10) {
              Link(
                localized("Planet maps by Solar System Scope"),
                destination: URL(string: "https://www.solarsystemscope.com/textures/")!)
              Link(
                localized("Creative Commons Attribution 4.0 license"),
                destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
            }.padding(18)
          }
      }.shadow(radius: 25).position(x: geo.size.width / 2, y: geo.size.height / 2 + 3)
    }
  }
}
