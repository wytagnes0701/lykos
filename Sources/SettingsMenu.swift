import SwiftUI

struct SettingsMenu {
  let title: String
  let rows: [String]
  let hints: [String]
  let selected: Int
  let characters: [String]
  let metric: Bool
  enum Placement { case settings, startup, updates }
  var placement: Placement = .settings
  var minimumWidth: CGFloat = 0
  var disabledRows = Set<Int>()
  let choose: (Int) -> Void
  var width: CGFloat { max(minimumWidth, !characters.isEmpty ? 190 : hints.isEmpty ? 180 : 316) }
  var height: CGFloat { CGFloat(rows.count) * (hints.isEmpty ? 28 : 40) + 12 + (metric ? 9 : 0) }

  func boundary(last: Bool) -> Int? {
    let enabled = rows.indices.filter { !disabledRows.contains($0) }
    return last ? enabled.last : enabled.first
  }
  func nextEnabled(after highlighted: Int?, step: Int) -> Int? {
    guard !rows.isEmpty, step != 0 else { return nil }
    let delta = step > 0 ? 1 : -1
    let current = highlighted ?? selected
    var index = rows.indices.contains(current) ? current : (delta > 0 ? -1 : 0)
    for _ in rows.indices {
      index = (index + delta + rows.count) % rows.count
      if !disabledRows.contains(index) { return index }
    }
    return nil
  }

  static func origin(anchor: CGRect, window: CGSize, menu: CGSize) -> CGPoint {
    let below = anchor.maxY + 4
    let above = anchor.minY - 4 - menu.height
    let y =
      below + menu.height <= window.height - 8
      ? below : (above >= 8 ? above : window.height - menu.height - 8)
    return CGPoint(x: max(8, min(anchor.minX, window.width - menu.width - 8)), y: max(8, y))
  }
}

struct SettingsAnchor: PreferenceKey {
  static let defaultValue: Anchor<CGRect>? = nil
  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = nextValue() ?? value
  }
}

struct SettingsChoice<Value: Equatable>: View {
  let title: String
  let values: [Value]
  let selection: Binding<Value>
  @Binding var menu: SettingsMenu?
  var hints: [String] = []
  var metric: Int? = nil
  var characters: [String] = []
  var label: (Value) -> String
  var body: some View {
    Button {
      menu = SettingsMenu(
        title: title, rows: values.map(label), hints: hints,
        selected: values.firstIndex(of: selection.wrappedValue) ?? 0, characters: characters,
        metric: metric != nil
      ) { [selection, values] index in
        selection.wrappedValue = values[index]
      }
    } label: {
      HStack(spacing: 7) {
        if let metric {
          Text(String(metric + 1)).foregroundStyle(.secondary).frame(width: 12, alignment: .leading)
        }
        if !characters.isEmpty { MenuIcon().frame(width: 22, height: 18).accessibilityHidden(true) }
        Text(verbatim: label(selection.wrappedValue)).lineLimit(1)
        if metric != nil { Spacer() }
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .medium))
          .opacity(0.65)
      }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, characters.isEmpty ? 9 : 12.5)
        .frame(height: metric == nil ? 24 : 30)
        .background(
          .white.opacity(metric == nil ? 0.09 : 0.06),
          in: RoundedRectangle(cornerRadius: metric == nil ? 12 : 7)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(values.isEmpty)
      .accessibilityLabel(localized(title)).accessibilityValue(label(selection.wrappedValue))
      .anchorPreference(key: SettingsAnchor.self, value: .bounds) {
        menu?.title == title ? $0 : nil
      }
  }
}

struct SettingsOverlay: ViewModifier {
  @Binding var menu: SettingsMenu?
  func body(content: Content) -> some View {
    content
      .accessibilityElement(children: menu == nil ? .contain : .ignore)
      .allowsHitTesting(menu == nil).accessibilityHidden(menu != nil)
      .overlayPreferenceValue(SettingsAnchor.self) { anchor in
        if let active = menu {
          GeometryReader { proxy in
            let rect = anchor.map { proxy[$0] } ?? CGRect(origin: .zero, size: .zero)
            let size = CGSize(
              width: active.width, height: min(active.height, proxy.size.height - 16))
            let anchorRect =
              active.placement == .startup
              ? rect.offsetBy(dx: rect.width - size.width, dy: 0)
              : rect
            let normal = SettingsMenu.origin(anchor: anchorRect, window: proxy.size, menu: size)
            let origin =
              active.characters.isEmpty
              ? normal
              : CGPoint(
                x: normal.x,
                y: max(8, min(rect.midY - size.height / 2, proxy.size.height - size.height - 8)))
            Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture { menu = nil }
              .accessibilityHidden(true)
            SettingsChoices(menu: active) { menu = nil }.id(active.rows)
              .frame(width: size.width, height: size.height)
              .offset(x: origin.x, y: origin.y)
          }
        }
      }
  }
}

