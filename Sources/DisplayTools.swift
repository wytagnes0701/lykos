import Cocoa
import CoreAudio
import SwiftUI

enum DisplayLevel {
  static func adjust(_ old: Float, up: Bool) -> Float {
    min(1, max(0.0625, old + (up ? 0.0625 : -0.0625)))
  }
  static let library = dlopen(
    "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
    RTLD_LAZY | RTLD_LOCAL)
  static func brightness(_ display: CGDirectDisplayID) -> Float? {
    guard let library, let function = dlsym(library, "DisplayServicesGetBrightness") else {
      return nil
    }
    typealias Read = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    var level: Float = 0
    guard unsafeBitCast(function, to: Read.self)(display, &level) == 0, (0...1).contains(level)
    else { return nil }
    return level
  }
  static func change(_ display: CGDirectDisplayID, up: Bool) -> Bool {
    guard !DryRun.active else { return false }
    guard CGDisplayIsBuiltin(display) == 0, let old = brightness(display), let library,
      let function = dlsym(library, "DisplayServicesSetBrightness")
    else { return false }
    typealias Write = @convention(c) (UInt32, Float) -> Int32
    return unsafeBitCast(function, to: Write.self)(display, adjust(old, up: up)) == 0
  }
  static func audio(_ code: Int) -> Bool {
    guard !DryRun.active else { return false }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: 0)
    var device: UInt32 = 0
    var length: UInt32 = 4
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &length, &device) == noErr,
      device != 0
    else { return false }
    address.mSelector = kAudioDevicePropertyTransportType
    var transport: UInt32 = 0
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &length, &transport) == noErr,
      [
        kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort,
        kAudioDeviceTransportTypeUSB,
      ].contains(transport)
    else { return false }
    address.mScope = kAudioDevicePropertyScopeOutput
    address.mSelector = code == 7 ? kAudioDevicePropertyMute : kAudioDevicePropertyVolumeScalar
    var writable: DarwinBoolean = false
    guard AudioObjectIsPropertySettable(device, &address, &writable) == noErr, writable.boolValue
    else { return false }
    var raw: UInt32 = 0
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &length, &raw) == noErr else {
      return false
    }
    if code == 7 {
      raw = raw == 0 ? 1 : 0
    } else {
      let level = Float(bitPattern: raw)
      guard (0...1).contains(level) else { return false }
      raw = min(1, max(0, level + (code == 0 ? 0.0625 : -0.0625))).bitPattern
    }
    return AudioObjectSetPropertyData(device, &address, 0, nil, length, &raw) == noErr
  }
}

extension NSScreen {
  var externalID: CGDirectDisplayID? {
    guard let id = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
      CGDisplayIsBuiltin(id) == 0
    else { return nil }
    return id
  }
}

