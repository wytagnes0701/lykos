import SwiftUI

@MainActor func chooseFolder(_ store: Store) {
  let panel = NSOpenPanel()
  panel.canChooseFiles = false
  panel.canChooseDirectories = true
  panel.prompt = "Analyze"
  if panel.runModal() == .OK, let url = panel.url { store.scan("Analyze", url) }
}
struct Tile: Identifiable {
  let id: Int, rect: CGRect
  static func leading(_ rows: [Item], total: Int64, homeView: Bool) -> [Item] {
    guard homeView else { return Array(rows.prefix(8)) }
    let visible = rows.prefix(8).prefix { Double($0.diskBytes) >= Double(total) * 0.01 }
    return Array(rows.prefix(max(1, visible.count)))
  }
  // Keep adjacent tiles together while adding another improves the worst aspect ratio.
  static func homeLayout(_ weights: [Double], in bounds: CGRect) -> [Tile] {
    let total = weights.reduce(0, +)
    guard total > 0, bounds.width > 0, bounds.height > 0 else { return [] }
    let areas = weights.map { $0 / total * bounds.width * bounds.height }
    var result = [Tile]()
    var remaining = bounds
    var start = 0
    while start < areas.count {
      let vertical = remaining.width >= remaining.height
      let short = vertical ? remaining.height : remaining.width
      var end = start
      var sum = 0.0, low = Double.infinity, high = 0.0, worst = Double.infinity
      while end < areas.count {
        let next = sum + areas[end]
        let width = next / short
        let score = max(width * width / min(low, areas[end]), max(high, areas[end]) / (width * width))
        if end > start && score > worst { break }
        low = min(low, areas[end])
        high = max(high, areas[end])
        worst = score
        sum = next
        end += 1
      }
      let thickness = end == areas.count ? (vertical ? remaining.width : remaining.height) : sum / short
      let (strip, rest) = remaining.divided(atDistance: thickness, from: vertical ? .minXEdge : .minYEdge)
      var space = strip
      for index in start..<end {
        let (tile, tail) = space.divided(atDistance: areas[index] / thickness,
                                        from: vertical ? .minYEdge : .minXEdge)
        result.append(Tile(id: index, rect: index == end - 1 ? space : tile))
        space = tail
      }
      remaining = rest
      start = end
    }
    return result
  }
  static func layout(_ weights: [Double], in rect: CGRect, base: Int = 0) -> [Tile] {
    guard weights.count > 1 else { return weights.isEmpty ? [] : [Tile(id: base, rect: rect)] }
    let total = weights.reduce(0, +)
    var n = 1
    var part = weights[0]
    while n < weights.count - 1 && part + weights[n] / 2 < total / 2 {
      part += weights[n]
      n += 1
    }
    let wide = rect.width > rect.height
    let (a, b) = rect.divided(
      atDistance: (wide ? rect.width : rect.height) * part / total,
      from: wide ? .minXEdge : .minYEdge)
    return layout(Array(weights.prefix(n)), in: a, base: base)
      + layout(Array(weights.dropFirst(n)), in: b, base: base + n)
  }
}
private struct ChangeAnchor: PreferenceKey {
  static let defaultValue: Anchor<CGRect>? = nil
  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = nextValue() ?? value
  }
}

