import Charts
import SwiftUI

struct NetworkView: View {
  @ObservedObject private var simulation = DryRun.shared
  @ObservedObject private var model = TrafficModel.shared
  @ObservedObject private var test = SpeedCheck.shared
  @ObservedObject private var latency = ControlSession.wifi
  @State private var speed = false
  func amount(_ value: Double) -> String {
    if model.range != 0 {
      return value > 0 ? size(value >= Double(Int64.max) ? Int64.max : Int64(value)) : "0 KB"
    }
    return Transfer.rate(value)
  }
  func metric(_ title: String, _ value: Double, _ color: Color) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 5) {
        Circle().fill(color).frame(width: 6, height: 6)
        Text(localized(title)).foregroundStyle(.white.opacity(0.73))
      }
      let parts = Transfer.rate(value).split(separator: " ", maxSplits: 1)
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        Text(String(parts.first ?? "0")).font(.system(size: 22, weight: .semibold))
        Text(String(parts.dropFirst().first ?? "")).foregroundStyle(.secondary)
      }
    }.frame(minWidth: 82, alignment: .leading).padding(.top, 2)
      .accessibilityElement(children: .ignore).accessibilityLabel(localized(title))
      .accessibilityValue(Transfer.rate(value))
  }
  private var header: some View {
    HStack(spacing: 3) {
      ForEach([false, true], id: \.self) { tab in
        Button {
          speed = tab
        } label: {
          HStack(spacing: 5) {
            Image(systemName: tab ? "speedometer" : "globe").foregroundStyle(
              speed == tab ? Color.blue : Color.secondary)
            Text(localized(tab ? "Speed Test" : "Network")).foregroundStyle(speed == tab ? Color.primary : Color.white.opacity(0.74))
          }.padding(.horizontal, 7).frame(height: 24).contentShape(Capsule()).background(
            speed == tab ? Color.white.opacity(0.1) : .clear, in: Capsule())
        }.accessibilityLabel(localized(tab ? "Speed Test" : "Network"))
          .accessibilityAddTraits(speed == tab ? .isSelected : [])
      }
      Spacer()
      if !speed {
        Menu {
          ForEach(TrafficBucket.ranges.indices, id: \.self) { i in
            Button(localized(TrafficBucket.ranges[i])) { model.range = i }
          }
          Divider()
          Toggle(localized("Track while closed"), isOn: $model.retain)
          Toggle(localized("Save 30 days of app totals on this Mac"), isOn: Binding(
            get: { model.savesHistory }, set: { model.setSaving($0) })).disabled(model.busy)
          Button(DryRun.title(localized("Clear history"))) { model.clear() }.disabled(model.busy)
        } label: {
          Text(localized(TrafficBucket.ranges[model.range]))
        }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 8).frame(height: 24)
          .background(.white.opacity(0.09), in: Capsule()).accessibilityLabel(localized("Time range"))
          .accessibilityValue(localized(TrafficBucket.ranges[model.range]))
      } else {
        Button {
          NetworkWindow.shared.closeWindow()
        } label: {
          Image(systemName: "xmark.circle.fill").font(.title2)
        }.accessibilityLabel(localized("Close"))
      }
    }.font(.system(size: 12, weight: .semibold)).padding(.leading, -8)
  }
  private var trafficChart: some View {
    Chart {
      ForEach([false, true], id: \.self) { up in
        ForEach(model.points.indices, id: \.self) { i in
          let v = up ? model.points[i].up : model.points[i].down
          let color: Color = up ? .mint : .blue
          AreaMark(
            x: .value("Time", i), yStart: .value("Zero", 0), yEnd: .value("Traffic", v),
            series: .value("Direction", localized(up ? "Upload" : "Download"))
          ).foregroundStyle(
            LinearGradient(
              colors: [color.opacity(0.18), .clear], startPoint: .top, endPoint: .bottom)
          ).interpolationMethod(.monotone).accessibilityHidden(true)
          LineMark(
            x: .value("Time", i), y: .value("Traffic", v),
            series: .value("Direction", localized(up ? "Upload" : "Download"))
          ).foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1.7, lineCap: .round))
            .interpolationMethod(.monotone)
            .accessibilityLabel(Text(localized(up ? "Upload" : "Download")))
            .accessibilityValue(Text(Transfer.rate(v)))
          if model.points.count == 1 {
            PointMark(x: .value("Time", i), y: .value("Traffic", v))
              .foregroundStyle(color).symbolSize(10).accessibilityHidden(true)
          }
        }
      }
    }.chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden).frame(height: 82).padding(
      .bottom, 11)
  }
  private func trafficRow(_ name: String, _ data: Transfer) -> some View {
    let down = amount(data.down)
    let up = amount(data.up)
    let relay = model.accounting.proxy?[name]
    let detail = relay.map { localized("Via local proxy") + " · ↓ " + amount($0.down) + " · ↑ " + amount($0.up) } ?? ""
    return HStack(spacing: 10) {
      if let image = model.icons[name] {
        Image(nsImage: image).resizable().frame(width: 17, height: 17)
      } else {
        Image(systemName: "network").frame(width: 17).foregroundStyle(.blue)
      }
      VStack(spacing: 5) {
        HStack {
          if relay != nil { Image(systemName: "arrow.triangle.branch").foregroundStyle(.orange) }
          Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
          Spacer(minLength: 1)
          Text(down).foregroundStyle(.white.opacity(0.76)).frame(width: 70, alignment: .trailing)
          Text(up).foregroundStyle(.white.opacity(0.76)).frame(width: 61, alignment: .trailing)
        }.minimumScaleFactor(0.72).lineLimit(1)
        GeometryReader { g in
          HStack(spacing: 0) {
            let scale = Double(g.size.width) / max(1.0, model.rows.first?.1.sum ?? 0.0)
            Color.blue.frame(width: data.down * scale)
            Color.mint.frame(width: data.up * scale)
          }
        }.frame(height: 2)
      }
    }.frame(maxWidth: .infinity).frame(height: 38).contentShape(Rectangle())
      .accessibilityElement(children: .ignore).accessibilityLabel(name)
      .accessibilityValue(
        localized("Download") + " " + down + ", " + localized("Upload") + " " + up + " " + detail
      )
      .help(name + " · ↓ " + down + " · ↑ " + up + (detail.isEmpty ? "" : "\n" + detail))
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      header
      if speed {
        if test.running { trafficChart }
        SpeedDashboard(test: test)
        Divider()
        HStack {
          Text("WiFi Low Latency")
          Spacer()
          SessionControls(session: latency, wifi: true)
        }
        Text(latency.status.isEmpty ? SessionMode.lowLag.description : latency.status)
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else {
        HStack(spacing: 9) {
          metric("Download", model.headerRate?.down ?? .nan, .blue)
          metric("Upload", model.headerRate?.up ?? .nan, .mint)
        }
        trafficChart
        if !model.error.isEmpty { Text(model.error) }
        if !model.storageError.isEmpty {
          Text("History storage error: " + model.storageError).font(.caption).foregroundStyle(.orange)
        }
        VStack(alignment: .leading, spacing: 4) {
          if model.range != 0 {
            if let bytes = model.accounting.measured {
              Text("Interfaces · ↓ \(amount(bytes.down)) · ↑ \(amount(bytes.up))")
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.76)
            } else {
              Text("Interface totals unavailable")
            }
            Text(model.accounting.partial || model.accounting.missingAppSamples == true ? "Partial coverage" : "Observed intervals only")
              .foregroundStyle(.secondary)
          }
          if model.accounting.proxy != nil {
            Label(localized("Via local proxy"), systemImage: "arrow.triangle.branch").foregroundStyle(.orange)
          }
          Text(model.accounting.note)
            .foregroundStyle(model.accounting.excess ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }.font(.caption).help("The chart shows live interface rates. App rows are separate observations and may include the same bytes more than once.")
        if model.rows.isEmpty {
          Text("Waiting for network activity…").foregroundStyle(.secondary)
          Spacer()
        } else {
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(model.rows, id: \.0) { name, data in
                trafficRow(name, data)
              }
            }
          }.scrollIndicators(.hidden)
        }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(
      .horizontal, 16
    ).padding(.vertical, 12).font(.system(size: 11, weight: .medium))
      .buttonStyle(.plain).background(
        LinearGradient(
          colors: [Color(rgb: 0x423616), Color(rgb: 0x2d261e), Color(rgb: 0x16151b)],
          startPoint: .topLeading, endPoint: .bottomTrailing),
        in: RoundedRectangle(cornerRadius: 17)
      )
      .onDisappear { if test.running { test.cancel() } }
  }
}

