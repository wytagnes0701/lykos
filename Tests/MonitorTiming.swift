// Standalone AX timing probe. Run with the CPU menu label enabled, standard click
// behavior and the compact panel closed. No settings changes or pointer motion.
import Cocoa

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}
func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  let started = now()
  let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
  let elapsed = now() - started
  if elapsed > 0.1 || result == .cannotComplete {
    print("AX read", name, "status", result.rawValue, "ms", Int(elapsed * 1000))
  }
  guard result == .success else { return nil }
  return value
}
func children(_ element: AXUIElement) -> [AXUIElement] {
  read(element, "AXChildren") as? [AXUIElement] ?? []
}
let reference = CommandLine.arguments.contains("--mole")
let id = reference ? "com.tw93.MoleApp" : "local.burrow.Cleaner.Next"
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)
guard AXIsProcessTrusted(), apps.count == 1, let app = apps.first else {
  fail("Requires Accessibility access and one running instance of " + id)
}
let root = AXUIElementCreateApplication(app.processIdentifier)
guard let extras = read(root, "AXExtrasMenuBar"),
  let button = children(extras as! AXUIElement).first(where: {
    (read($0, "AXDescription") as? String ?? "").contains("CPU usage")
  }) else { fail("Enable the English CPU usage label before measuring") }

func panel() -> AXUIElement? {
  for window in read(root, "AXWindows") as? [AXUIElement] ?? [] {
    guard let value = read(window, "AXSize") else { continue }
    var size = CGSize.zero
    AXValueGetValue(value as! AXValue, .cgSize, &size)
    if size.width == 340 && size.height > 300 { return children(window).first }
  }
  return nil
}
func press() {
  guard AXUIElementPerformAction(button, "AXPress" as CFString) == .success else {
    fail("Menu item did not accept the press")
  }
}
func now() -> Double { ProcessInfo.processInfo.systemUptime }
let durations = CommandLine.arguments.contains("--stress")
  ? Array(repeating: 1.0, count: 20) : [12.0, 2, 2]
for (index, duration) in durations.enumerated() {
  guard panel() == nil else { fail("Panel already open") }
  print("Open", index + 1)
  let start = now()
  press()
  print("Press ms", Int((now() - start) * 1000))
  var previous = "", last = ""
  var first: Double?
  while now() - start < duration {
    let title = read(button, "AXDescription") as? String ?? ""
    if title != last {
      print(String(format: "%.3f", now() - start), "strip", title)
      last = title
    }
    if let group = panel() {
      for cell in children(group).prefix(4) {
        let value = read(cell, "AXValue") as? String ?? read(cell, "AXDescription") as? String ?? ""
        guard value.hasPrefix("CPU,") else { continue }
        if previous != value {
          let elapsed = now() - start
          if first == nil { first = elapsed }
          print(String(format: "%.3f", elapsed), "card", value)
          previous = value
        }
        break
      }
    } else if now() - start > 0.6 {
      let elapsed = now() - start
      let state = first == nil ? "not detected on open" : "lost during sampling"
      // Reinspect for diagnostics only. The original deadline still fails.
      let visible = panel() != nil
      if visible { press() }
      fail("Panel \(state) at \(elapsed)s, present on recheck: \(visible)")
    }
    usleep(first == nil ? 10000 : 85000)
  }
  if panel() != nil { press() }
  guard let first, first < 0.6 else { fail("CPU card did not become available within 600 ms") }
  print("Ready ms", Int((first * 1000).rounded()))
  usleep(500000)
}
