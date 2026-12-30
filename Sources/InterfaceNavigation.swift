import SwiftUI

enum InterfaceNavigation {
  static func plain(_ modifiers: EventModifiers) -> Bool {
    modifiers.intersection([.command, .control, .option, .shift]).isEmpty
  }

  static func tab(from index: Int, key: KeyEquivalent, modifiers: EventModifiers,
    obstructed: Bool, editing: Bool, reviewing: Bool) -> Int? {
    guard !obstructed, !editing, !reviewing, plain(modifiers), tabs.indices.contains(index),
      key == .leftArrow || key == .rightArrow else { return nil }
    return (index + (key == .leftArrow ? tabs.count - 1 : 1)) % tabs.count
  }

  static func utility(from current: Utility?, key: KeyEquivalent, modifiers: EventModifiers) -> Utility? {
    guard plain(modifiers) else { return nil }
    let items = Utility.allCases
    switch key {
    case .home: return items.first
    case .end: return items.last
    case .upArrow, .downArrow:
      let down = key == .downArrow
      guard let current, let index = items.firstIndex(of: current) else {
        return down ? items.first : items.last
      }
      return items[(index + (down ? 1 : items.count - 1)) % items.count]
    default: return nil
    }
  }

  static func tabHint(_ selected: Bool) -> String {
    selected ? localized("Use the left and right arrow keys to move between tabs") : ""
  }

  static func runtimeAction(open: Bool) -> String {
    localized(open ? "Collapse {value}" : "Expand {value}", localized("Runtime installers"))
  }
}

struct InterfaceMotion: Equatable {
  let reduced: Bool
  var menu: Double { reduced ? 0 : 0.14 }
  var panel: Double { reduced ? 0 : 0.18 }
  var orbit: Double { reduced ? 0 : 0.65 }
  var reveal: Double { reduced ? 0 : 0.18 }
  var delay: Double { orbit - reveal }
  func rotating(still: Bool) -> Bool { !still && !reduced }
}

struct NavigationStrip: View {
  @Binding var tab: Int
  @FocusState.Binding var navigationFocus: Int?
  let obstructed: Bool
  let showMore: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      Button {
        showMore()
      } label: {
        WolfMark(ink: .black).frame(width: 24, height: 24)
          .frame(width: 32, height: 32).background(.white, in: Circle()).contentShape(Circle())
      }.focusable().focusEffectDisabled().focused($navigationFocus, equals: -1)
        .keyboardShortcut(obstructed ? nil : KeyboardShortcut("m", modifiers: [.command, .shift]))
        .accessibilityLabel(localized("More")).help(localized("More") + "  ⇧⌘M")
        .padding(.leading, Language.current == "en" ? 1.5 : 0)
        .padding(.trailing, 12)
      ForEach(tabs.indices, id: \.self) { n in
        Button {
          tab = n
        } label: {
          NavigationTabLabel(index: n, selected: tab == n)
        }.focusable().focusEffectDisabled().focused($navigationFocus, equals: n)
          .accessibilityLabel(localized(tabs[n]))
          .accessibilityAddTraits(tab == n ? .isSelected : [])
          .help(InterfaceNavigation.tabHint(tab == n))
      }
    }.padding(4).background(.white.opacity(0.06), in: Capsule()).overlay(
      Capsule().strokeBorder(.white.opacity(0.028)).allowsHitTesting(false))
      .buttonStyle(.plain)
  }
}

struct NavigationTabLabel: View {
  let index: Int
  let selected: Bool

  var body: some View {
    Text(localized(tabs[index])).lineLimit(1).minimumScaleFactor(0.76)
      .font(.system(size: Language.current == "en" ? 12 : 13, weight: .semibold))
      .frame(width: Language.current == "en"
        ? [77.5, 74, 97.5, 90.5, 83][index] : [106, 80, 112, 112, 92][index], height: 35)
      .foregroundStyle(selected ? Color.black : .white.opacity(0.6))
      .background(selected ? Color.white : Color.clear, in: Capsule())
      .contentShape(Rectangle())
  }
}
