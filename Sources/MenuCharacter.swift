import SwiftUI

// Keep the stored character IDs stable across the brand change.
enum MenuCharacter {
  static func resting(idleSeconds: TimeInterval) -> Bool { idleSeconds >= 300 }
  // The installed runner showed six repeating poses. Use the measured
  // low, intermediate and saturated rates without changing user preferences.
  static func frames(_ name: String) -> Int {
    switch name {
    case "Mole": return 6
    case "Cat", "Rabbit", "Frog": return 5
    case "Beagle": return 9
    default: return 8
    }
  }
  static func rate(_ name: String, cpu: Double?) -> Double {
    guard name == "Mole" else { return 8 }
    guard let cpu, (0...100).contains(cpu) else { return 16 }
    return cpu < 25 ? 16 : (cpu < 38 ? 20 : 22.5)
  }
  static let wolf = "Rabbit"
  static let wolfMask = "Mole"
  static let names = [
    "Mole", "Cat", "Beagle", "Poodle", "Dinosaur", "Dragon", "Horse", "Rabbit", "Frog", "Chicken",
    "Rubber Duck", "Otter", "Dolphin", "Turtle", "Fish", "Pixel", "Flex", "Lifter", "Fan",
  ]
  // Keep legacy IDs readable without offering two identical marks.
  static let choices = names.filter { $0 != wolf }
  static func selection(_ value: String) -> String {
    let id = canonical(value)
    return id == wolf ? wolfMask : id
  }
  static func displayName(_ value: String) -> String {
    [wolf: "Wolf", wolfMask: "Wolf Mask", "Cat": "RunCat", "Fish": "Fishman", "Lifter": "Lift Bro"][value] ?? value
  }
  static func canonical(_ name: String) -> String {
    if names.contains(name) { return name }
    return ["Hare": "Rabbit", "Bird": "Chicken", "Dog": "Beagle", "Tortoise": "Turtle"][name]
      ?? "Mole"
  }
  static func rows(_ name: String) -> [UInt16] {
    switch canonical(name) {
    case wolf, wolfMask:
      [0x1008, 0x1818, 0x3ffc, 0x2ff4, 0x7ffe, 0xe7e7, 0x73ce, 0x3ffc, 0x7ffe, 0x0ff0,
       0x0660, 0x03c0, 0x0180]
    case "Cat": [0, 0x2201, 0x3601, 0x3e02, 0x2ffc, 0x7ffc, 0x3ffc, 0x1ffc, 0x0c1c]
    case "Beagle": [0, 0x1c00, 0x3e00, 0x3601, 0xff02, 0xfffc, 0x1ffc, 0x0ffc, 0x0c18]
    case "Poodle": [0x1c00, 0x3e00, 0x3e03, 0x3603, 0xfe02, 0x1e1c, 0x1ffc, 0x1e1c, 0x0c18]
    case "Dinosaur":
      [0x1e00, 0x3f00, 0x3700, 0x3f00, 0x0700, 0x0f81, 0x1fc3, 0x07fe, 0x03fc, 0x03f0]
    case "Dragon": [0x0208, 0x0618, 0x0f38, 0x1ff8, 0x37f0, 0x7ff1, 0x0ff3, 0x0ffe, 0x07fc, 0x0610]
    case "Horse": [0x0a00, 0x0f00, 0x1f00, 0x3700, 0x6706, 0x4fff, 0x0ffd, 0x0ff8, 0x0c18]
    case "Frog": [0, 0, 0, 0x1800, 0x37e0, 0x3ff0, 0x7ff8, 0x1f3c, 0x0ffc, 0x1e78]
    case "Chicken":
      [0x0a00, 0x1f00, 0x1e00, 0x1601, 0x3f07, 0x0fff, 0x0ffe, 0x0ffc, 0x07f8, 0x03e0]
    case "Rubber Duck": [0, 0x0e00, 0x1f00, 0x1700, 0x7f00, 0x0f02, 0x1ffe, 0x1ffe, 0x0ffc, 0x07f8]
    case "Otter": [0, 0, 0x0c00, 0x3e00, 0x36f0, 0x7ff8, 0x1ffe, 0x0fff, 0x0c39]
    case "Dolphin": [0, 0x0180, 0x03c0, 0x0ff0, 0x3ff8, 0x37fc, 0xff1c, 0x030e, 0x0207, 0x000d]
    case "Turtle": [0, 0, 0x01c0, 0x07f0, 0x0ff8, 0x6ffc, 0x5ffc, 0x7ffe, 0x1ffc, 0x0c18]
    case "Fish": [0, 0, 0x0180, 0x07e1, 0x1ff3, 0x37ff, 0x7fff, 0x3ff3, 0x0fe1, 0x0300]
    case "Pixel": [0x0810, 0x0420, 0x0ff0, 0x1ff8, 0x366c, 0x3ffc, 0x2ff4, 0x2814, 0x0660]
    default: []
    }
  }
}

