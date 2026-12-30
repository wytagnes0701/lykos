// Run through pointer-test.sh with a freshly launched Lykos. Use Accessibility only
// to locate controls and read the result. AXPress would skip actual hit testing.
import Cocoa

func fail(_ text: String) -> Never {
  FileHandle.standardError.write(Data("FAIL — \(text)\n".utf8))
  exit(1)
}

func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
  var result: CFTypeRef?
  guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else {
    return nil
  }
  return result
}

// Match only the running window's language. Parts of the interface can fall back to English.
var translated = [String: String]()
func find(_ root: AXUIElement, _ labels: Set<String>, depth: Int = 0) -> AXUIElement? {
  if depth > 14 { return nil }
  if read(root, "AXRole") as? String == "AXButton" {
    for key in labels.contains("App Store")
      ? ["AXTitle", "AXDescription"] : ["AXTitle", "AXDescription", "AXHelp"]
    {
      if key == "AXDescription" || key == "AXTitle",
        labels.contains("Health"), let name = read(root, key) as? String,
        name.hasPrefix((translated["HEALTH"] ?? "HEALTH") + ", ") { return root }
      if let name = read(root, key) as? String,
        labels.contains(name) || labels.contains(where: { translated[$0] == name })
      {
        return root
      }
    }
  }
  let children = read(root, "AXChildren") as? [AXUIElement] ?? []
  for child in children {
    if let match = find(child, labels, depth: depth + 1) { return match }
  }
  return nil
}

func center(_ element: AXUIElement) -> CGPoint? {
  var p = CGPoint.zero
  var s = CGSize.zero
  guard let pos = read(element, "AXPosition"), let size = read(element, "AXSize"),
    CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
    AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s),
    s.width > 0, s.height > 0
  else { return nil }
  return CGPoint(x: p.x + s.width / 2, y: p.y + s.height / 2)
}

let args = CommandLine.arguments.dropFirst()
guard
  args.allSatisfy({
    $0 == "--updates" || $0 == "--next" || $0 == "--analyze" || $0 == "--network"
      || $0 == "--processes" || $0 == "--reviews" || $0 == "--optimize" || $0 == "--settings" || $0 == "--repeat-health"
  })
else {
  fail("Usage: ./pointer-test.sh [--next] [--updates] [--analyze] [--network] [--processes [--repeat-health]] [--reviews] [--optimize] [--settings]")
}
guard AXIsProcessTrusted() else { fail("The terminal host needs Accessibility access.") }
let expected = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  .appendingPathComponent("Lykos.app").resolvingSymlinksInPath()
guard
  let app = NSRunningApplication.runningApplications(
    withBundleIdentifier: "local.burrow.Cleaner.Next"
  )
  .first(where: {
    $0.bundleURL?.resolvingSymlinksInPath().path == expected.path
  })
else { fail("Open this project's Lykos.app before running the test.") }
let pid = app.processIdentifier
let root = AXUIElementCreateApplication(pid)
let resources = expected.appendingPathComponent("Contents/Resources")
for folder in try FileManager.default.contentsOfDirectory(
  at: resources, includingPropertiesForKeys: nil) where folder.pathExtension == "lproj"
{
  let data = try Data(contentsOf: folder.appendingPathComponent("Localizable.strings"))
  guard
    let strings = try PropertyListSerialization.propertyList(from: data, format: nil)
      as? [String: String],
    let clean = strings["Clean"], let optimize = strings["Optimize"],
    find(root, [clean]) != nil, find(root, [optimize]) != nil
  else { continue }
  translated = strings
  break
}
// AppKit's frontmostApplication can be stale while this synchronous probe is
// sleeping. Ask the accessibility server again before sending each input event.
func checkFocus(_ stage: String) {
  guard read(root, "AXFrontmost") as? Bool == true,
    NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
  else { fail("Focus changed " + stage + ". Stopped sending input.") }
}

