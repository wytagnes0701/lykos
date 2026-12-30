import SwiftUI

/// One silhouette for the app and the status item's alpha mask.
/// Coordinates use a 24-point square. Mirror the cutouts about the muzzle.
struct WolfMark: View {
  @Environment(\.colorScheme) private var scheme
  var ink: Color? = nil

  var body: some View {
    WolfSilhouette().fill(style: FillStyle(eoFill: true))
      .foregroundStyle(ink ?? (scheme == .dark ? Color.white : Color.black))
      .aspectRatio(1, contentMode: .fit)
  }
}

private struct WolfSilhouette: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    let scale = min(rect.width, rect.height) / 24
    func polygon(_ vertices: [(CGFloat, CGFloat)], side: CGFloat = 1) {
      path.addLines(vertices.map { x, y in
        CGPoint(x: rect.midX + (x - 12) * side * scale, y: rect.midY + (y - 12) * scale)
      })
      path.closeSubpath()
    }

    // Swept ears, double cheek tufts and a tapered jaw.
    polygon([(4, 0.5), (9.5, 6), (14.5, 6), (20, 0.5), (20.8, 9),
             (24, 13), (20, 13), (22, 16.5), (17.5, 16), (12, 23.5),
             (6.5, 16), (2, 16.5), (4, 13), (0, 13), (3.2, 9)])
    for side: CGFloat in [-1, 1] {
      polygon([(5.4, 4.5), (8.1, 7.2), (5.1, 9.2)], side: side)
      polygon([(4.3, 10.5), (9.4, 12), (10.5, 14.6), (7.1, 13.4)], side: side)
      polygon([(9, 7.7), (11, 8.2), (11.5, 12)], side: side)
    }
    polygon([(9.6, 17.5), (14.4, 17.5), (12, 20.6)])
    return path
  }
}
