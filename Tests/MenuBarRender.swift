import SwiftUI

// Standalone, offscreen. Run via ./release-check.sh.
@main struct MenuBarRender {
  @MainActor static func main() {
    _ = NSApplication.shared
    let prefs = UserDefaults(suiteName: "MenuRender-" + UUID().uuidString)!
    let iconLayout = MetricLayout(mode: "Icon", preferences: prefs)
    precondition(MenuCharacter.displayName(MenuCharacter.canonical("Hare")) == "Wolf")
    precondition(MenuCharacter.displayName("Mole") == "Wolf Mask")
    precondition(MenuCharacter.choices.count == 18 && !MenuCharacter.choices.contains("Rabbit"))
    for old in ["Hare", "Rabbit", "Mole"] {
      precondition(MenuCharacter.selection(old) == MenuCharacter.wolfMask)
    }
    for scale in [1, 2] {
      func mask(_ name: String?) -> [Bool] {
        let pose = name.map { MenuPose(name: $0, tick: 0, flip: false, statusItem: true) }
        let image = MenuStrip(layout: iconLayout, values: [:], incoming: "", outgoing: "", pose: pose)
          .template(scale: CGFloat(scale))!
        precondition(image.isTemplate)
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        let width = 22 * scale
        precondition(bitmap.pixelsWide == width && bitmap.pixelsHigh == width)
        var pixels = [Bool]()
        for y in 0..<width {
          for x in 0..<width {
            pixels.append(bitmap.colorAt(x: x, y: y)!.alphaComponent > 0.5)
          }
        }
        precondition(!pixels[0] && pixels[(width / 2) * width + width / 2])
        return pixels
      }
      let wolf = mask(nil)
      precondition(mask("Rabbit") == wolf && mask("Hare") == wolf && mask("Mole") == wolf)
      for scheme in [ColorScheme.light, .dark] {
        let mark = WolfMark().frame(width: 24, height: 24).foregroundStyle(.primary)
          .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: mark)
        renderer.scale = CGFloat(scale)
        let rep = NSBitmapImageRep(cgImage: renderer.cgImage!)
        let center = rep.colorAt(x: 12 * scale, y: 12 * scale)!.usingColorSpace(.sRGB)!
        precondition(center.alphaComponent > 0.9 && (center.redComponent > 0.5) == (scheme == .dark))
        precondition(rep.colorAt(x: 0, y: 0)!.alphaComponent == 0)
        // The two forehead cutouts distinguish Wolf Mask from the legacy silhouette.
        if scale == 2 {
          for x in [20, 27] { precondition(rep.colorAt(x: x, y: 17)!.alphaComponent < 0.5) }
        }
        for x in [7, 16] {
          precondition(rep.colorAt(x: x * scale, y: 12 * scale)!.alphaComponent < 0.5)
        }
      }
    }
    print("PASS — wolf template, legacy selections, contrast and eye cutouts at 1x and 2x")
    var layout = MetricLayout(mode: "Icon and data", preferences: prefs)
    precondition(layout.width == 102)
    for mode in LiveMenuLabel.modes {
      let sample = MetricLayout(mode: mode, preferences: prefs)
      for scale in [1.0, 2.0] {
        let strip = MenuStrip(layout: sample, values: ["CPU usage": "21%", "Memory usage": "77%"],
          incoming: "1K", outgoing: "2K",
          pose: MenuPose(name: "Rabbit", tick: 2, flip: true, statusItem: true))
        let icon = strip.template(scale: scale)!
        precondition(icon.isTemplate && icon.size.height == 22)
        precondition(icon.size.width == (mode == "Icon" ? 22 : sample.width))
        let rep = NSBitmapImageRep(data: icon.tiffRepresentation!)!
        precondition((0..<rep.pixelsWide).contains { x in
          (0..<rep.pixelsHigh).contains { y in rep.colorAt(x: x, y: y)!.alphaComponent > 0.4 }
        })
      }
    }
    print("PASS — native menu masks contain visible ink in all modes at both display scales")
    check(layout, extra: 0)
    layout.reserve(["CPU usage": "100%"])
    precondition(layout.width == 109)
    layout.reserve(["CPU usage": "1%"])
    precondition(layout.width == 109)
    check(layout, extra: 7)
    precondition(MetricLayout(mode: "Icon and data", preferences: prefs).width == 102)
    precondition(!MenuCharacter.resting(idleSeconds: 299.9))
    precondition(MenuCharacter.resting(idleSeconds: 300))
    precondition(MenuCharacter.frames("Mole") == 6 && MenuCharacter.frames("Rabbit") == 5)
    precondition(MenuCharacter.frames("Beagle") == 9)
    precondition(MenuCharacter.rate("Mole", cpu: 20) == 16)
    precondition(MenuCharacter.rate("Mole", cpu: 32) == 20)
    precondition(MenuCharacter.rate("Mole", cpu: 82) == 22.5)
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var motion = MenuMotion(rate: 16, at: start)
    let transition = start.addingTimeInterval(1.125)
    motion.change(to: 22.5, at: transition)
    precondition(motion.frames(at: transition) == 18)
    motion.change(to: 0, at: transition.addingTimeInterval(1))
    precondition(motion.frames(at: transition.addingTimeInterval(301)) == 40.5)
    motion.change(to: 20, at: transition.addingTimeInterval(301))
    precondition(motion.frames(at: transition.addingTimeInterval(301.25)) == 45.5)
    for side in [12.0, 24.0] {
      let box = CGRect(x: 0, y: 0, width: side, height: side)
      let icon = ScreenWiper().path(in: box)
      precondition(!icon.isEmpty && box.contains(icon.boundingRect))
    }
    for name in ["Mouse", "Remote", "Keyboard", "Trackpad", "AirPods", "Headphones", "Other"] {
      precondition(NSImage(systemSymbolName: MonitorText.accessoryIcon(name), accessibilityDescription: nil) != nil)
    }
    let old = DiskTraffic(read: 1, written: 1)
    precondition(MonitorText.diskActivity(from: old, to: old, elapsed: 1) == nil)
    let next = DiskTraffic(read: 6_000_001, written: 10_000_001)
    let activity = MonitorText.diskActivity(from: old, to: next, elapsed: 1)!
    precondition(activity.visible == localized("Write {value}", StatusReading.rate(10_000_000)))
    precondition(activity.spoken.contains(localized("Read {value}", StatusReading.rate(6_000_000))))
    precondition(MonitorText.diskActivity(from: next, to: old, elapsed: 1) == nil)
    let spoken = MenuStrip.networkDescription(incoming: "2K", outgoing: "3.5M")
    precondition(spoken == localized("Download {value}", "2 KB/s") + ", " + localized("Upload {value}", "3.5 MB/s"))
    precondition(LiveMenuLabel.rate(10000, 0, elapsed: 100) == "—")
    let names = ["GPU usage", "CPU usage", "Power draw", "Memory usage"]
    for stack in [false, true] {
      for mask in 0..<16 {
        var domain: [String: Any] = ["stackMetrics": stack]
        for i in names.indices { domain["metric\(i)"] = mask & (1 << i) == 0 ? "Hidden" : names[i] }
        prefs.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        let ordered = MetricLayout(mode: "Live data", preferences: prefs)
        let expected = names.indices.filter { mask & (1 << $0) != 0 }.map { names[$0] }
        precondition(ordered.groups.flatMap { ordered.slots[$0] } == expected)
        precondition(ordered.groups.count == (stack ? (expected.count + 1) / 2 : expected.count))
        precondition(ordered.icon == expected.isEmpty)
      }
    }
    prefs.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
    let suite = "LykosMenuDefaults-" + UUID().uuidString
    let fresh = UserDefaults(suiteName: suite)!
    defer { fresh.removePersistentDomain(forName: suite) }
    fresh.register(defaults: MetricLayout.launchDefaults)
    let mode = fresh.string(forKey: "menuContent")!
    let dashboard = MetricLayout(mode: mode, preferences: fresh)
    precondition(dashboard.slots == ["CPU usage", "Memory usage", "GPU usage", "Disk space used"])
    precondition(dashboard.icon && dashboard.network)
    precondition(MenuStrip.rateText("12K") == "12 KB/s" && MenuStrip.rateText("20M") == "20 MB/s")
    precondition(MenuStrip.rateText("—") == "—")
    for scale: CGFloat in [1, 2] {
      let strip = MenuStrip(layout: dashboard,
        values: ["CPU usage": "21%", "Memory usage": "77%", "GPU usage": "32%", "Disk space used": "85%"],
        incoming: "20K", outgoing: "999.9M")
      let combined = strip.frame(width: dashboard.width, height: 22)
        .overlay(alignment: .trailing) { MenuNetworkDots() }
      let renderer = ImageRenderer(content: combined)
      renderer.scale = scale
      let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
      let x = Int((dashboard.width - 53) * scale)
      let up = bitmap.colorAt(x: x, y: Int(6 * scale))!.usingColorSpace(.sRGB)!
      let down = bitmap.colorAt(x: x, y: Int(16 * scale))!.usingColorSpace(.sRGB)!
      precondition(up.redComponent > 0.9 && down.blueComponent > 0.9)
      precondition(up.blueComponent < 0.5 && down.redComponent < 0.5)
      for start in [96, 129, 166] {
        for y in [1, 11] {
          precondition((start..<(start + 26)).contains { col in
            (y..<(y + 10)).contains { row in
              bitmap.colorAt(x: col * Int(scale), y: row * Int(scale))!.alphaComponent > 0.35
            }
          })
        }
      }
    }
    fresh.set(false, forKey: "metricNetwork")
    fresh.set("Hidden", forKey: "metric2")
    let custom = MetricLayout(mode: mode, preferences: fresh)
    precondition(!custom.network && !custom.slots.contains("GPU usage"))
    print("PASS — default GPU, SSD, upload and download, colored markers and overrides")
    print("PASS — slot order, idle animation, device symbols, disk activity and spoken transfer rates")
    print("PASS — two status rows, retained peak width and stable neighbors in both appearances")
  }

  @MainActor static func check(_ layout: MetricLayout, extra: Int) {
    for scale in [1, 2] {
      for dark in [true, false] {
        var stable: [Int]?
        for cpu in ["—", "1%", "21%", "100%"] {
          let strip = MenuStrip(
            layout: layout, values: ["CPU usage": cpu, "Memory usage": "80%"],
            incoming: "—", outgoing: "—"
          ).frame(width: layout.width + 2, height: 24)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.displayScale, CGFloat(scale))
          let renderer = ImageRenderer(content: strip)
          renderer.scale = CGFloat(scale)
          let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
          precondition(image.pixelsWide == (104 + extra) * scale && image.pixelsHigh == 24 * scale)
          func ink(_ x: Range<Int>, _ y: Range<Int>) -> [Int] {
            var points = [Int]()
            for row in (y.lowerBound * scale)..<(y.upperBound * scale) {
              for col in (x.lowerBound * scale)..<(x.upperBound * scale)
              where image.colorAt(x: col, y: row)!.alphaComponent > 0.4 {
                points.append(row * image.pixelsWide + col)
              }
            }
            return points
          }
          let titles = ink(35..<101, 1..<10)
          let memory = ink((69 + extra)..<(101 + extra), 11..<22)
          precondition(!ink(37..<59, 2..<10).isEmpty && !ink((70 + extra)..<(93 + extra), 2..<10).isEmpty)
          precondition(!ink(37..<68, 11..<22).isEmpty && !memory.isEmpty)
          precondition(ink(35..<101, 10..<11).isEmpty)
          if scale == 2 && cpu == "21%" {
            // Allow one pixel for rasterization across macOS versions.
            let width = image.pixelsWide
            let columns = titles.map { $0 % width }
            let rows = titles.map { $0 / width }
            let values = ink(35..<101, 11..<22).map { $0 / width }
            precondition(abs(columns.min()! - 78) <= 1)
            let memoryStart = extra == 0 ? 144 : 157
            precondition(abs(columns.filter { $0 > 130 }.min()! - memoryStart) <= 1)
            precondition(abs(rows.min()! - 6) <= 1 && abs(rows.max()! - 17) <= 1)
            precondition(abs(values.min()! - 24) <= 1 && abs(values.max()! - 38) <= 1)
          }
          if let stable { precondition(stable == titles + memory) }
          stable = titles + memory
        }
      }
    }
  }
}
