// Standalone paired regression check. Both monitors must use the standard left
// click, English CPU label and the same process/tool visibility on one display.
// Run with at least one connected accessory reporting a battery level.
import Cocoa

enum Check: String, Error {
  case app, button, alreadyOpen, press, permission, missingPanel, noReference, mismatch
}

func attribute<T>(_ node: AXUIElement, _ key: String) -> T? {
  var result: CFTypeRef?
  guard AXUIElementCopyAttributeValue(node, key as CFString, &result) == .success else { return nil }
  return result as? T
}

struct Reading: Equatable {
  let height: CGFloat
  let rows: [String]
}

func sample(_ id: String, reference: Bool) throws -> Reading {
  let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)
  guard apps.count == 1, let app = apps.first else { throw Check.app }
  let root = AXUIElementCreateApplication(app.processIdentifier)
  guard let bar: AXUIElement = attribute(root, "AXExtrasMenuBar"),
    let items: [AXUIElement] = attribute(bar, "AXChildren"),
    let item = items.first(where: {
      let label: String = attribute($0, "AXDescription") ?? ""
      return label.contains("CPU usage")
    }) else { throw Check.button }
  func panel() -> (AXUIElement, CGFloat)? {
    let windows: [AXUIElement] = attribute(root, "AXWindows") ?? []
    for window in windows {
      guard let value: AXValue = attribute(window, "AXSize") else { continue }
      var size = CGSize.zero
      if AXValueGetValue(value, .cgSize, &size), size.width == 340, size.height > 300 {
        return (window, size.height)
      }
    }
    return nil
  }
  guard panel() == nil else { throw Check.alreadyOpen }
  guard AXUIElementPerformAction(item, "AXPress" as CFString) == .success else { throw Check.press }
  defer { if panel() != nil { AXUIElementPerformAction(item, "AXPress" as CFString) } }
  Thread.sleep(forTimeInterval: 1.2)
  guard let (window, height) = panel() else { throw Check.missingPanel }
  var rows = [String]()
  func collect(_ node: AXUIElement, depth: Int) {
    guard depth < 6 else { return }
    let role: String = attribute(node, "AXRole") ?? ""
    if role == (reference ? "AXImage" : "AXUnknown") {
      let label: String = attribute(node, reference ? "AXHelp" : "AXDescription") ?? ""
      if label.range(of: #" [0-9]{1,3}%$"#, options: .regularExpression) != nil { rows.append(label) }
    }
    let children: [AXUIElement] = attribute(node, "AXChildren") ?? []
    for child in children { collect(child, depth: depth + 1) }
  }
  collect(window, depth: 0)
  return Reading(height: height, rows: rows.sorted())
}

do {
  guard AXIsProcessTrusted() else { throw Check.permission }
  let expected = try sample("com.tw93.MoleApp", reference: true)
  guard !expected.rows.isEmpty else { throw Check.noReference }
  for _ in 0..<2 {
    let actual = try sample("local.burrow.Cleaner.Next", reference: false)
    guard actual == expected else { throw Check.mismatch }
  }
  print("PASS — matched panel height and \(expected.rows.count) spoken battery rows on both opens")
} catch {
  print("Panel check failed (\(error)). Check accessory levels, visibility and display settings.")
  exit(1)
}
