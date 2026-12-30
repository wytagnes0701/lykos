import Carbon
import SwiftUI

@MainActor final class Shortcut {
  static let shared = Shortcut()
  private var registered = [HotAction: KeyChoice]()
  var recording = false
  private var handler: EventHandlerRef?
  private var keys = [HotAction: EventHotKeyRef]()
  var show: (() -> Void)?
  func change(_ name: String, action: HotAction = .open) -> Bool {
    if name == "Off" {
      registered[action] = nil
      if let hotKey = keys[action] { UnregisterEventHotKey(hotKey) }
      keys[action] = nil
      return true
    }
    guard let choice = KeyChoice(name) else { return false }
    if registered[action] == choice { return true }
    guard !registered.values.contains(choice) else { return false }
    if handler == nil {
      var event = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      let status = InstallEventHandler(
        GetApplicationEventTarget(),
        { _, event, _ in
          var id = EventHotKeyID()
          guard
            GetEventParameter(
              event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
              nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
            id.signature == 0x4252_5731, let action = HotAction(rawValue: id.id)
          else { return OSStatus(eventNotHandledErr) }
          Task { @MainActor in if !Shortcut.shared.recording { action.perform() } }
          return noErr
        }, 1, &event, nil, &handler)
      guard status == noErr else { return false }
    }
    var next: EventHotKeyRef?
    guard
      RegisterEventHotKey(
        choice.code, choice.flags,
        EventHotKeyID(signature: 0x4252_5731, id: action.rawValue), GetApplicationEventTarget(), 0,
        &next)
        == noErr
    else { return false }
    if let hotKey = keys[action] { UnregisterEventHotKey(hotKey) }
    registered[action] = choice
    keys[action] = next
    return true
  }
}

enum HotAction: UInt32, CaseIterable {
  case open = 1
  case panel, awake, screen, desktop, fan, external
  var preference: String { String(describing: self) + "Shortcut" }
  var suggestion: String {
    switch self {
    case .open: "⌃⌥⌘B"
    case .panel: "⌃⌥⌘M"
    case .awake: "⌃⌥⌘K"
    case .screen: "⌃⌥⌘S"
    case .desktop: "⌃⌥⌘H"
    case .fan: "⌃⌥⌘F"
    case .external: "⌃⌥⌘D"
    }
  }
  var title: String {
    switch self {
    case .open: "Open Lykos"
    case .panel: "Menu bar panel"
    case .awake: "Keep Screen On"
    case .screen: "Clean Screen"
    case .desktop: "Hide Desktop"
    case .external: "External display"
    case .fan: "Fan Cooling"
    }
  }
  @MainActor func perform() {
    switch self {
    case .open: Shortcut.shared.show?()
    case .panel: MenuController.shared.toggle()
    case .awake: MenuController.shared.perform(.awake)
    case .screen: MenuController.shared.perform(.screen)
    case .desktop: MenuController.shared.perform(.desktop)
    case .external: DisplayTools.shared.toggle()
    case .fan:
      if ControlSession.fan.mode != nil {
        ControlSession.fan.stop()
      } else {
        MenuController.shared.perform(.fan)
      }
    }
  }
}
struct KeyChoice: Equatable {
  static let labels: [UInt32: String] = [
    0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B",
    12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4",
    22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O",
    32: "U", 33: "[", 34: "I", 35: "P", 36: "Return", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
    42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 49: "Space", 50: "\u{60}", 123: "←",
    124: "→", 125: "↓", 126: "↑",
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
    109: "F10", 103: "F11", 111: "F12",
  ]
  static let modifiers = [
    (UInt32(controlKey), "⌃"), (UInt32(optionKey), "⌥"), (UInt32(shiftKey), "⇧"),
    (UInt32(cmdKey), "⌘"),
  ]
  let code: UInt32
  let flags: UInt32
  var label: String {
    Self.modifiers.filter { flags & $0.0 != 0 }.map { $0.1 }.joined() + Self.labels[code]!
  }
  init?(_ raw: String) {
    var name = raw
    var mask: UInt32 = 0
    for (flag, glyph) in Self.modifiers where name.hasPrefix(glyph) {
      mask |= flag
      name.removeFirst()
    }
    if mask == 0 && ["B", "M", "Space", "Return", "1", "2", "3", "4", "5"].contains(name) {
      mask = UInt32(cmdKey | optionKey)
    }
    guard let key = Self.labels.first(where: { $0.value == name })?.key else { return nil }
    self.init(code: key, flags: mask)
  }
  init?(code: UInt32, flags: UInt32) {
    guard Self.labels[code] != nil, flags.nonzeroBitCount >= 2,
      flags & ~UInt32(cmdKey | optionKey | shiftKey | controlKey) == 0
    else { return nil }
    self.code = code
    self.flags = flags
    guard !["⇧⌘Q", "⇧⌘W", "⇧⌘N", "⇧⌘3", "⇧⌘4", "⇧⌘5", "⌃⌘Q", "⌃⌘Space"].contains(label) else {
      return nil
    }
  }
}
struct KeyRecorder: NSViewRepresentable {
  let receive: (KeyChoice?) -> Void
  final class Capture: NSView {
    var receive: ((KeyChoice?) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard window?.firstResponder === self, event.type == .keyDown else { return false }
      keyDown(with: event)
      return true
    }
    override func keyDown(with event: NSEvent) {
      guard !event.isARepeat else { return }
      if event.keyCode == 53 {
        receive?(nil)
        return
      }
      let m = event.modifierFlags
      var flags: UInt32 = 0
      if m.contains(.control) { flags |= UInt32(controlKey) }
      if m.contains(.option) { flags |= UInt32(optionKey) }
      if m.contains(.command) { flags |= UInt32(cmdKey) }
      if m.contains(.shift) { flags |= UInt32(shiftKey) }
      guard let key = KeyChoice(code: UInt32(event.keyCode), flags: flags) else {
        NSSound.beep()
        return
      }
      receive?(key)
    }
  }
  func makeNSView(context: Context) -> Capture { Capture() }
  func updateNSView(_ view: Capture, context: Context) { view.receive = receive }
}
enum ShortcutCommand: String {
  case change = "Change Shortcut"
  case suggest = "Use Suggested Shortcut"
  case remove = "Turn Off Shortcut"