private struct SettingsChoices: View {
  let menu: SettingsMenu
  let dismiss: () -> Void
  @State private var highlighted: Int?
  @FocusState private var focused: Bool
  private func select(_ index: Int) {
    guard menu.rows.indices.contains(index), !menu.disabledRows.contains(index) else { return }
    dismiss()
    if index != menu.selected { menu.choose(index) }
  }
  private func move(_ step: Int) {
    highlighted = menu.nextEnabled(after: highlighted, step: step)
  }
  var body: some View {
    ScrollViewReader { reader in
      ScrollView {
        VStack(spacing: 0) {
          ForEach(menu.rows.indices, id: \.self) { index in
            if menu.metric && index == menu.rows.count - 1 {
              Divider().padding(.vertical, 4)
            }
            Button {
              select(index)
            } label: {
              HStack {
                if menu.characters.indices.contains(index) {
                  MenuIcon(preview: menu.characters[index]).frame(width: 32, height: 20)
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                  Text(verbatim: menu.rows[index]).font(.system(size: 13, weight: .medium))
                  if menu.hints.indices.contains(index) {
                    Text(verbatim: menu.hints[index]).font(.system(size: 11)).foregroundStyle(
                      .white.opacity(0.74)
                    ).lineLimit(1).minimumScaleFactor(0.8)
                  }
                }
                Spacer()
                if index == menu.selected {
                  Image(systemName: "checkmark").font(.system(size: 12)).accessibilityHidden(true)
                }
              }.padding(.horizontal, 7).frame(height: menu.hints.isEmpty ? 28 : 40)
                .background(
                  .white.opacity(highlighted == index ? 0.11 : 0),
                  in: RoundedRectangle(cornerRadius: 8)
                ).padding(.horizontal, menu.placement == .settings ? 6 : 0)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(menu.disabledRows.contains(index)).id(index)
              .accessibilityAddTraits(index == menu.selected ? .isSelected : [])
              .onHover { over in
                if over && !menu.disabledRows.contains(index) {
                  highlighted = index
                } else if highlighted == index {
                  highlighted = nil
                }
              }
          }
        }
      }.scrollBounceBehavior(.basedOnSize)
        .onChange(of: highlighted) { if let highlighted { reader.scrollTo(highlighted) } }
    }.padding(.vertical, 6).padding(.horizontal, menu.placement == .settings ? 0 : 6)
      .background {
        let shape = RoundedRectangle(cornerRadius: 15)
        if menu.placement == .settings {
          shape.fill(.regularMaterial)
        } else {
          shape.fill(
            LinearGradient(
              colors: [Color(rgb: 0x412a29), Color(rgb: 0x342123)],
              startPoint: .topLeading, endPoint: .bottomTrailing))
        }
      }
      .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.07)))
      .shadow(color: .black.opacity(0.3), radius: 16, y: 10)
      .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
      .focusable().focusEffectDisabled().focused($focused).onAppear { focused = true }
      .onExitCommand(perform: dismiss)
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
      ) { _ in
        if menu.placement == .settings { dismiss() }
      }
      .onKeyPress(keys: [.upArrow, .downArrow, .home, .end], phases: [.down, .repeat]) { press in
        guard InterfaceNavigation.plain(press.modifiers) else { return .ignored }
        if press.key == .home || press.key == .end {
          highlighted = menu.boundary(last: press.key == .end)
        } else {
          move(press.key == .upArrow ? -1 : 1)
        }
        return .handled
      }
      .onKeyPress(keys: [.return, .space], phases: .down) { press in
        guard InterfaceNavigation.plain(press.modifiers) else { return .ignored }
        select(highlighted ?? menu.selected)
        return .handled
      }
  }
}