struct Explorer: View {
  @SessionSetting("diskBannerDismissed") private var diskReminderDismissed = false
  @Environment(\.diskAccess) private var diskAccess
  @ObservedObject var store: Store
  var bannerVisible = false
  var exitRequest = 0
  var reviewClean: () -> Void
  var outerEscape: () -> Bool? = { nil }
  @State var confirm = false
  @State private var actionTarget: DiskActionTarget?
  @State private var priorSelection: Set<String>?
  @State var largest = false
  var listView: Bool { !store.mapView }
  var totalLabel: String {
    // A cached preview can exceed the fresh allocation after a descendant shrinks.
    if store.busy && !store.scanned && store.incompleteDisk {
      return DiskText.amount(store.diskTotal, partial: true)
    }
    return ((store.busy && !store.scanned) || store.incompleteDisk ? "≥ " : "")
      + size(store.diskTotal)
  }
  func label(_ item: Item) -> String { item.id == home.path && whole ? "Users/" + item.name : item.name }
  var whole: Bool { store.folder.path == "/" }
  private func mapSize(_ item: Item) -> String {
    if store.sizing(item) {
      return localized("Sizing") + " · " + size(item.diskBytes)
    }
    return (item.partial ? "≥ " : "") + size(item.diskBytes)
  }
  private func rowAmount(_ item: Item) -> String {
    if needsAccess(item) {
      return localized(diskAccess.suggestSettings ? "Needs disk access" : "Unmeasured")
    }
    return mapSize(item)
  }
  private func needsAccess(_ item: Item) -> Bool {
    item.partial && item.diskBytes == 0 && item.stamp.directory && !store.busy
  }
  private func overviewSymbol(_ item: Item) -> String {
    if needsAccess(item) { return "lock" }
    if !item.stamp.directory { return "doc" }
    if store.folder.path == home.path && [".gradle", ".cache"].contains(item.name) {
      return "chevron.left.forwardslash.chevron.right"
    }
    return "folder"
  }
  private func overviewColor(_ item: Item?, index: Int) -> Color {
    guard store.folder.path == home.path else { return Color(rgb: palette[index]) }
    guard let item else { return Color(rgb: 0x998676) }
    if !item.stamp.directory { return Color(rgb: 0x69819a) }
    if overviewSymbol(item) != "folder" { return Color(rgb: 0x688f60) }
    if item.name.hasPrefix(".") { return Color(rgb: 0x958590) }
    return Color(rgb: item.name == "Library" ? 0xa37c66 : 0xb18044)
  }
  private var overviewList: some View {
    let groups = DiskCollector.overviewRows(store.rows, expanded: whole || store.busy
      || store.expandedDiskFolders.contains(store.folder.path))
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 11) {
        ForEach(groups.visible) { item in folderRow(item) }
        if !groups.small.isEmpty {
          let bytes = groups.small.reduce(Int64(0)) { $0 + $1.diskBytes }
          let title = DiskText.count(groups.small.count, smaller: true)
          Button {
            store.expandedDiskFolders.insert(store.folder.path)
          } label: {
            HStack {
              Image(systemName: "square.stack.3d.up")
              VStack(alignment: .leading) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(size(bytes)).font(.caption)
              }
              Spacer()
              Image(systemName: "chevron.down").font(.caption)
            }.frame(height: 40).contentShape(Rectangle())
          }.accessibilityLabel(title)
            .accessibilityValue(size(bytes) + " · " + DiskCollector.share(bytes, total: store.diskTotal))
            .help(localized("Show all small items"))
        }
      }
    }
  }
  private func folderRow(_ item: Item) -> some View {
    let locked = selecting && !eligible(item)
    let description = [
      "/Applications": "Installed apps",
      "/Library": "App data and settings for every account on this Mac",
      "/opt": "Software installed by tools like Homebrew", "/private/tmp": "Temporary files",
    ][item.id].map { localized($0) }
    let blocked = needsAccess(item)
    let settings = blocked && diskAccess.suggestSettings
    let amount = rowAmount(item)
    let details = blocked ? amount :
      amount + " · " + DiskCollector.share(item.diskBytes, total: store.diskTotal)
    return Button {
      if settings { openDiskSettings() } else if !blocked { activate(item) }
    } label: {
      HStack(spacing: 9) {
        Image(
          systemName: selecting
            ? (locked
              ? "lock.square"
              : store.selection.contains(item.id) ? "checkmark.square.fill" : "square")
            : overviewSymbol(item)
        )
        .foregroundStyle(locked || blocked ? Color.secondary : overviewColor(item, index: 0)).frame(width: 16)
        VStack(alignment: .leading, spacing: 3) {
          Text(label(item)).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(
            .middle)
          HStack(spacing: 4) {
            Text(amount).foregroundStyle(.white.opacity(0.75))
            if let delta = store.diskBaseline?.difference(item) {
              Text((delta > 0 ? "+" : "−") + size(abs(delta))).foregroundStyle(
                delta > 0 ? copper : Color.mint)
            }
          }.font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        Spacer()
        if item.stamp.directory && !item.app {
          Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
        }
      }.frame(height: 40).contentShape(Rectangle())
        .background(
          .white.opacity(hovered == item.id ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 9))
    }.accessibilityLabel(label(item)).accessibilityValue(
      details + (description.map { ", " + $0 } ?? "")
    )
    .disabled(blocked && !settings)
    .help(localized(blocked ? (settings ? "Open System Settings" : "Unmeasured") : item.stamp.directory ? "Open in Finder" : "Reveal in Finder")).diskTarget(blocked ? nil : item).onHover { hovered = $0 ? item.id : nil }
  }
  private func largeRow(_ file: LargeFile) -> some View {
    let item = file.reviewItem
    let locked = store.busy || (item.map { !eligible($0) } ?? true)
    let checked = store.selection.contains(file.id)
    return Button {
      if selecting {
        guard !locked else { return }
        if !store.selection.insert(file.id).inserted { store.selection.remove(file.id) }
      } else { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: selecting
          ? (locked ? "lock.square" : checked ? "checkmark.square.fill" : "square") : "doc")
          .foregroundStyle(locked && selecting ? Color.secondary : copper).frame(width: 16)
        VStack(alignment: .leading, spacing: 3) {
          Text(file.url.lastPathComponent).font(.system(size: 12, weight: .semibold))
            .lineLimit(1).truncationMode(.middle)
          HStack(spacing: 5) {
            Text(size(file.bytes))
            if file.unused {
              Text(localized("Unused")).foregroundStyle(copper)
                .help(localized("No recorded access, modification or metadata change in over a year"))
            }
          }.font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
      }.padding(.horizontal, 12).frame(height: 48).contentShape(Rectangle())
        .background(.white.opacity(checked ? 0.1 : hovered == file.id ? 0.06 : 0),
          in: RoundedRectangle(cornerRadius: 9))
    }.disabled(selecting && locked)
      .accessibilityLabel(file.url.lastPathComponent)
      .accessibilityValue((checked ? localized("Selected") + ", " : "") + size(file.bytes)
        + (file.unused ? " · " + localized("Unused for over a year") : ""))
      .help(localized(selecting ? (checked ? "Deselect" : "Select item") : "Reveal in Finder"))
      .diskTarget(item).onHover { hovered = $0 ? file.id : nil }
  }
  var largeList: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 4) {
        if store.largeFiles.isEmpty {
          Text(localized(store.busy ? "Scanning…" : "No files over 100 MB.")).foregroundStyle(.secondary)
        }
        ForEach(store.largeFiles) { file in largeRow(file) }
      }
    }.padding(.horizontal, -12)
  }
  private var selecting: Bool {
    get { store.diskSelecting }
    nonmutating set { store.diskSelecting = newValue }
  }
  @State private var reviewing = false
  @State private var changes = false
  private func toggleSelection() {
    if !listView && !whole && store.folder != home { store.mapView = false }
    selecting.toggle()
    store.selection = []
    reviewing = false
  }
  private func handleExit() {
    guard !confirm, store.message.isEmpty, !store.removing else { return }
    if actionTarget != nil { actionTarget = nil }
    else if changes { changes = false }
    else if selecting && !store.busy { toggleSelection() }
  }
  private let copper = Color(rgb: 0xd4a371)
  private var selectionSummary: some View {
    VStack(spacing: 12) {
      HStack {
        let chosen = store.chosen
        let count = localized("{value} selected", String(chosen.count))
        let estimate = DiskText.amount(
          chosen.reduce(Int64(0)) { $0 + $1.bytes }, partial: chosen.contains(where: \.partial))
        ViewThatFits(in: .horizontal) {
          Text("\(Text(count).fontWeight(.semibold)) · \(Text(estimate).foregroundColor(.white.opacity(0.8)))")
            .fixedSize(horizontal: true, vertical: false)
          VStack(alignment: .leading, spacing: 2) {
            Text(count).fontWeight(.semibold)
            Text(estimate).font(.caption).foregroundStyle(.white.opacity(0.8))
          }.lineLimit(1).minimumScaleFactor(0.78)
        }
        Spacer()
        if !reviewing {
          Button(localized("Review")) { reviewing = true }.foregroundStyle(copper).fixedSize()
        }
      }
      Button {
        if !store.previewRemoval() { confirm = true }
      } label: {
        Text(DryRun.title(localized("Move to Trash"))).fontWeight(.semibold).foregroundStyle(.black)
          .frame(maxWidth: .infinity, minHeight: 28).background(.white, in: Capsule())
      }.disabled(store.busy || store.removing || store.chosen.isEmpty || store.hasProtectedSelection)
    }.font(.system(size: 12)).padding(12).background(
      .white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14)
    ).padding(.horizontal, -12)
  }
  private var selectedFiles: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Button(localized("This Folder")) { largest = false; reviewing = false }.foregroundStyle(.secondary)
        Text(localized("Selected")).fontWeight(.semibold)
      }
      ScrollView {
        LazyVStack(spacing: 14) {
          ForEach(store.chosen) { item in
            HStack(spacing: 8) {
              Toggle(isOn: Binding(get: { store.selection.contains(item.id) }, set: { on in
                if !on { store.selection.remove(item.id) }
              })) { Text(label(item)) }.toggleStyle(AppCheckStyle(accent: copper)).labelsHidden().frame(width: 16, height: 16)
              Button {
                reveal(item)
              } label: {
                VStack(alignment: .leading, spacing: 4) {
                  Text(label(item)).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                  HStack {
                    Text(
                      (item.url.deletingLastPathComponent().path as NSString)
                        .abbreviatingWithTildeInPath
                    ).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(item.diskAmount).fixedSize()
                  }.font(.system(size: 11)).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
              }.help(localized("Show in Finder"))
            }
          }
        }
      }
    }.padding(.top, 8)
  }
  private func changeList(_ baseline: DiskBaseline) -> some View {
    let components = baseline.componentChanges(store.diskAppFiles)
    let changed = baseline.changes(store.rows).filter { row in
      !components.contains { $0.id.hasPrefix(row.id + "/") }
    }
    return ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(components) { change in
          Button {
            changes = false
            NSWorkspace.shared.activateFileViewerSelecting([change.url])
          } label: {
            HStack {
              Image(systemName: "doc")
              Text(change.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
              Spacer()
              Text((change.delta > 0 ? "+" : "−") + size(abs(change.delta)))
                .foregroundStyle(change.delta > 0 ? copper : Color.mint)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain).help(change.id)
        }
        if changed.isEmpty && components.isEmpty {
          Text("No individual changes of 1 MB or more in previously measured items.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(changed) { item in
          let delta = baseline.difference(item) ?? 0
          Button {
            changes = false
            reveal(item)
          } label: {
            HStack {
              Image(systemName: item.stamp.directory ? "folder" : "doc")
              Text(label(item)).lineLimit(1).truncationMode(.middle)
              Spacer()
              Text((delta > 0 ? "+" : "−") + size(abs(delta))).foregroundStyle(
                delta > 0 ? copper : Color.mint)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain).help("Show in Finder")
        }
      }.padding(.horizontal, 14).padding(.vertical, 12)
    }.frame(
      width: 305, height: CGFloat(min(304, max(44, (changed.count + components.count) * 30 + 14)))
    )
    .font(.system(size: 12, weight: .medium)).background(
      .ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12)
    )
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.09)))
    .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
  }
  @State var capacity: Int64 = 0
  @State var used: Int64 = 0
  var ancestors: [URL] {
    var path = store.folder.standardizedFileURL
    var urls = [URL]()
    while path.path != "/" && !path.path.isEmpty {
      urls.append(path)
      if path.path == home.path && path.deletingLastPathComponent().path != DiskCollector.users.path { break }
      path = path.deletingLastPathComponent()
    }
    return urls.reversed()
  }
  @State private var hovered: String?
  func tags(_ item: Item) -> [String] {
    let kind = DiskKind.classify(item.url, directory: item.stamp.directory).rawValue
    let age = Int(Date().timeIntervalSince1970) - item.stamp.seconds
    let modified =
      age < 2_592_000 ? "Last 30 days" : age < 31_536_000 ? "Within a year" : "Over a year ago"
    let amount =
      item.diskBytes >= 1_000_000_000
      ? "over 1 GB" : item.diskBytes >= 100_000_000 ? "from 100 MB to 1 GB" : "smaller"
    return [kind, modified, amount]
  }
  func breakdown(_ title: String, _ labels: [String], _ column: Int) -> some View {
    let groups = Dictionary(grouping: store.rows) { tags($0)[column] }
    return VStack(alignment: .leading, spacing: 8) {
      Text(localized(title)).font(.system(size: 12, weight: .semibold)).padding(.bottom, 1)
        .accessibilityAddTraits(.isHeader)
      ForEach(labels, id: \.self) { label in
        if let rows = groups[label] {
          HStack {
            if column == 0 {
              RoundedRectangle(cornerRadius: 2).fill(
                label == "Folder"
                  ? Color(rgb: 0xd4a371)
                  : label == "Other" ? Color(rgb: 0x928783) : Color(rgb: 0x78bc68)
              ).frame(width: 9, height: 9)
            }
            Text((column == 2 ? String(rows.count) + " " : "") + localized(label))
            Spacer()
            Text(size(rows.reduce(0) { $0 + $1.diskBytes }))
          }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.84))
            .accessibilityElement(children: .combine)
        }
      }
    }.padding(.top, 9)
  }
  private func rankedRow(_ item: Item, largest: Int64, total: Int64) -> some View {
    let selected = store.selection.contains(item.id)
    let date = Date(timeIntervalSince1970: Double(item.stamp.seconds)).formatted(
      Date.FormatStyle(date: .abbreviated, time: .omitted, locale: DiskText.locale))
    let amount = rowAmount(item)
    let description = [localized(tags(item)[0]), date, amount].joined(separator: ", ")
    let value =
      (selected ? localized("Selected") + ", " : "") + description
      + (needsAccess(item) ? "" : " · " + DiskCollector.share(item.diskBytes, total: total))
    let action: String =
      selecting
      ? (selected ? "Deselect" : "Select item")
      : (item.stamp.directory && !item.app ? "Open folder" : "Reveal in Finder")
    return Button {
      if selecting {
        guard eligible(item) else { return }
        if !store.selection.insert(item.id).inserted { store.selection.remove(item.id) }
      } else {
        enter(item)
      }
    } label: {
      HStack(spacing: 10) {
        HStack(spacing: 10) {
          if selecting {
            Image(
              systemName: !eligible(item)
                ? "lock.square" : selected ? "checkmark.square.fill" : "square"
            )
            .font(.system(size: 17)).foregroundStyle(selected ? copper : Color.secondary)
            .frame(width: 19)
          } else if !item.app {
            Image(systemName: item.stamp.directory ? "folder" : "doc")
              .foregroundStyle(item.stamp.directory ? copper : Color.secondary).frame(width: 19)
          } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.id)).resizable().frame(
              width: 19, height: 19)
          }
          VStack(alignment: .leading, spacing: 2) {
            Text(label(item)).lineLimit(1).truncationMode(.middle).font(
              .system(size: 13, weight: .medium))
            if let delta = store.diskBaseline?.difference(item) {
              let change = Text((delta > 0 ? "+" : "−") + size(abs(delta)))
                .foregroundColor(delta > 0 ? copper : Color.mint)
              Text("\(localized(tags(item)[0])) · \(change)").font(.caption).foregroundStyle(
                .white.opacity(0.74))
            } else if !item.app {
              Text(localized(tags(item)[0])).font(.caption).foregroundStyle(.white.opacity(0.74))
            }
          }
          Spacer()
        }.padding(.horizontal, 12).frame(height: 40).background(alignment: .leading) {
          GeometryReader { g in
            RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.078))
              .frame(width: g.size.width * sqrt(Double(item.diskBytes) / Double(max(1, largest))))
          }
        }
        Text(date)
          .frame(width: 105, alignment: .trailing).foregroundStyle(.white.opacity(0.78))
        Text(amount).lineLimit(1).minimumScaleFactor(0.8).frame(
          width: 82, alignment: .trailing)
      }.font(.system(size: 12, weight: .regular)).padding(.trailing, 36)
        .overlay(alignment: .trailing) {
          if item.stamp.directory && !item.app {
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
              .foregroundStyle(.white.opacity(0.7)).padding(.trailing, 12).accessibilityHidden(true)
          }
        }
        .background(
          .white.opacity(selected ? 0.095 : hovered == item.id ? 0.055 : 0),
          in: RoundedRectangle(cornerRadius: 8)
        ).contentShape(Rectangle())
    }.disabled(selecting && !eligible(item))
      .accessibilityLabel(label(item)).accessibilityValue(value).help(localized(action))
      .diskTarget(item).onHover { hovered = $0 ? item.id : nil }
  }
  var ranked: some View {
    ScrollView {
      LazyVStack(spacing: 8) {
        let rows = store.rows
        let largest = rows.first?.diskBytes ?? 1
        let total = store.diskTotal
        let groups = DiskCollector.overviewRows(
          rows,
          expanded: store.expandedDiskFolders.contains(store.folder.path)
            || (store.busy && !store.scanned))
        let small = groups.small
        ForEach(groups.visible) { item in
          rankedRow(item, largest: largest, total: total)
        }
        if !small.isEmpty {
          let smallBytes = small.reduce(Int64(0)) { $0 + $1.diskBytes }
          Button {
            store.expandedDiskFolders.insert(store.folder.path)
          } label: {
            HStack {
              Image(systemName: "square.stack.3d.up")
              Text(DiskText.count(small.count, smaller: true))
              Spacer()
              Text(size(smallBytes))
            }.padding(.horizontal, 12).frame(height: 40).contentShape(Rectangle())
          }.accessibilityLabel(DiskText.count(small.count, smaller: true))
            .accessibilityValue(
              size(smallBytes) + " · " + DiskCollector.share(smallBytes, total: total)
            )
            .help(localized("Show all small items"))
        }
      }.padding(.bottom, bannerVisible && store.selection.isEmpty ? 52 : 0)
    }
  }
  func eligible(_ item: Item) -> Bool {
    guard !store.busy else { return false }
    if item.group == DiskReview.largeGroup {
      return store.diskFileEligible(item) && !store.selection.contains { item.id.hasPrefix($0 + "/") }
    }
    guard DiskReview.eligible(item) else { return false }
    if !item.stamp.directory, let file = store.largeFiles.first(where: { $0.id == item.id }) {
      return file.reviewItem.map { $0.stamp == item.stamp && DiskReview.eligible($0) } ?? false
    }
    return true
  }
  let palette = [
    0xa77c66, 0xb48244, 0xc3653e, 0x926c42, 0x866142, 0x71625d, 0x785538, 0x966e59, 0x6c5c4b,
  ]
  private func activate(_ item: Item) {
    if selecting && eligible(item) {
      if !store.selection.insert(item.id).inserted { store.selection.remove(item.id) }
    } else if !selecting || item.stamp.directory && !item.app {
      enter(item)
    }
  }
  func enter(_ item: Item) {
    if item.stamp.directory && !item.app { store.scan("Analyze", item.url) } else { reveal(item) }
  }
  private var scanTime: String {
    guard let time = store.completedAt else { return "" }
    let style = Date.FormatStyle(date: Calendar.current.isDateInToday(time) ? .omitted : .numeric,
      time: .shortened, locale: DiskText.locale)
    return "\n" + localized("Scanned {value}", time.formatted(style))
  }

  private func breadcrumb(_ url: URL, _ title: String) -> some View {
    Button(title) {
      guard url.path != store.folder.path else { return }
      if url.path == "/" { store.showWholeDisk() } else { store.scan("Analyze", url) }
    }.contextMenu {
      Button(localized("Open in Finder")) {
        guard Catalog.directory(url) else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
      }
      Button(localized("Copy Path")) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
      }
    }
  }

  @ViewBuilder private var folderMenu: some View {
    Button(localized(listView ? "Treemap" : "List")) {
      store.mapView.toggle()
      selecting = false
      store.selection = []
    }
    Button(localized("Choose folder…")) { chooseFolder(store) }
    Button(localized("Applications")) { store.scan("Analyze", URL(fileURLWithPath: "/Applications")) }
    Button(localized("Back to Analyze")) {
      if !DryRun.active { UserDefaults.standard.removeObject(forKey: "resumeAnalyzeApplications") }
      selecting = false
      store.stop()
    }
  }

  private var filesHelp: String {
    var lines = [localized("The file total excludes unreadable items and can count shared APFS blocks more than once.") + scanTime]
    if let parent = store.diskParentSize {
      lines.append(localized("Parent scan estimate: {value}", cleanSize(parent)))
    }
    if !whole, let prior = store.diskBaseline, prior.total != store.diskTotal {
      let date = prior.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: DiskText.locale))
      lines.append(localized("Previously {value}", cleanSize(prior.total)) + " · " + localized("Measured on {value}", date))
    }
    return lines.joined(separator: "\n")
  }
  private var usedHelp: String {
    var help = localized("Used includes system files not listed here.")
    if store.diskTotal > used {
      help += "\n" + localized("Used counts shared space once.")
    }
    if whole {
      if used > store.diskTotal {
        help += "\n" + localized("About {value} is outside the map.", size(used - store.diskTotal))
      }
      help += "\n" + localized(
        "The map covers your home folder, Shared, Applications, Library, opt and temporary files. Other volumes and local snapshots are excluded.")
    }
    return help
  }
  @ViewBuilder private var storageHeader: some View {
    if capacity > 0 {
      Capsule().fill(.white.opacity(0.09)).frame(width: 96, height: 4)
        .overlay(alignment: .leading) {
          Capsule().fill(copper.opacity(0.8)).frame(
            width: 96 * sqrt(min(1, Double(store.diskTotal) / Double(max(1, used)))))
        }
      HStack(spacing: 8) {
        Text(localized("Files {value}", totalLabel)).help(filesHelp)
        if let parent = store.diskParentSize, store.folder.path == home.path, parent != store.diskTotal {
          Text(localized("About {value} in total", size(parent))).help(filesHelp)
        } else if let note = DiskText.parentNote(store.diskParentSize, total: store.diskTotal) {
          Text(note).help(filesHelp)
        }
        Text("·")
        Text(DiskText.usage(used: used, capacity: capacity))
          .help(usedHelp)
        if store.incompleteDisk && diskAccess.suggestSettings && !diskReminderDismissed && !store.selection.isEmpty {
          Text("·")
          Button(localized("Allow disk access for exact sizes")) { openDiskSettings() }
            .help(localized("Open System Settings")).fixedSize()
        }
      }.font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.74)).lineLimit(1)
        .fixedSize(horizontal: true, vertical: false).layoutPriority(1)
    }
  }

  var body: some View {
    HStack(spacing: 26) {
      VStack(spacing: 15) {
        Globe("jupiter").brightness(0.075).saturation(1.33).frame(width: 104, height: 104)
        Text(DiskText.count(store.rows.count) + " · " + totalLabel)
          .font(
            .system(size: 14, weight: .semibold)
          ).foregroundStyle(.white.opacity(0.84))
        if listView && !store.busy && store.incompleteDisk {
          Text(localized("Partial scan · Changes unavailable"))
            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            .multilineTextAlignment(.center).help(filesHelp)
        } else if let baseline = store.diskBaseline, baseline.total != store.diskTotal {
          let diff = store.diskTotal - baseline.total
          Button {
            changes.toggle()
          } label: {
            Text(DiskText.change(diff, since: baseline.date)).font(.caption).foregroundStyle(.white.opacity(0.72))
          }.padding(.top, -12).anchorPreference(key: ChangeAnchor.self, value: .bounds) { $0 }
        }
        if listView {
          if reviewing {
            selectedFiles
          } else {
            ScrollView {
              VStack(alignment: .leading, spacing: 22) {
                breakdown("Kind", DiskKind.allCases.map(\.rawValue), 0)
                breakdown("Modified", ["Last 30 days", "Within a year", "Over a year ago"], 1)
                breakdown("Size", ["over 1 GB", "from 100 MB to 1 GB", "smaller"], 2)
              }.padding(.bottom, bannerVisible && store.selection.isEmpty ? 52 : 0)
            }
          }
          if !store.selection.isEmpty {
            selectionSummary
          } else {
            Text(localized("Right-click to move to Trash")).font(.caption).foregroundStyle(.secondary).opacity(
              bannerVisible ? 0 : 1)
          }
        } else {
          if !reviewing {
            HStack(spacing: 12) {
              Button(localized("This Folder")) { largest = false }.opacity(largest ? 0.55 : 1)
              Button(localized("Largest Files")) { largest = true }.opacity(largest ? 1 : 0.55)
            }.font(.system(size: 13, weight: .semibold))
          }
          if reviewing {
            selectedFiles
          } else if largest {
            largeList
          } else {
            overviewList
          }
          if !store.selection.isEmpty {
            selectionSummary
          }
          Text(localized("Right-click to move to Trash"))
            .font(.caption).foregroundStyle(.secondary).opacity(bannerVisible ? 0 : 1)
        }
      }.frame(width: 206).padding(.top, 11)
      VStack {
        HStack {
          GeometryReader { bounds in
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 9) {
                breadcrumb(URL(fileURLWithPath: "/"), localized("Whole Disk"))
                let path = ancestors
                let visible = bounds.size.width < 365 ? 1 : 3
                if path.count > visible {
                  Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                  Menu {
                    ForEach(path.dropLast(visible), id: \.path) { url in
                      Button(url.lastPathComponent) { store.scan("Analyze", url) }
                    }
                  } label: {
                    Image(systemName: "ellipsis")
                  }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(localized("Show collapsed folders")).help(localized("Show collapsed folders"))
                }
                ForEach(path.suffix(visible), id: \.path) { url in
                  Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                  breadcrumb(url, url.lastPathComponent).fontWeight(
                    url.path == store.folder.path ? .bold : .regular)
                }
              }.frame(
                minWidth: bounds.size.width, minHeight: bounds.size.height, alignment: .leading)
            }.defaultScrollAnchor(.trailing)
          }.frame(minWidth: 80, maxWidth: .infinity, minHeight: 28, maxHeight: 28).padding(
            .leading, 6
          ).contextMenu { folderMenu }
          if store.busy {
            if !listView && !store.rows.isEmpty {
              Text(localized("Files {value}", totalLabel)).font(.caption)
            }
            ProgressView().controlSize(.small)
            Text(store.progress).lineLimit(1).truncationMode(.middle).font(.caption)
            Button("Cancel") { store.cancelDiskScan() }
          } else {
            storageHeader
            Button(localized(selecting ? "Done" : "Select"), action: toggleSelection)
              .foregroundStyle(selecting ? copper : .white)
            Button {
              store.scan("Analyze", store.folder)
            } label: {
              Image(systemName: "arrow.clockwise")
            }.accessibilityLabel(localized("Refresh current folder"))
              .help(localized("Refresh current folder") + scanTime)
              .contextMenu { folderMenu }
          }
        }
        if store.busy && store.rows.isEmpty {
          Spacer()
          ProgressView()
          Text("Mapping your folders").font(.title2)

          Spacer()
        } else if store.rows.isEmpty || (store.diskTotal == 0 && !listView) {
          Spacer()
          if let failure = store.diskFailure {
            Text("Scan failed").font(.title2)
            Text(failure).foregroundStyle(.secondary)
            Button("Try again") { store.scan("Analyze", store.folder) }
          } else if store.rows.isEmpty && !whole {
            Text("Folder is empty")
          } else {
            Text("No readable items found. Check Disk Access in System Settings.")
          }
          Spacer()
        } else if listView {
          ranked.disabled(store.busy)
        } else {
          GeometryReader { g in
            let entries = store.rows.filter { $0.diskBytes > 0 }
            let top = Tile.leading(entries, total: store.diskTotal, homeView: store.folder.path == home.path)
            let rest = entries.dropFirst(top.count).reduce(Int64(0)) { $0 + $1.diskBytes }
            let weights = top.map { Double($0.diskBytes) } + (rest > 0 ? [Double(rest)] : [])
            let bounds = CGRect(origin: .zero, size: g.size)
            let tiles = store.folder.path == home.path
              ? Tile.homeLayout(weights, in: bounds) : Tile.layout(weights, in: bounds)
            ForEach(tiles) { tile in
              let item = tile.id < top.count ? top[tile.id] : nil
              let r = tile.rect
              ZStack {
                RoundedRectangle(cornerRadius: 9).fill(overviewColor(item, index: tile.id))
                if r.width > 65 && r.height > 46 {
                  VStack(spacing: 4) {
                    Label(
                      item.map(label)
                        ?? DiskText.count(entries.count - top.count),
                      systemImage: item.map(overviewSymbol) ?? "tray"
                    ).fontWeight(.semibold).lineLimit(1)
                    if r.width >= 145 && r.height > 135 || item == nil {
                      Text(item.map(mapSize) ?? size(rest)).font(
                        .system(size: 11, weight: .medium, design: .monospaced))
                    }
                  }.padding(5)
                }
              }.font(.system(size: 12, weight: .semibold)).frame(
                width: max(0, r.width - 4), height: max(0, r.height - 4)
              ).clipped()
                .contentShape(Rectangle()).onTapGesture {
                  if let item { activate(item) } else if !selecting { NSWorkspace.shared.open(store.folder) }
                }.accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                .accessibilityAction {
                  if let item { activate(item) } else if !selecting { NSWorkspace.shared.open(store.folder) }
                }
                .diskTarget(item).help(item?.id ?? localized("Show all in Finder"))
                .overlay(alignment: .topTrailing) {
                  if store.folder.path == home.path, item?.name == ".gradle",
                    !store.busy, !selecting, r.width >= 100, r.height >= 72 {
                    Button(action: reviewClean) {
                      Image(systemName: "sparkles").frame(width: 24, height: 24)
                        .background(.black.opacity(0.28), in: Circle())
                    }.buttonStyle(.plain).padding(6)
                      .accessibilityLabel(localized("Review cleanable items"))
                      .help(localized("Review cleanable items"))
                  }
                }
                .position(x: r.midX, y: r.midY)
            }
          }
        }
      }
    }.diskActions(
      rows: store.busy ? [] : store.diskReviewRows, target: $actionTarget,
      selecting: selecting, selection: $store.selection, eligible: eligible,
      escape: {
        if let handled = outerEscape() { return handled }
        guard !confirm, store.message.isEmpty, !store.removing,
          actionTarget != nil || changes || (selecting && !store.busy) else { return false }
        handleExit()
        return true
      }
    ) { item in
      guard !store.busy, eligible(item) else { return }
      priorSelection = store.selection
      store.selection = [item.id]
      confirm = true
    }.onDisappear { actionTarget = nil }
      .onChange(of: exitRequest) { handleExit() }
      .onChange(of: store.folder) { old, _ in
        largest = false
        if old.path != "/" && old.path != home.path { selecting = false }
      }.onChange(of: store.selection) {
        if store.selection.isEmpty { reviewing = false }
        else if !store.largeFiles.isEmpty {
          let normalized = DiskReview.normalized(store.selection)
          if normalized != store.selection { store.selection = normalized }
        }
      }.onChange(of: store.busy) {
        if store.busy {
          actionTarget = nil
          if store.scanned { selecting = false }
          reviewing = false
          changes = false
        }
      }.onAppear { if !store.selection.isEmpty { selecting = true } }
      .task(id: store.completedAt) {
        let disk = StorageReading.read(at: store.folder)
        capacity = disk.capacity
        used = disk.capacity - disk.available
      }.padding(.horizontal, 24).padding(.bottom, !listView && bannerVisible ? 0 : 16)
      .overlayPreferenceValue(ChangeAnchor.self) { anchor in
        if changes, let anchor, let baseline = store.diskBaseline {
          GeometryReader { proxy in
            Color.black.opacity(0.001).onTapGesture { changes = false }
            changeList(baseline).offset(x: 10, y: proxy[anchor].maxY + 7)
          }
        }
      }
      .sheet(
        isPresented: $confirm,
        onDismiss: {
          if let priorSelection {
            store.selection = priorSelection.intersection(store.diskReviewRows.map(\.id))
          }
          priorSelection = nil
        }
      ) {
        Confirmation(store: store, visible: $confirm)
      }
      .alert(
        "Lykos",
        isPresented: Binding(get: { !store.message.isEmpty }, set: { _ in store.message = "" })
      ) {
        Button("OK") { store.message = "" }
      } message: {
        Text(store.message)
      }
  }
}