  static func options(for choice: String) -> [Self] {
    choice == "Off" ? [.change, .suggest] : [.change, .remove, .suggest]
  }
}

struct ShortcutPicker: View {
  let action: HotAction
  @ObservedObject var tools: ToolState
  @Binding var menu: SettingsMenu?
  @State private var choice = "Off"
  @State private var recording = false
  func save(_ next: String) {
    if DryRun.preview("Shortcut", next) { return }
    guard Shortcut.shared.change(next, action: action) else {
      tools.failure = localized("That shortcut is already in use. Choose another combination.")
      return
    }
    UserDefaults.standard.set(next, forKey: action.preference)
    choice = next
  }
  var body: some View {
    let value = KeyChoice(choice)?.label ?? localized("Off")
    Button {
      let options = ShortcutCommand.options(for: choice)
      let rows = options.map { localized($0.rawValue) }
      let font = NSFont.systemFont(ofSize: 13, weight: .medium)
      let width = rows.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
      menu = SettingsMenu(
        title: action.preference, rows: rows, hints: [], selected: -1, characters: [],
        metric: false, minimumWidth: max(188, ceil(width) + 36)
      ) { index in
        switch options[index] {
        case .change: recording = true
        case .suggest: save(action.suggestion)
        case .remove: save("Off")
        }
      }
    } label: {
      HStack(spacing: 7) {
        Text(verbatim: value).lineLimit(1)
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .medium))
          .opacity(0.65)
      }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 9).frame(minWidth: 51, minHeight: 24)
        .background(.white.opacity(0.09), in: Capsule()).contentShape(Rectangle())
    }.buttonStyle(.plain)
    .accessibilityLabel(localized("Change Shortcut"))
    .accessibilityValue(localized(action.title) + ", " + value)
    .anchorPreference(key: SettingsAnchor.self, value: .bounds) {
      menu?.title == action.preference ? $0 : nil
    }
    .onAppear { choice = UserDefaults.standard.string(forKey: action.preference) ?? "Off" }
    .popover(isPresented: $recording) {
      VStack(spacing: 10) {
        Text(localized(action.title)).font(.headline)
        Text(localized("Press two or more modifiers and a key.")).font(.callout)
        Text(localized("Press Esc to cancel")).foregroundStyle(.secondary)
        Button(localized("Cancel")) { recording = false }
      }.padding(18).background(
        KeyRecorder { key in
          recording = false
          if let key { save(key.label) }
        }
      ).onAppear { Shortcut.shared.recording = true }.onDisappear {
        Shortcut.shared.recording = false
      }
    }
  }
}
