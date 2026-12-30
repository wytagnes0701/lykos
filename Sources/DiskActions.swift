import SwiftUI

private struct DiskTargets: PreferenceKey {
  static let defaultValue: [String: [Anchor<CGRect>]] = [:]
  static func reduce(
    value: inout [String: [Anchor<CGRect>]], nextValue: () -> [String: [Anchor<CGRect>]]
  ) {
    value.merge(nextValue(), uniquingKeysWith: +)
  }
}

struct DiskActionTarget {
  let item: Item
  let point: CGPoint
}

extension View {
  func diskTarget(_ item: Item?) -> some View {
    anchorPreference(key: DiskTargets.self, value: .bounds) { bounds in
      guard let item else { return [:] }
      return [item.id: [bounds]]
    }
  }
  func diskActions(
    rows: [Item], target: Binding<DiskActionTarget?>, selecting: Bool,
    selection: Binding<Set<String>>, eligible: @escaping (Item) -> Bool,
    escape: @escaping () -> Bool, trash: @escaping (Item) -> Void
  ) -> some View {
    accessibilityElement(children: target.wrappedValue == nil ? .contain : .ignore)
      .accessibilityHidden(target.wrappedValue != nil)
      .overlayPreferenceValue(DiskTargets.self) { anchors in
        GeometryReader { proxy in
          let frames = anchors.mapValues { locations in locations.map { proxy[$0] } }
          SecondaryClickSurface(escape: escape) { point in
            guard
              let item = rows.first(where: { row in
                guard let bounds = frames[row.id] else { return false }
                return bounds.contains { $0.contains(point) }
              })
            else { return false }
            target.wrappedValue = DiskActionTarget(item: item, point: point)
            return true
          }
          if let active = target.wrappedValue {
            let item = active.item
            let height: CGFloat = selecting ? 124 : 96
            Color.clear.contentShape(Rectangle()).onTapGesture { target.wrappedValue = nil }
            DiskActionMenu(
              item: item, selecting: selecting, eligible: eligible(item), selection: selection,
              dismiss: { target.wrappedValue = nil }, trash: { trash(item) }
            )
            .offset(
              x: min(active.point.x + 2, max(0, proxy.size.width - 182)),
              y: min(active.point.y + 2, max(0, proxy.size.height - height))
            )
            .onReceive(
              NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            ) { _ in
              target.wrappedValue = nil
            }
          }
        }
      }
  }
}

// Only claim secondary presses on registered rows. Leave normal clicks and
// scrolling to SwiftUI, including when the rows are inside a lazy stack.
struct SecondaryClickSurface: NSViewRepresentable {
  var escape: (() -> Bool)? = nil
  let open: (CGPoint) -> Bool
  final class Surface: NSView {
    var escape: (() -> Bool)?
    var open: ((CGPoint) -> Bool)?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var monitor: Any?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      detach()
      guard window != nil else { return }
      let mask: NSEvent.EventTypeMask = [.rightMouseDown, .leftMouseDown, .keyDown]
      monitor = NSEvent.addLocalMonitorForEvents(matching: mask) {
        [weak self] event in
        guard let self, let window = self.window, event.window === window,
          window.attachedSheet == nil else { return event }
        // A review can be visible with focus outside SwiftUI's exit-command chain.
        if event.type == .keyDown {
          guard event.keyCode == 53, window.isKeyWindow, !self.isHiddenOrHasHiddenAncestor,
            event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
            !(window.firstResponder is NSTextView), self.escape?() == true else { return event }
          return nil
        }
        guard event.type == .rightMouseDown || event.modifierFlags.contains(.control)
        else { return event }
        let point = self.convert(event.locationInWindow, from: nil)
        guard self.visibleRect.contains(point), self.open?(point) == true else { return event }
        return nil
      }
    }
    func detach() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }
  }
  func makeNSView(context: Context) -> Surface { Surface() }
  func updateNSView(_ view: Surface, context: Context) {
    view.open = open
    view.escape = escape
  }
  static func dismantleNSView(_ view: Surface, coordinator: ()) {
    view.detach()
    view.open = nil
    view.escape = nil
  }
}

private struct DiskActionMenu: View {
  let item: Item
  let selecting: Bool
  let eligible: Bool
  @Binding var selection: Set<String>
  let dismiss: () -> Void
  let trash: () -> Void
  @State private var hovered = ""
  private func action(
    _ title: String, _ icon: String, enabled: Bool = true, perform: @escaping () -> Void
  ) -> some View {
    Button {
      dismiss()
      perform()
    } label: {
      HStack(spacing: 10) {
        Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary)
        Text(localized(title)).font(.system(size: 13, weight: .medium)).lineLimit(1)
          .minimumScaleFactor(0.77)
        Spacer()
      }.padding(.horizontal, 8).frame(height: 28)
        .background(
          .white.opacity(hovered == title && enabled ? 0.12 : 0),
          in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(!enabled)
      .onHover { hovered = $0 ? title : "" }
  }
  var body: some View {
    VStack(spacing: 0) {
      if selecting {
        let selected = selection.contains(item.id)
        action(
          selected ? "Deselect" : "Select", selected ? "checkmark.square" : "square",
          enabled: eligible
        ) {
          if selected { selection.remove(item.id) } else { selection.insert(item.id) }
        }
      }
      action("Copy Path", "doc.on.doc") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.id, forType: .string)
      }
      action("Reveal in Finder", "folder") { reveal(item) }
      action("Move to Trash", "trash", enabled: eligible, perform: trash)
    }.padding(6).frame(width: 182)
      .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
      .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
  }
}