@MainActor final class DisplayTools: NSObject, ObservableObject {
  static let shared = DisplayTools()
  @Published private(set) var blanked = false
  @Published private(set) var problem = ""
  private var covers = [NSWindow]()
  private var shades = [CGDirectDisplayID: NSWindow]()
  private var tap: CFMachPort?
  private var source: CFRunLoopSource?
  private var consumed = Set<Int>()
  private var cleaning = false
  private var mediaEnabled = false
  private var previous: NSRunningApplication?
  override init() {
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(reset), name: NSApplication.didChangeScreenParametersNotification,
      object: nil)
  }
  @objc private func reset() {
    restore()
    clearShades()
  }
  func clearShades() {
    shades.values.forEach { $0.orderOut(nil) }
    shades.removeAll()
  }
  func restore() {
    covers.forEach { $0.orderOut(nil) }
    covers = []
    blanked = false
    if NSApp.isActive, let previous, previous.processIdentifier != getpid() {
      previous.activate(options: [])
    }
    previous = nil
  }
  private func layer(_ screen: NSScreen, interactive: Bool) -> NSWindow {
    let window =
      interactive
      ? CleaningWindow(
        contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
      : NSWindow(
        contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.backgroundColor = .black
    window.level = .screenSaver
    window.hasShadow = false
    window.ignoresMouseEvents = !interactive
    window.collectionBehavior = [.stationary, .canJoinAllSpaces, .fullScreenAuxiliary]
    return window
  }
  nonisolated static func blankTargets(_ ids: [CGDirectDisplayID?], only: CGDirectDisplayID?) -> [CGDirectDisplayID] {
    let external = ids.compactMap { $0 }
    guard Set(external).count == external.count else { return [] }
    var targets = external.filter { only == nil || only == $0 }
    // A closed notebook may have only external screens. Keep its main one visible.
    if !targets.isEmpty && targets.count == ids.count { targets.removeFirst() }
    return targets
  }
  func relativeBrightness(_ id: CGDirectDisplayID) -> Double {
    1 - Double(shades[id]?.alphaValue ?? 0)
  }
  func dim(_ id: CGDirectDisplayID, to value: Double) {
    if DryRun.preview("Display", "Brightness \(value)") { return }
    guard value.isFinite, let screen = NSScreen.screens.first(where: { $0.externalID == id }) else { return }
    if value >= 1 {
      shades.removeValue(forKey: id)?.orderOut(nil)
      return
    }
    let shade = shades[id] ?? layer(screen, interactive: false)
    shade.alphaValue = 1 - max(0.125, value)
    shade.orderFrontRegardless()
    shades[id] = shade
  }
  func toggle(only display: CGDirectDisplayID? = nil) {
    if DryRun.preview("Display", "Toggle display") { return }
    if blanked {
      restore()
      return
    }
    let all = NSScreen.screens
    let targets = Self.blankTargets(all.map(\.externalID), only: display)
    let screens = all.filter { $0.externalID.map(targets.contains) == true }
    guard !screens.isEmpty else {
      NSSound.beep()
      return
    }
    previous = NSWorkspace.shared.frontmostApplication
    covers = screens.map { screen in
      let window = layer(screen, interactive: true)
      window.contentView = NSHostingView(
        rootView: Color.black.contentShape(Rectangle()).onTapGesture(count: 2) { [weak self] in
          self?.restore()
        }.onExitCommand { [weak self] in self?.restore() })
      return window
    }
    blanked = true
    NSApp.activate(ignoringOtherApps: true)
    covers.forEach { $0.orderFrontRegardless() }
    covers.first?.makeKey()
  }
  func setCleaning(_ on: Bool) {
    cleaning = on
    configure()
  }
  func setMedia(_ on: Bool) {
    mediaEnabled = on
    if !on { clearShades() }
    configure()
  }
  nonisolated static func permissionIssue(cleaning: Bool, media: Bool, trusted: Bool) -> String {
    (cleaning || media) && !trusted ? "Media keys unavailable. Check Accessibility for Lykos." : ""
  }
  private func configure() {
    let trusted = AXIsProcessTrusted()
    problem = Self.permissionIssue(cleaning: cleaning, media: mediaEnabled, trusted: trusted)
    guard (cleaning || mediaEnabled) && trusted else {
      if let tap { CFMachPortInvalidate(tap) }
      if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
      tap = nil
      source = nil
      consumed = []
      return
    }
    if tap != nil { return }
    // Subscribe only to system-defined events, never keyDown or keyUp.
    let mask = CGEventMask(1) << NSEvent.EventType.systemDefined.rawValue
    let listener = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
      eventsOfInterest: mask,
      callback: { _, type, event, _ in
        MainActor.assumeIsolated {
          let service = DisplayTools.shared
          if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = service.tap { CGEvent.tapEnable(tap: port, enable: true) }
          } else if let media = NSEvent(cgEvent: event), service.handle(media) {
            return nil
          }
          return Unmanaged.passUnretained(event)
        }
      }, userInfo: nil)
    guard let listener, let loop = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, listener, 0)
    else {
      problem = "Media keys unavailable. Check Accessibility for Lykos."
      return
    }
    tap = listener
    source = loop
    CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
    CGEvent.tapEnable(tap: listener, enable: true)
  }
  nonisolated static func handlesMedia(_ code: Int, cleaning: Bool) -> Bool {
    [0, 1, 2, 3, 7].contains(code) || (cleaning && (16...23).contains(code))
  }
  private func handle(_ event: NSEvent) -> Bool {
    guard !DryRun.active else { return false }
    guard event.type == .systemDefined, event.subtype.rawValue == 8 else { return false }
    let code = (event.data1 >> 16) & 65535
    let phase = (event.data1 >> 8) & 255
    if phase == 11 { return consumed.remove(code) != nil }
    guard Self.handlesMedia(code, cleaning: cleaning) else { return false }
    guard phase == 10 else { return false }
    if cleaning {
      consumed.insert(code)
      return true
    }
    guard mediaEnabled else { return false }
    if code == 2 || code == 3 {
      guard
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
        let id = screen.externalID
      else { return false }
      let up = code == 2
      if shades[id] != nil || !DisplayLevel.change(id, up: up) {
        dim(id, to: Double(DisplayLevel.adjust(Float(relativeBrightness(id)), up: up)))
      }
    } else if !DisplayLevel.audio(code) {
      return false
    }
    consumed.insert(code)
    return true
  }
}
