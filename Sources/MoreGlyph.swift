import SwiftUI

/// Fixed 16-point line icons for the in-window More menu.
struct MoreGlyph: View {
  let item: Utility

  var body: some View {
    Group {
      switch item {
      case .settings, .ai, .about, .doctor:
        Image(systemName: item.icon).font(.system(size: 13, weight: .regular))
      default:
        linework.stroke(style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round))
      }
    }.frame(width: 16, height: 16).accessibilityHidden(true)
  }

  private var linework: Path {
    var p = Path()
    func line(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
      p.move(to: CGPoint(x: x, y: y))
      p.addLine(to: CGPoint(x: endX, y: endY))
    }
    switch item {
    case .awake:
      for x in [5, 7, 9] as [CGFloat] { line(x, 1.5, x, 3.5) }
      line(1.5, 13.5, 13, 13.5)
      line(2.5, 6, 11.5, 6)
      p.addLine(to: CGPoint(x: 11.5, y: 9))
      p.addArc(center: CGPoint(x: 7, y: 9), radius: 4.5, startAngle: .zero,
               endAngle: .degrees(180), clockwise: false)
      p.closeSubpath()
      p.move(to: CGPoint(x: 11.5, y: 6.5))
      p.addArc(center: CGPoint(x: 11.5, y: 8.5), radius: 2, startAngle: .degrees(-90),
               endAngle: .degrees(90), clockwise: false)
    case .screen:
      p.addRoundedRect(in: CGRect(x: 2.5, y: 2.5, width: 11, height: 7), cornerSize: CGSize(width: 1.3, height: 1.3))
      line(2.5, 7, 13.5, 7)
      line(10.5, 2.5, 10.5, 5)
      line(6.5, 9.5, 6.5, 12.5)
      p.addArc(center: CGPoint(x: 8, y: 12.5), radius: 1.5, startAngle: .degrees(180),
               endAngle: .zero, clockwise: true)
      p.addLine(to: CGPoint(x: 9.5, y: 9.5))
    case .fan:
      var blade = Path()
      blade.move(to: CGPoint(x: 7, y: 7))
      blade.addCurve(to: CGPoint(x: 10, y: 2), control1: CGPoint(x: 4, y: 4), control2: CGPoint(x: 7, y: 1))
      blade.addQuadCurve(to: CGPoint(x: 9, y: 7), control: CGPoint(x: 12, y: 3))
      for turn in 0..<3 {
        let t = CGAffineTransform(translationX: 8, y: 8).rotated(by: CGFloat(turn) * 2 * .pi / 3)
        p.addPath(blade, transform: t.translatedBy(x: -8, y: -8))
      }
      p.addEllipse(in: CGRect(x: 6.6, y: 6.6, width: 2.8, height: 2.8))
    case .desktop:
      p.addRoundedRect(in: CGRect(x: 2, y: 3, width: 12, height: 8.5), cornerSize: CGSize(width: 1, height: 1))
      line(5.5, 14, 10.5, 14)
    case .network:
      p.addArc(center: CGPoint(x: 8, y: 10.5), radius: 6.5, startAngle: .degrees(180),
               endAngle: .zero, clockwise: false)
      line(14.5, 10.5, 14.5, 12)
      p.addLine(to: CGPoint(x: 1.5, y: 12))
      p.addLine(to: CGPoint(x: 1.5, y: 10.5))
      line(8, 4, 8, 5.5)
      line(3, 6.5, 4.5, 8)
      line(8, 10.5, 11.5, 6.5)
    case .updates:
      p.addArc(center: CGPoint(x: 8, y: 8), radius: 6, startAngle: .degrees(38),
               endAngle: .degrees(330), clockwise: false)
      line(10, 5, 13.5, 5)
      p.addLine(to: CGPoint(x: 13.5, y: 1.5))
    default: break
    }
    return p
  }
}
