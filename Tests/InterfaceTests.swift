import SwiftUI

enum InterfaceTests {
  @MainActor static func run() {
    for mask in 0..<8 {
      let visible = UpdatesResultRow.showsSelection(hovered: mask & 1 != 0,
        hasSelection: mask & 2 != 0, voiceOver: mask & 4 != 0)
      precondition(visible == (mask != 0))
    }
    print("PASS RowAccess mock — Updates selection visibility for hover, selection and VoiceOver")

    precondition(tabs == ["Clean", "Apps", "Optimize", "Analyze", "Status"])
    for selected in tabs.indices {
      let hints = tabs.indices.map { InterfaceNavigation.tabHint($0 == selected) }
      precondition(hints.indices.filter { !hints[$0].isEmpty } == [selected])
      precondition(hints[selected] == localized("Use the left and right arrow keys to move between tabs"))
    }
    let directions: [KeyEquivalent] = [.leftArrow, .rightArrow]
    for i in tabs.indices {
      for key in directions {
        func move(_ modifiers: EventModifiers = [], blocked: Bool = false,
          editing: Bool = false, reviewing: Bool = false) -> Int? {
          InterfaceNavigation.tab(from: i, key: key, modifiers: modifiers,
            obstructed: blocked, editing: editing, reviewing: reviewing)
        }
        precondition(move() == (i + (key == .leftArrow ? 4 : 1)) % 5)
        precondition(move(blocked: true) == nil && move(editing: true) == nil && move(reviewing: true) == nil)
        for modifier: EventModifiers in [.control, .shift, .command, .option, [.command, .shift]] {
          precondition(move(modifier) == nil)
        }
      }
    }
    precondition(InterfaceNavigation.tab(from: 1, key: "[", modifiers: .command,
      obstructed: false, editing: false, reviewing: false) == nil)
    print("PASS Navigation mock — all five tabs, wrap, text input, reviews, overlays and modified arrows")

    let items = Utility.allCases
    func next(_ current: Utility?, _ key: KeyEquivalent, _ flags: EventModifiers = []) -> Utility? {
      InterfaceNavigation.utility(from: current, key: key, modifiers: flags)
    }
    precondition(next(nil, .upArrow) == items.last && next(nil, .downArrow) == items.first)
    for (index, item) in items.enumerated() {
      precondition(next(item, .upArrow) == items[(index+items.count-1)%items.count])
      precondition(next(item, .downArrow) == items[(index+1)%items.count])
      precondition(next(item, .home) == items.first && next(item, .end) == items.last)
      precondition(next(item, .upArrow, .option) == nil && next(item, .return) == nil)
    }
    var choices = SettingsMenu(title: "Test", rows: ["A","B","C","D"], hints: [],
      selected: 1, characters: [], metric: false, disabledRows: [0,3], choose: { _ in preconditionFailure() })
    precondition(choices.boundary(last: false) == 1 && choices.boundary(last: true) == 2)
    choices.disabledRows = [0,1,2,3]
    precondition(choices.boundary(last: false) == nil && choices.boundary(last: true) == nil)
    print("PASS Menu mock — ten utilities, Home, End, modifier protection and disabled boundaries")

    precondition(InterfaceNavigation.tabHint(false).isEmpty && !InterfaceNavigation.tabHint(true).isEmpty)
    precondition(InterfaceNavigation.runtimeAction(open: false) != InterfaceNavigation.runtimeAction(open: true))
    for open in [false,true] {
      let title = InterfaceNavigation.runtimeAction(open: open)
      precondition(title.contains(localized("Runtime installers")) && !title.contains("{value}"))
    }
    let normal = InterfaceMotion(reduced: false), reduced = InterfaceMotion(reduced: true)
    precondition(normal.rotating(still: false) && !normal.rotating(still: true))
    precondition(normal.delay > 0 && abs(normal.delay + normal.reveal - normal.orbit) < 0.001)
    precondition(normal.menu < normal.panel && normal.panel < normal.orbit)
    precondition(!reduced.rotating(still: false) && !reduced.rotating(still: true))
    precondition([reduced.menu,reduced.panel,reduced.orbit,reduced.reveal,reduced.delay].allSatisfy { $0 == 0 })
    print("PASS Motion mock — reveal timing, stationary secondary globe and immediate reduced motion")

    _ = NSApplication.shared
    // ImageRenderer cannot move first responder. Render the exact label for both
    // focus states, including the checkmark shown by the two toggleable tools.
    for item in items {
      for active in (item == .awake || item == .desktop ? [false, true] : [false]) {
        for highlighted in [false, true] {
          for scale in [1, 2] {
            let label = UtilityMenuLabel(item: item, active: active, highlighted: highlighted)
              .frame(width: 220).foregroundStyle(.white).accentColor(.blue).background(Color.black)
            let renderer = ImageRenderer(content: label)
            renderer.scale = CGFloat(scale)
            let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
            let fill = bitmap.colorAt(x: 8 * scale, y: 14 * scale)!.usingColorSpace(.sRGB)!
            precondition((fill.redComponent > 0.04) == highlighted)
            for x in 6 * scale..<214 * scale {
              for y in [0, 1, 26, 27] {
                let pixel = bitmap.colorAt(x: x, y: y * scale)!.usingColorSpace(.sRGB)!
                precondition(pixel.blueComponent - pixel.redComponent < 0.45, "Blue menu outline")
              }
            }
          }
        }
      }
    }
    let tools = ToolState()
    tools.more = true
    // Match Root's plain button style. Native bordered buttons add bezel padding.
    let menu = UtilityMenu(tools: tools).buttonStyle(.plain).preferredColorScheme(.dark)
    let renderer = ImageRenderer(content: menu)
    renderer.scale = 1
    guard let image = renderer.cgImage else { preconditionFailure("Missing menu rendering") }
    let expectedWidth = Language.current == "en" ? 220 : 264
    let expectedHeight = items.count * 32 + 2 * 13 + 8
    precondition(image.width == expectedWidth && image.height == expectedHeight,
      "Unexpected menu size \(image.width) x \(image.height)")
    precondition(tools.more && tools.panel == nil && tools.awake == nil && tools.covers.isEmpty)
    print("PASS Interface mock — localized actions and offscreen More layout without invoking tools")
  }
}

