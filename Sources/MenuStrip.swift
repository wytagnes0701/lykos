import SwiftUI

/// The status button has a fixed height. Keep both text rows on common baselines,
/// including when an unavailable reading is replaced by a three-digit percentage.
struct MenuStrip: View {
  let layout: MetricLayout
  @Environment(\.displayScale) private var scale
  let values: [String: String]
  let incoming, outgoing: String
  var pose: MenuPose? = nil

  // AppKit composites the mask separately on each display. A SwiftUI overlay
  // on NSStatusBarButton stays vibrant even on the inactive menu bar.
  @MainActor func template(scale: CGFloat) -> NSImage? {
    let content = self.frame(width: layout.width == NSStatusItem.squareLength ? 22 : layout.width, height: 22)
      .environment(\.displayScale, scale).foregroundStyle(.black)
    let renderer = ImageRenderer(content: content)
    renderer.scale = scale
    guard let image = renderer.nsImage else { return nil }
    image.isTemplate = true
    return image
  }

  static func rateText(_ rate: String) -> String {
    guard let suffix = rate.last, "KMG".contains(suffix) else { return "—" }
    return String(rate.dropLast()) + " " + String(suffix) + "B/s"
  }

  static func networkDescription(incoming: String, outgoing: String) -> String {
    func spoken(_ rate: String) -> String {
      let text = rateText(rate)
      return text == "—" ? localized("Unavailable") : text
    }
    return localized("Download {value}", spoken(incoming)) + ", "
      + localized("Upload {value}", spoken(outgoing))
  }

  private static let labels = [
    "CPU usage": "CPU", "Memory usage": "RAM", "Memory pressure": "PSI",
    "Swap usage": "SWP", "GPU usage": "GPU", "Disk space used": "SSD",
    "Chip temperature": "TMP", "Power draw": "PWR", "Fan speed": "FAN",
    "Accessory battery": "BT", "Battery level": "BAT", "Battery time remaining": "ETA",
    "Charging power": "CHG",
  ]

  private func metric(_ index: Int) -> some View {
    let name = layout.slots[index]
    let caption = Text(verbatim: Self.labels[name] ?? name)
      .font(.system(size: 8, weight: .regular))
    let value = Text(verbatim: values[name] ?? "—")
      .font(.system(size: layout.stacked ? 9 : 10, weight: .medium).monospacedDigit())
      .minimumScaleFactor(0.78).fixedSize(horizontal: false, vertical: true)
    return Group {
      if layout.stacked {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
          caption.frame(width: 20, alignment: .leading)
          value.frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(.horizontal, 2).frame(height: 10)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          caption.frame(height: 9)
          value.frame(height: 11)
        }.frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, layout.icon ? (scale == 1 ? 7 : 7.5) : 3)
          .offset(x: scale == 2 && index > 0 && layout.columnWidth(0..<1) == 40 ? -0.5 : 0, y: -0.5)
      }
    }.accessibilityElement(children: .ignore)
      .accessibilityLabel(localized(name) + " " + (values[name] ?? localized("Unavailable")))
  }

  var body: some View {
    HStack(spacing: 0) {
      if layout.icon {
        (pose ?? MenuPose(name: MenuCharacter.wolfMask, tick: 0, flip: false, statusItem: true))
          .frame(width: 22, height: 20).frame(width: 24)
      }
      ForEach(layout.groups, id: \.lowerBound) { group in
        VStack(spacing: 0) {
          ForEach(group, id: \.self) { index in metric(index) }
        }.frame(width: layout.columnWidth(group))
      }
      if layout.network {
        VStack(alignment: .trailing, spacing: 0) {
          Text(verbatim: Self.rateText(outgoing)).frame(height: 10)
          Text(verbatim: Self.rateText(incoming)).frame(height: 10)
        }.font(.system(size: 9, weight: .medium).monospacedDigit())
          .allowsTightening(true).minimumScaleFactor(0.7).frame(width: 40, alignment: .trailing).padding(.leading, 10)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Self.networkDescription(incoming: incoming, outgoing: outgoing))
      }
    }.lineLimit(1)
  }
}

// Keep colored dots outside the monochrome template so AppKit can tint the
// digits for each screen. Match the strip's 6 pt outer inset and 50 pt column.
struct MenuNetworkDots: View {
  var body: some View {
    VStack(spacing: 4) {
      Circle().fill(Color(red: 1, green: 0.32, blue: 0.25))
      Circle().fill(Color(red: 0.06, green: 0.56, blue: 1))
    }
    .frame(width: 6, height: 16)
    .frame(width: 50, alignment: .leading)
    .padding(.trailing, 6)
    .accessibilityHidden(true)
  }
}