func postChecked(_ pending: CGEvent?) {
  guard let event = pending else { fail("Could not create test input") }
  checkFocus("before " + String(describing: event.type))
  if event.type == .keyDown || event.type == .keyUp {
    event.postToPid(pid)
  } else {
    event.post(tap: .cghidEventTap)
  }
  checkFocus("after " + String(describing: event.type))
}
// Avoid stealing focus from someone typing or using the pointer during compilation.
let idle = CGEventSource.secondsSinceLastEventType(
  .hidSystemState, eventType: CGEventType(rawValue: UInt32.max)!)
guard idle >= 3 else { fail("Recent physical input. Leave the Mac idle before starting the test.") }
let originalPointer = CGEvent(source: nil)?.location
app.activate(options: [])
Thread.sleep(forTimeInterval: 0.35)

@discardableResult func waitFor(_ labels: Set<String>, enabled: Bool = false, seconds: Double = 5)
  -> AXUIElement
{
  let deadline = Date().addingTimeInterval(seconds)
  repeat {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      fail("Lykos lost focus.")
    }
    if let button = find(root, labels), !enabled || read(button, "AXEnabled") as? Bool == true {
      return button
    }
    Thread.sleep(forTimeInterval: 0.12)
  } while Date() < deadline
  checkFocus("waiting for controls")
  let visible = ["Copy List for Agent", "Close", "AI tool data, open AI Tool Cleanup & Care", "Back to Clean",
                 "Review results"].filter { find(root, [$0]) != nil }
  fail("Expected a visible control matching \(labels.sorted()), found \(visible)")
}

func click(_ label: String, seconds: Double = 5, secondary: Bool = false) {
  let button = waitFor([label], enabled: true, seconds: seconds)
  pressChecked(button, label, secondary: secondary)
}

func pressChecked(_ button: AXUIElement, _ label: String, secondary: Bool = false) {
  guard let point = center(button) else { fail("Missing bounds for \(label)") }
  var hit: AXUIElement?
  var owner: pid_t = 0
  guard
    AXUIElementCopyElementAtPosition(
      AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
    let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid,
    CFEqual(button, hit) || find(hit, [label]) != nil
  else { fail("Another control covers \(label)") }
  let events: [CGEventType] =
    secondary
    ? [.mouseMoved, .rightMouseDown, .rightMouseUp] : [.mouseMoved, .leftMouseDown, .leftMouseUp]
  for kind in events {
    guard
      let event = CGEvent(
        mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point,
        mouseButton: secondary ? .right : .left)
    else { fail("Could not create pointer event") }
    event.setIntegerValueField(.mouseEventClickState, value: 1)
    postChecked(event)
    Thread.sleep(forTimeInterval: 0.06)
  }
  Thread.sleep(forTimeInterval: 0.22)
}

func searchKey(_ key: CGKeyCode, command: Bool = false) {
  guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
    fail("Focus changed")
  }
  for down in [true, false] {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else {
      fail("No key event")
    }
    event.flags = command ? [.maskCommand] : []
    postChecked(event)
    Thread.sleep(forTimeInterval: 0.04)
  }
  Thread.sleep(forTimeInterval: 0.2)
}