private struct TabFixture: View {
  @FocusState private var focus: Int?
  let selected: Int
  var body: some View {
    NavigationStrip(tab: .constant(selected), navigationFocus: $focus, obstructed: false) {}
      .accentColor(.blue).background(Color(red: 0.15, green: 0.19, blue: 0.30))
  }
}

extension InterfaceTests {
  @MainActor static func tabAppearance() {
    _ = NSApplication.shared
    let english = Language.current == "en"
    let widths = english ? [155, 148, 195, 181, 166] : [212, 160, 224, 224, 184]
    let inset = english ? 99 : 96
    for index in tabs.indices {
      let renderer = ImageRenderer(content: TabFixture(selected: index))
      renderer.scale = 2
      guard let image = renderer.cgImage else { preconditionFailure("Missing navigation strip") }
      precondition(image.height == 86 && image.width == inset + widths.reduce(0, +) + 8)
      let rep = NSBitmapImageRep(cgImage: image)
      var start = inset
      for (i, width) in widths.enumerated() {
        let color = rep.colorAt(x: start + width / 2, y: 14)!.usingColorSpace(.sRGB)!
        precondition((color.greenComponent > 0.9) == (index == i))
        start += width
      }
      // Check the whole bar, including the More button and inactive tabs.
      for y in stride(from: 0, to: image.height, by: 2) {
        for x in stride(from: 0, to: image.width, by: 2) {
          let color = rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
          precondition(color.blueComponent - color.redComponent < 0.45, "Unexpected blue outline")
        }
      }
    }
    print("PASS Tab appearance — five selections, full navigation strip, icon and inactive tabs")
  }
}
