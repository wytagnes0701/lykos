import Carbon
import Cocoa

// Only the pasteboard generation is retained. Finder owns the selection, transfer and undo.
struct FinderTransfer {
  private(set) var generation: Int?
  mutating func copied(before: Int, after: Int, files: Bool) {
    generation = files && before != after ? after : nil
  }
  mutating func clear() { generation = nil }
  mutating func ready(_ count: Int, files: Bool) -> Bool {
    if count != generation || !files { clear() }
    return generation != nil
  }
}

@MainActor final class FinderCut: NSObject, ObservableObject {
  static let shared = FinderCut()
  @Published private(set) var problem = ""
  private var transfer = FinderTransfer()
  private var handler: EventHandlerRef?
  private var cut: EventHotKeyRef?
  private var paste: EventHotKeyRef?
  private var observer: Any?
  private var request = UUID()
  private var enabled = false
  private let board = NSPasteboard.general
  private var finder: NSRunningApplication? {
    guard let app = NSWorkspace.shared.frontmostApplication,
      app.bundleIdentifier == "com.apple.finder",
      app.bundleURL?.path == "/System/Library/CoreServices/Finder.app"
    else { return nil }
    return app
  }
  func configure(_ on: Bool) {
    enabled = on
    problem = ""
    if !on, let observer {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      self.observer = nil
    }
    if on && observer == nil {
      observer = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in self?.refresh() }
      }
    }
    if !on {
      request = UUID()
      transfer.clear()
    }
    refresh()
  }
  private func releaseKeys() {
    if let cut { UnregisterEventHotKey(cut) }
    if let paste { UnregisterEventHotKey(paste) }
    cut = nil
    paste = nil
  }
  private func refresh() {
    releaseKeys()
    guard enabled, finder != nil, AXIsProcessTrusted() else { return }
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
            id.signature == 0x4252_4643
          else { return OSStatus(eventNotHandledErr) }
          let key = id.id
          Task { @MainActor in FinderCut.shared.invoke(key) }
          return noErr
        }, 1, &event, nil, &handler)
      guard status == noErr else {
        problem = "Unable to register Finder shortcuts."
        return
      }
    }
    func register(_ key: Int, _ id: UInt32) -> EventHotKeyRef? {
      var ref: EventHotKeyRef?
      guard
        RegisterEventHotKey(
          UInt32(key), UInt32(cmdKey), EventHotKeyID(signature: 0x4252_4643, id: id),
          GetApplicationEventTarget(), 0, &ref) == noErr
      else { return nil }
      return ref
    }
    cut = register(kVK_ANSI_X, 1)
    guard cut != nil else {
      problem = "Another shortcut is using ⌘X."
      return
    }
    if transfer.generation != nil
      && transfer.ready(board.changeCount, files: board.types?.contains(.fileURL) == true)
    {
      paste = register(kVK_ANSI_V, 2)
      if paste == nil {
        transfer.clear()
        problem = "Another shortcut is using ⌘V. Use Finder’s Move Item Here command."
      }
    }
  }
  static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
      return nil
    }
    return value
  }
  static func commands(_ app: AXUIElement) -> [String: AXUIElement] {
    guard let bar = attribute(app, "AXMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID() else {
      return [:]
    }
    func children(_ e: AXUIElement) -> [AXUIElement] {
      attribute(e, "AXChildren") as? [AXUIElement] ?? []
    }
    for entry in children(bar as! AXUIElement) {
      guard let menu = children(entry).first else { continue }
      var items = [String: AXUIElement]()
      for item in children(menu) {
        guard let key = attribute(item, "AXMenuItemCmdChar") as? String,
          ["X", "C", "V"].contains(key),
          let mask = attribute(item, "AXMenuItemCmdModifiers") as? Int
        else { continue }
        if mask == 0 { items[key] = item } else if mask == 2 && key == "V" { items["Move"] = item }
      }
      if items["X"] != nil && items["C"] != nil && items["V"] != nil { return items }
    }
    return [:]
  }
  func invoke(_ key: UInt32) {
    guard !DryRun.active else { return }
    guard enabled, let front = finder, AXIsProcessTrusted() else {
      refresh()
      return
    }
    defer { refresh() }
    let app = AXUIElementCreateApplication(front.processIdentifier)
    AXUIElementSetMessagingTimeout(app, 0.35)
    let items = Self.commands(app)
    func available(_ key: String) -> Bool {
      guard let item = items[key] else { return false }
      return Self.attribute(item, "AXEnabled") as? Bool == true
    }
    func press(_ key: String) -> Bool {
      guard let item = items[key], finder?.processIdentifier == front.processIdentifier else {
        return false
      }
      return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }
    var editing = false
    if let raw = Self.attribute(app, "AXFocusedUIElement"),
      CFGetTypeID(raw) == AXUIElementGetTypeID()
    {
      let role = Self.attribute(raw as! AXUIElement, "AXRole") as? String ?? ""
      editing = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(role)
    }
    if key == 1 {
      transfer.clear()
      request = UUID()
      if editing || available("X") {
        _ = press("X")
        return
      }
      let before = board.changeCount
      guard press("C") else {
        NSSound.beep()
        return
      }
      let token = request
      Task {
        for _ in 0..<35 {
          try? await Task.sleep(for: .milliseconds(15))
          guard enabled, request == token, finder?.processIdentifier == front.processIdentifier
          else { return }
          if board.changeCount != before && board.types?.contains(.fileURL) == true {
            transfer.copied(before: before, after: board.changeCount, files: true)
            refresh()
            return
          }
        }
      }
    } else if key == 2 {
      guard !editing,
        transfer.ready(board.changeCount, files: board.types?.contains(.fileURL) == true)
      else {
        _ = press("V")
        return
      }
      guard let count = transfer.generation, board.changeCount == count, press("Move") else {
        NSSound.beep()
        return
      }
      transfer.clear()
    }
  }
}