private struct SpeedDashboard: View {
  @ObservedObject private var simulation = DryRun.shared
  @ObservedObject var test: SpeedCheck
  @State private var copied = false
  var body: some View {
    let values = test.readings
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(localized("Speed Test")).font(.system(size: 19, weight: .bold))
        Spacer()
        Button {
          copied = false
          if test.running { test.cancel() } else { test.start() }
        } label: {
          Text(DryRun.title(test.running ? "Cancel" : test.output.isEmpty ? "Start" : "Test Again"))
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
            .padding(.horizontal, 15).frame(height: 28).background(.white, in: Capsule())
        }
      }
      if test.running, let started = test.started {
        TimelineView(.periodic(from: started, by: 1)) { tick in
          let elapsed = max(0, tick.date.timeIntervalSince(started))
          VStack(alignment: .leading, spacing: 6) {
            Text("Measuring connection · \(Int(elapsed)) s").monospacedDigit()
            ProgressView(value: min(30, elapsed), total: 30).tint(.mint)
          }
        }
      } else if let date = test.finished, test.successful {
        Text("Last test · " + date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(
          .secondary)
      } else {
        Text(
          test.output.isEmpty
            ? "Uses macOS networkQuality for up to 30 seconds. Testing can transfer a large amount of data."
            : test.finished == nil
              ? test.output : "Test failed. Check the connection and try again."
        ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
        ForEach(SpeedReadings.fields, id: \.self) { field in
          VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
              Circle().fill(
                field == "Download" ? Color.blue : field == "Upload" ? Color.mint : Color.orange
              ).frame(width: 6, height: 6)
              Text(localized(field)).foregroundStyle(.secondary)
            }
            Text(values[field] ?? "—").font(.system(size: 17, weight: .bold)).monospacedDigit()
              .lineLimit(1).minimumScaleFactor(0.62)
            if let previous = test.previousResult[field] {
              Text(localized("Previous test") + " · " + previous).font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.65)
            }
          }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(
            .white.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
        }
      }
      if test.finished != nil {
        HStack {
          Text("Results").fontWeight(.semibold)
          Spacer()
          Button(copied ? "Copied" : "Copy Report") {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(test.output, forType: .string)
          }.foregroundStyle(.mint)
        }
        ScrollView {
          Text(test.output).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      } else {
        Spacer(minLength: 0)
      }
    }
  }
}