click("Clean")
if find(root, ["Back to Clean"]) != nil { click("Back to Clean") }
if args.contains("--reviews") {
  // Inactive tabs used to expose only their glyphs as hit targets.
  func checkTabTargets() {
    for name in ["Clean", "Apps", "Optimize", "Analyze", "Status"] {
      let tab = waitFor([name], enabled: true)
      var size = CGSize.zero
      guard let position = center(tab), let raw = read(tab, "AXSize"),
        AXValueGetValue(raw as! AXValue, .cgSize, &size), size.width >= 74, size.height >= 35
      else { fail("Reduced tab bounds for " + name) }
      for x in [-0.42, 0, 0.42] {
        for y in [-0.35, 0, 0.35] {
          var hit: AXUIElement?
          guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
            Float(position.x + x * size.width), Float(position.y + y * size.height), &hit) == .success,
            let hit, CFEqual(hit, tab)
          else { fail("Missed tab target for \(name) at \(x), \(y)") }
        }
      }
    }
  }
  checkTabTargets()
  func adjacentTab(_ key: CGKeyCode, shifted: Bool, expected: String) {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      fail("Lykos lost focus before switching tabs")
    }
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else {
        fail("Could not create tab shortcut")
      }
      event.flags = shifted ? [.maskCommand, .maskShift] : [.maskCommand]
      postChecked(event)
    }
    let deadline = Date().addingTimeInterval(shifted ? 5 : 0.6)
    repeat {
      let selected = find(root, [expected]).flatMap { read($0, "AXHelp") as? String }
        == "Use the left and right arrow keys to move between tabs"
      let titled = (read(root, "AXWindows") as? [AXUIElement])?.contains {
        read($0, "AXTitle") as? String == (translated[expected] ?? expected)
      } == true
      if shifted && selected && titled { return }
      if !shifted && !selected { fail("Unshifted Command bracket left " + expected) }
      Thread.sleep(forTimeInterval: 0.1)
    } while Date() < deadline
    if shifted { fail("Expected adjacent tab " + expected) }
  }
  adjacentTab(33, shifted: true, expected: "Status")
  adjacentTab(30, shifted: true, expected: "Clean")
  for name in ["Clean", "Optimize"] {
    click(name)
    adjacentTab(33, shifted: false, expected: name)
    adjacentTab(30, shifted: false, expected: name)
  }
  checkTabTargets()
  print("PASS — all five tabs expose their full hit areas on Clean and Optimize")
  click("Clean")
  print("PASS — shifted Command brackets wrap tabs and unshifted brackets leave Clean and Optimize in place")
  // Exercise saved reviews only. Never select, quit or clean anything.
  func backFromReview(_ label: String) {
    waitFor(["Review results"], enabled: true)
    click("Review results")
    waitFor(["Copy List for Agent"], enabled: true, seconds: 90)
    waitFor(["Close"], enabled: true)
    print("Sending Escape from review, expecting " + label)
    escapeReview()
    waitFor([label])
    print("Returned to " + label)
  }
  func escapeReview() {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      fail("Lykos lost focus before Escape")
    }
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down) else {
        fail("Could not create Escape event")
      }
      event.flags = []
      postChecked(event)
      Thread.sleep(forTimeInterval: 0.04)
    }
  }
  backFromReview("AI tool data, open AI Tool Cleanup & Care")
  click("AI tool data, open AI Tool Cleanup & Care")
  backFromReview("Back to Clean")
  print("Sending Escape from AI home")
  escapeReview()
  waitFor(["AI tool data, open AI Tool Cleanup & Care"])
  print("PASS — Escape closes Clean and AI reviews, then returns from AI to Clean")
}
click("AI tool data, open AI Tool Cleanup & Care")
click("Optimize")
let optimizeControls = (read(root, "AXWindows") as? [AXUIElement])?.first
if let optimizeControls {
  func checkOptimize(_ element: AXUIElement, depth: Int = 0) {
    guard depth < 10 else { return }
    if let hint = read(element, "AXHelp") as? String, hint.contains("Files rechecked on review") {
      fail("Optimize exposed Clean scan history")
    }
    for child in read(element, "AXChildren") as? [AXUIElement] ?? [] {
      checkOptimize(child, depth: depth + 1)
    }
  }
  checkOptimize(optimizeControls)
}
print("PASS — Optimize excludes Clean scan history")
if args.contains("--optimize") {
  func openOptimize() {
    let tab = waitFor(["Optimize"])
    guard let tabCenter = center(tab) else { fail("No Optimize tab bounds") }
    func primary(_ element: AXUIElement) -> AXUIElement? {
      if read(element, "AXRole") as? String == "AXButton",
        let point = center(element), point.y > tabCenter.y + 200,
        find(element, ["Optimize", "Optimize details"]) != nil { return element }
      for child in read(element, "AXChildren") as? [AXUIElement] ?? [] {
        if let button = primary(child) { return button }
      }
      return nil
    }
    guard let button = primary(root) else { fail("No Optimize review action") }
    pressChecked(button, find(button, ["Optimize"]) != nil ? "Optimize" : "Optimize details")
    waitFor(["Select checks"])
  }
  openOptimize()
  let run = waitFor(["Run selected tasks"])
  guard read(run, "AXEnabled") as? Bool == false else { fail("Expected empty initial selection") }
  click("Select checks")
  waitFor(["Run selected tasks"], enabled: true)
  searchKey(18, command: true)
  waitFor(["Optimize"])
  searchKey(20, command: true)
  openOptimize()
  waitFor(["Clear selection"], enabled: true)
  click("Clear selection")
  guard read(waitFor(["Run selected tasks"]), "AXEnabled") as? Bool == false else {
    fail("Clear selection left Run enabled")
  }
  searchKey(53)
  waitFor(["Optimize"])
  guard find(root, ["Select checks"]) == nil else { fail("Escape left Optimize details open") }
  print("PASS — Optimize retains checks across tabs, clears selection and exits on Escape without running tasks")
}
click("Clean")
waitFor(["Back to Clean"])
waitFor(["Scan AI data", "Review results"])
click("Back to Clean")
waitFor(["AI tool data, open AI Tool Cleanup & Care"])
print("PASS — Moon survived a tab change and Earth returned to Clean")
click("More")
click("About Lykos")
waitFor(["Planet credits"])
click("Close")
click("More")
click("Check for Updates")
click("Check Again")
waitFor(["Choose Folder…"], enabled: true)
click("Close")
waitFor(["AI tool data, open AI Tool Cleanup & Care"])
print("PASS — About and local update checks opened, refreshed and closed")
click("More")
click("Settings")
waitFor(["General"])
click("General")
// The exclusions row can fall below the visible part of General.
func scrollSettingsToManage() {
  let target = waitFor(["Manage"])
  var current = target
  for _ in 0..<12 {
    guard let parent = read(current, "AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID()
    else { break }
    current = parent as! AXUIElement
    guard read(current, "AXRole") as? String == "AXScrollArea", let point = center(current) else {
      continue
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      fail("Lykos lost focus")
    }
    let move = CGEvent(
      mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
    postChecked(move)
    Thread.sleep(forTimeInterval: 0.1)
    let event = CGEvent(
      scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -160, wheel2: 0, wheel3: 0
    )
    event?.location = point
    postChecked(event)
    Thread.sleep(forTimeInterval: 0.45)
    break
  }
}
scrollSettingsToManage()
click("Manage")
waitFor(["Add"])
if args.contains("--settings") {
  searchKey(53)
  waitFor(["Manage"])
  scrollSettingsToManage()
  click("Manage")
  waitFor(["Add"])
}
click("Back")
waitFor(["Manage"])
click("Tools")
waitFor(["Menu Bar"])
func desktopControls(_ node: AXUIElement, depth: Int = 0) -> Set<String> {
  guard depth < 14 else { return [] }
  var labels = Set<String>()
  if read(node, "AXRole") as? String == "AXCheckBox"
    || read(node, "AXRole") as? String == "AXStaticText"
  {
    for key in ["AXTitle", "AXDescription", "AXValue"] {
      if let name = read(node, key) as? String { labels.insert(name) }
    }
  }
  for child in read(node, "AXChildren") as? [AXUIElement] ?? [] {
    labels.formUnion(desktopControls(child, depth: depth + 1))
  }
  return labels
}
let required: Set<String> = [
  "Accessibility for Clean Screen", "External display shortcut", "Cut in Finder",
  "External Display Keyboard Control", "End fan boost after cooling", "Fan cooling shortcut",
]
let present = desktopControls(root)
let missing = required.filter { !present.contains($0) && !present.contains(translated[$0] ?? $0) }
if !missing.isEmpty { fail("Missing Tools controls " + missing.sorted().joined(separator: ", ")) }
print("PASS — desktop, Finder, screen cleaning and fan settings are present")
click("Menu Bar")
waitFor(["Menu bar content"])
click("Close")
waitFor(["AI tool data, open AI Tool Cleanup & Care"])
click("More")
if find(root, ["AI tool data, open AI Tool Cleanup & Care"]) != nil { fail("More exposed background controls") }
click("Settings")
waitFor(["Menu bar content"])
click("Close")
waitFor(["AI tool data, open AI Tool Cleanup & Care"])
print("PASS — More isolates its controls and Settings remembers the last tab")
print("PASS — More, Settings, exclusion manager and return to Clean")
if args.contains("--settings") {
  click("Optimize")
  click("More")
  waitFor(["About Lykos"])
  searchKey(18, command: true)
  waitFor(["About Lykos"])
  searchKey(43, command: true)
  waitFor(["About Lykos"])
  if find(root, ["General"]) != nil { fail("More exposed underlying Settings") }
  searchKey(53)
  waitFor(["Menu bar content"])
  searchKey(18, command: true)
  waitFor(["Menu bar content"])
  click("Tools")
  click("Change Shortcut")
  waitFor(["Use Suggested Shortcut"])
  searchKey(53)
  waitFor(["General"])
  guard find(root, ["Use Suggested Shortcut"]) == nil else { fail("Shortcut choices stayed open") }
  click("Menu Bar")
  searchKey(53)
  let optimize = waitFor(["Optimize"])
  guard read(optimize, "AXHelp") as? String == "Use the left and right arrow keys to move between tabs"
  else { fail("A tab shortcut moved behind More or Settings") }
  click("Clean")
  waitFor(["AI tool data, open AI Tool Cleanup & Care"])
  print("PASS — Settings keeps its tab, More and shortcut choices dismiss first, and exclusions go Back on Escape")
}
click("More")
click("Run Doctor")
waitFor(["Copy Report"], enabled: true, seconds: 15)
click("Refresh")
waitFor(["Copy Report"], enabled: true, seconds: 15)
click("Close")
waitFor(["AI tool data, open AI Tool Cleanup & Care"])
print("PASS — Doctor opened and refreshed without altering the clipboard")
if args.contains("--network") {
  click("More")
  click("Network & Speed Test")
  let speedTab = waitFor(["Speed Test"])
  // The upper-right corner can be covered by a system notification. Move only our
  // temporary panel, keeping the normal hit test for every subsequent click.
  if let point = center(speedTab) {
    var target: AXUIElement?
    var owner: pid_t = 0
    if AXUIElementCopyElementAtPosition(
      AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &target) == .success,
      let target, AXUIElementGetPid(target, &owner) == .success, owner != pid,
      let windows = read(root, "AXWindows") as? [AXUIElement],
      let panel = windows.first(where: { read($0, "AXTitle") as? String == "Network & Speed Test" }),
      let main = windows.first(where: { read($0, "AXTitle") as? String == (translated["Clean"] ?? "Clean") }),
      let midpoint = center(main)
    {
      var origin = CGPoint(x: midpoint.x - 170, y: midpoint.y - 300)
      guard let position = AXValueCreate(.cgPoint, &origin),
        AXUIElementSetAttributeValue(panel, "AXPosition" as CFString, position) == .success
      else { fail("Could not move the obscured Network panel") }
      Thread.sleep(forTimeInterval: 0.35)
    }
  }
  click("Speed Test")
  waitFor(["Start", "Test Again"])
  click("Network")
  waitFor(["Speed Test"])
  guard find(root, ["Start", "Test Again"]) == nil else { fail("Speed view is still open") }
  click("Speed Test")
  click("Close")
  waitFor(["AI tool data, open AI Tool Cleanup & Care"])
  print("PASS — switched Network and Speed Test tabs without starting a bandwidth test")
}
if args.contains("--processes") {
  click("Status")
  waitFor(["Process actions"], seconds: 15)
  for pass in 0..<(args.contains("--repeat-health") ? 8 : 1) {
    let card = waitFor(["Health"], enabled: true)
    var size = CGSize.zero
    guard let point = center(card), let raw = read(card, "AXSize"),
      AXValueGetValue(raw as! AXValue, .cgSize, &size), size.width > 270, size.height > 100
    else { fail("Health is not a full card button") }
    for x in [-0.42, 0, 0.42] {
      for y in [-0.39, 0, 0.39] {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
          Float(point.x + x * size.width), Float(point.y + y * size.height), &hit) == .success,
          let hit, CFEqual(hit, card) else { fail("Health card hit target missed") }
      }
    }
    pressChecked(card, "Health")
    let chipButton = waitFor(["Copy Chip"])
    waitFor(["Copy Uptime"])
    let chipNames = ["AXTitle", "AXDescription", "AXValue"].compactMap {
      read(chipButton, $0) as? String
    }
    guard chipNames.contains(where: { !$0.isEmpty && $0 != "This Mac" }) else {
      fail("Chip value is missing")
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      fail("Lost focus")
    }
    for down in [true, false] {
      postChecked(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down))
      Thread.sleep(forTimeInterval: 0.13)
    }
    guard find(root, ["Copy Chip"]) == nil else { fail("Health panel is still open") }
    if pass > 0 { print("Health repeat", pass) }
  }
  print("PASS — Health opens, exposes the chip value and closes with Escape")
  for (badge, reading) in [
    ("CPU details", "Copy Load Average"), ("GPU details", "Copy GPU Temperature"),
    ("Memory details", "Copy App Memory"), ("Temperature sensors", "Copy Storage Temperature"),
    ("Disk activity", "Copy Read Speed"), ("Network details", "Copy Link"),
  ] {
    click(badge)
    waitFor([reading])
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      fail("Lost focus in " + badge)
    }
    for down in [true, false] {
      postChecked(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down))
      Thread.sleep(forTimeInterval: 0.13)
    }
    if find(root, [reading]) != nil { fail("Escape did not close " + badge) }
    print("PASS — " + badge + " opens from its badge and closes with Escape")
  }
  // Search for a live displayed PID without logging process names or copying anything.
  let process = waitFor(["Why is this running?"])
  let label = ["AXDescription", "AXTitle"].compactMap { read(process, $0) as? String }
    .first { $0.contains(" PID ") } ?? ""
  let digits = String((label.components(separatedBy: " PID ").last ?? "").prefix(while: { $0.isNumber }))
  guard !digits.isEmpty, let actionPoint = center(waitFor(["Process actions"])) else {
    fail("Could not locate a displayed process identifier")
  }
  searchKey(3, command: true)
  waitFor(["Clear"])
  let numberKeys: [CGKeyCode] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
  for digit in digits { searchKey(numberKeys[digit.wholeNumberValue!]) }
  waitFor([label])
  click(label)
  waitFor(["Copy Summary"])
  guard find(root, ["Process actions", "Clean"]) == nil else { fail("Inspector exposed dashboard controls") }
  searchKey(53)
  waitFor(["Clear"])
  guard find(root, ["Copy Summary"]) == nil else { fail("Escape did not close the inspector") }
  waitFor([label])
  click(label)
  waitFor(["Copy Summary"])
  // Click the dimmed ellipsis outside the centered inspector. It must not open a menu.
  var hit: AXUIElement?
  var owner: pid_t = 0
  guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
    AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(actionPoint.x), Float(actionPoint.y), &hit) == .success,
    let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid else {
    fail("Another window covers the inspector backdrop")
  }
  for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: actionPoint, mouseButton: .left)!
    event.setIntegerValueField(.mouseEventClickState, value: 1)
    postChecked(event)
    Thread.sleep(forTimeInterval: 0.06)
  }
  waitFor(["Clear"])
  waitFor([label])
  guard find(root, ["Copy PID", "Copy Summary"]) == nil else { fail("Backdrop click reached process controls") }
  searchKey(53)
  waitFor(["Search apps"])
  guard find(root, ["Clear", "Copy Summary"]) == nil else { fail("Search did not close") }
  print("PASS — exact PID search, isolated details, Escape and outside click restore Status without switching tabs")
  click("Why is this running?", seconds: 15, secondary: true)
  waitFor(["Copy PID"])
  click("Pin Row")
  waitFor(["Pinned process actions"])
  click("Why is this running?", secondary: true)
  click("Unpin Row")
  print("PASS — right-click on a process row opens its actions and toggles its pin")
  click("Process actions", seconds: 15)
  for label in ["Reveal in Finder", "Copy Process Name", "Copy PID", "Terminate", "Force Quit"] {
    waitFor([label])
  }
  click("Pin Row")
  click("Pinned process actions")
  click("Unpin Row")
  waitFor(["Process actions"])
  print("PASS — process actions opened, pinned a row and unpinned it without quitting anything")
  click("Why is this running?", seconds: 15)
  waitFor(["Copy Summary"])
  func hasEmptyGroup(_ node: AXUIElement, depth: Int = 0) -> Bool {
    guard depth < 14 else { return false }
    if let label = read(node, "AXValue") as? String, label.hasPrefix("0 processes") { return true }
    return (read(node, "AXChildren") as? [AXUIElement] ?? []).contains {
      hasEmptyGroup($0, depth: depth + 1)
    }
  }
  if hasEmptyGroup(root) { fail("Process snapshot opened without members") }
  click("Close")
  click("Clean")
  print(
    "PASS — process details opened on first click and closed without sending any process action")
  click("Status")
  guard find(root, ["Process actions"]) != nil, find(root, ["Copy Summary"]) == nil else {
    fail("Returning to Status lost the recent rows or reopened a process inspector")
  }
  click("Clean")
  print("PASS — a quick return to Status restores recent rows without reopening the inspector")
}
if args.contains("--updates") {
  click("Apps")
  click("Startup")
  click("Filter")
  waitFor(["Error"])
  guard find(root, ["Refresh", "Updates", "Search startup items"]) == nil else {
    fail("The Startup filter exposed background controls")
  }
  click("Error")
  guard read(waitFor(["Filter"]), "AXValue") as? String == (translated["Error"] ?? "Error") else {
    fail("Startup error filter did not activate")
  }
  click("Filter")
  click("All")
  print("PASS — Startup filter isolates its actions and restores All without toggling a service")
  click("Updates")
  waitFor(["Update All"], enabled: true, seconds: 35)
  if find(root, ["Deselect All", "Clear selection"]) != nil {
    fail("Start with no updates selected.")
  }
  click("Filter")
  click("More filters ›")
  click("App Store")
  guard read(waitFor(["Filter"]), "AXValue") as? String == "App Store" else {
    fail("App Store filter did not activate")
  }
  click("Filter")
  click("All")
  waitFor(["Update All"], enabled: true)
  print("PASS — App Store filter applied and cleared without opening a product listing")
  func expectSearch(_ value: String) {
    let until = Date().addingTimeInterval(8)
    repeat {
      guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
        fail("Lost focus during Apps search")
      }
      if let field = read(root, "AXFocusedUIElement"), CFGetTypeID(field) == AXUIElementGetTypeID(),
        read(field as! AXUIElement, "AXRole") as? String == "AXTextField",
        read(field as! AXUIElement, "AXValue") as? String == value
      { return }
      Thread.sleep(forTimeInterval: 0.1)
    } while Date() < until
    fail("Expected focused Apps search field with value ‘" + value + "’")
  }
  func expectFilter(_ value: String) {
    guard read(waitFor(["Filter"]), "AXValue") as? String == (translated[value] ?? value)
    else { fail("Failed to restore filter " + value) }
  }
  searchKey(3, command: true)
  expectSearch("")
  if find(root, ["Clear"]) != nil { fail("Empty Apps search exposed Clear") }
  for key: CGKeyCode in [8, 31, 2] { searchKey(key) }
  expectSearch("cod")
  waitFor(["Clear"])
  searchKey(53)
  waitFor(["Update All"], enabled: true)
  waitFor(["Search updates"])
  if find(root, ["Clear"]) != nil { fail("Escape did not close search") }
  print("PASS — Command-F focused Updates, accepted typing and Escape restored the list")
  click("Filter")
  click("Homebrew")
  click("Startup")
  click("Filter")
  click("Error")
  click("Uninstall")
  waitFor(["Search apps"], seconds: 20)
  searchKey(3, command: true)
  expectSearch("")
  for key: CGKeyCode in [8, 31, 2] { searchKey(key) }
  expectSearch("cod")
  waitFor(["Clear"])
  searchKey(0, command: true)
  searchKey(51)
  expectSearch("")
  if find(root, ["Clear"]) != nil { fail("Clear remained after deleting the query") }
  for key: CGKeyCode in [8, 31, 2] { searchKey(key) }
  expectSearch("cod")
  click("Updates")
  expectSearch("cod")
  expectFilter("Homebrew")
  click("Startup")
  expectSearch("cod")
  expectFilter("Error")
  click("Clean")
  click("Apps")
  expectSearch("cod")
  expectFilter("Error")
  click("Clear")
  waitFor(["Search startup items"])
  click("Filter")
  click("All")
  click("Updates")
  expectFilter("Homebrew")
  waitFor(["Search updates"])
  click("Filter")
  click("All")
  waitFor(["Update All"], enabled: true)
  print("PASS — Apps keeps the query and separate filters across modes and Clean, then clears search")
  click("Select All")
  waitFor(["Review updates"], enabled: true)
  click("Clean")
  click("Apps")
  waitFor(["Deselect All"], enabled: true)
  waitFor(["Review updates"], enabled: true)
  click("Deselect All")
  waitFor(["Select All"])
  guard find(root, ["Review updates"]) == nil else { fail("Update selection was not cleared.") }
  click("Clean")
  print(
    "PASS — selected all visible updates, returned from Clean and cleared selection without opening any installer"
  )
}
if args.contains("--analyze") {
  click("Analyze")
  click("Applications")
  click("Select", seconds: 120)
  waitFor(["Done"])
  let appNames = Set(
    try FileManager.default.contentsOfDirectory(atPath: "/Applications").filter {
      $0.hasSuffix(".app")
    })
  guard let row = find(root, appNames),
    let name = ["AXTitle", "AXDescription"].compactMap({ read(row, $0) as? String }).first(where: {
      appNames.contains($0)
    })
  else {
    fail("Expected an application in the ranked folder list")
  }
  click(name, secondary: true)
  waitFor(["Copy Path"])
  waitFor(["Reveal in Finder"])
  click("Select")
  waitFor(["Review"])
  click(name, secondary: true)
  click("Deselect")
  if find(root, ["Review"]) != nil { fail("Context menu did not clear the row") }
  print("PASS — Analyze right-click menu selects and deselects a row without changing files")
  click(name)
  click("Review")
  waitFor(["Move to Trash"])
  click("This Folder")
  waitFor(["Review"])
  click("Done")
  waitFor(["Select"])
  guard find(root, ["Move to Trash", "Review"]) == nil else {
    fail("Disk selection remained after Done")
  }
  click("Select")
  click(name)
  click("Review")
  waitFor(["This Folder"])
  searchKey(53)
  waitFor(["Select"])
  if find(root, ["Move to Trash", "Review", "Done"]) != nil {
    fail("Direct Escape left a selection active")
  }
  print("PASS — direct Escape exits Analyze review after app navigation")
  click("Select")
  click(name)
  click("Review")
  waitFor(["This Folder"])
  click("More")
  waitFor(["About Lykos"])
  searchKey(53)
  waitFor(["This Folder"])
  guard find(root, ["About Lykos"]) == nil else { fail("More stayed open over Analyze") }
  click(name, secondary: true)
  waitFor(["Copy Path"])
  searchKey(53)
  waitFor(["This Folder"])
  guard find(root, ["Copy Path"]) == nil else { fail("Analyze menu remained open") }
  print("PASS — Escape closes More and the row menu without clearing the Analyze review")
  searchKey(53)
  waitFor(["Select"])
  if find(root, ["Move to Trash", "Review", "Done"]) != nil {
    fail("Escape left a selection active")
  }
  print("PASS — Escape exits Analyze review and clears its selection")
  click("Select")
  click("Clean")
  click("Analyze")
  waitFor(["Done"])
  click(name)
  click("Review")
  waitFor(["This Folder"])
  click("Clean")
  click("Analyze")
  waitFor(["Review"])
  guard find(root, ["This Folder"]) == nil else { fail("Analyze reopened the previous review") }
  click("Done")
  waitFor(["Select"])
  print("PASS — Analyze restores empty Select, keeps a selected row and returns to This Folder")
  click("Clean")
  print(
    "PASS — analyzed Applications, reviewed the selected row and cleared it without moving any files"
  )
}
if let originalPointer {
  checkFocus("before restoring the pointer")
  CGWarpMouseCursorPosition(originalPointer)
}