// Integrate the previous speed up to each change. Multiplying the entire
// wall-clock timestamp by the new speed can skip or reverse several poses.
struct MenuMotion {
  private var anchor: Date
  private var position = 0.0
  private(set) var rate: Double

  init(rate: Double, at date: Date = Date()) {
    self.rate = rate
    anchor = date
  }

  func frames(at date: Date) -> Double {
    position + max(0, date.timeIntervalSince(anchor)) * rate
  }

  mutating func change(to speed: Double, at date: Date) {
    position = frames(at: date)
    anchor = date
    rate = speed
  }
}

struct MenuIcon: View {
  var preview: String? = nil
  var body: some View {
    MenuAnimation(preview: preview) { pose in pose }
  }
}

// Keep time and user preferences outside ImageRenderer. Both Settings and
// the native status item draw the same immutable pose.
struct MenuPose: View, Equatable {
  let name: String
  let tick: Int
  let flip: Bool
  let statusItem: Bool
  var body: some View {
    let name = MenuCharacter.selection(self.name)
    let count = MenuCharacter.frames(name)
    Group {
      let phase = Double(tick) * 2 * .pi / Double(count)
      if name == MenuCharacter.wolfMask {
        WolfMark(ink: statusItem ? .black : nil)
          .padding(statusItem ? 1 : 0.75).offset(y: 0.75 * sin(phase))
      } else if name == "Fan" {
        Image(systemName: "fanblades.fill").resizable().scaledToFit().rotationEffect(
          .degrees(Double(tick) * 15))
      } else if name == "Lifter" || name == "Flex" {
        Image(
          systemName: name == "Lifter" ? "dumbbell.fill" : "figure.strengthtraining.traditional"
        )
        .resizable().scaledToFit().padding(1).offset(y: 1.5 * sin(phase))
      } else {
        Canvas { context, size in
          let unit = min(size.width / 16, size.height / 14)
          let rows = MenuCharacter.rows(name)
          let aquatic = ["Dolphin", "Fish", "Rubber Duck"].contains(name)
          let hop = name == "Frog"
          let rise: CGFloat = aquatic || hop ? sin(phase) * 1.5 : sin(phase * 2) * 0.65
          context.translateBy(x: 0, y: (size.height - unit * 12) / 2 - rise * unit)
          context.scaleBy(x: unit, y: unit)
          var pixels = Path()
          for (y, bits) in rows.enumerated() {
            for x in 0..<16 where bits & (UInt16(0x8000) >> x) != 0 {
              pixels.addRect(CGRect(x: x, y: y, width: 1, height: 1))
            }
          }
          context.fill(pixels, with: .foreground, style: FillStyle(antialiased: false))
          if !aquatic {
            for side in [-1.0, 1.0] {
              let x = 8 + side * 3
              let swing = sin(phase) * 2 * (hop ? 1 : side)
              var foot = Path()
              foot.move(to: CGPoint(x: x, y: Double(rows.count - 2)))
              foot.addLine(to: CGPoint(x: x + swing, y: 11 - max(0, side * sin(phase))))
              foot.addLine(to: CGPoint(x: x + swing - 1.4, y: 11 - max(0, side * sin(phase))))
              context.stroke(foot, with: .foreground, lineWidth: 1.6)
            }
          }
        }
      }
    }.scaleEffect(x: flip ? -1 : 1, y: 1).accessibilityLabel(MenuCharacter.displayName(name))
  }
}

struct MenuAnimation<Content: View>: View {
  @SessionSetting("animatedIcon") private var animated = false
  @Environment(\.accessibilityReduceMotion) private var reduced
  @SessionSetting("menuAnimal") var animal = MenuCharacter.wolfMask
  @SessionSetting("flipIcon") var flip = false
  var preview: String? = nil
  var statusItem = false
  var cpu: Double? = nil
  var enabled = true
  let content: (MenuPose) -> Content
  @State private var resting = false
  @State private var motion = MenuMotion(rate: 0)
  var body: some View {
    let name = MenuCharacter.selection(preview ?? animal)
    let play = enabled && preview == nil && animated && !reduced
    let rate = MenuCharacter.rate(name, cpu: cpu)
    let count = MenuCharacter.frames(name)
    TimelineView(.animation(minimumInterval: 1 / rate, paused: !play || resting)) { clock in
      let tick = play && !resting ? Int(motion.frames(at: clock.date)) % count : 0
      content(MenuPose(name: name, tick: tick, flip: flip, statusItem: statusItem))
    }
      .onChange(of: play && !resting ? rate : 0, initial: true) { _, speed in
        motion.change(to: speed, at: Date())
      }
      .task(id: play && statusItem) {
        guard play && statusItem else { resting = false; return }
        while !Task.isCancelled {
          let idle = [CGEventType.keyDown, .keyUp, .flagsChanged, .mouseMoved, .scrollWheel,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
            .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged].map {
              CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
            }.min() ?? 0
          resting = MenuCharacter.resting(idleSeconds: idle)
          do { try await Task.sleep(for: .seconds(resting ? 1 : 5)) } catch { return }
        }
      }
  }
}
