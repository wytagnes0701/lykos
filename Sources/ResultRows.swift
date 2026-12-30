import SwiftUI

struct ResultRowButton: View {
  let item: Item
  let mode: String
  let filter: String
  let active: Bool
  let expanded: Bool
  let pending: Bool
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        if let service = item.service, service.iconPath == nil {
          Image(systemName: "gearshape").font(.system(size: 17)).foregroundStyle(
            .white.opacity(0.75)
          )
          .frame(width: 32, height: 32).background(
            .white.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        } else {
          let icon =
            item.service?.iconPath
            ?? (mode == "Startup" && item.app ? BackgroundApp.iconPath(item.url) : item.id)
          Image(nsImage: NSWorkspace.shared.icon(forFile: icon))
            .resizable().frame(width: 40, height: 40).frame(width: 34, height: 34)
        }
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            Text(item.displayName).font(.system(size: 13, weight: .semibold))
            if let notes = item.release?.notes, !notes.isEmpty {
              Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .bold))
            }
          }
          HStack {
            if let release = item.release {
              Text(item.version + "  →")
              Text(release.version).foregroundStyle(Color(rgb: 0xe9a18d))
              if item.storefrontIdentified { Text("·  App Store") }
              if item.inAppUpdate { Text("·  Update inside the app") }
            } else if mode == "Startup" {
              if let service = item.service {
                Text(service.statusText).lineLimit(1).fixedSize().help(service.guidance)
                Text(service.detail).lineLimit(1).help(service.hint)
                if let warning = service.warning {
                  Text("· " + warning).foregroundStyle(Color(rgb: 0xff827d)).help(service.hint)
                }
              } else if item.registrationNeedsRefresh {
                Text(localized("Refresh macOS startup records")).help(item.id)
              } else {
                Text(item.group == "Login helper" ? "Bundled login helper" : "App").help(
                  item.loginLabel ?? item.bundleID ?? item.id)
              }
            } else {
              let amount = mode == "Updates" ? item.measuredAppSize.map(size) : item.amount
              Text(item.version + (amount.map { "  ·  " + $0 } ?? ""))
              if mode == "Updates", let retired = item.retiredVersion {
                Text("·  Discontinued · Last listed " + retired).foregroundStyle(
                  Color(rgb: 0xe5b068))
              }
              if mode == "Updates", let required = item.blockedOS {
                Text("·  Requires macOS " + required)
              }
              if mode == "Updates", filter == "Other matches", let match = item.suggestion {
                Text("→  " + match.version)
              }
              if item.intelOnly { Text("·  Intel").foregroundStyle(Color(rgb: 0xe5b068)) }
              let activity = AppOrder.activityDate(item)
              if active {
                Text("·  active now").foregroundStyle(.mint)
              } else if item.menuBarApp && activity == .distantPast {
                Text("·  Menu bar app")
              } else if activity != .distantPast {
                Text(
                  (activity == item.spotlightLaunch ? "·  opened " : "·  activity ")
                    + AppActivity.relative(activity)
                )
                .foregroundStyle(
                  activity.timeIntervalSinceNow < -15_552_000
                    ? Color(rgb: 0xe5b068) : Color.secondary
                )
                .help(
                  localized(activity == item.spotlightLaunch ? "Last opened · {value}" : "Estimated activity · {value}",
                    activity.formatted(date: .abbreviated, time: .shortened))
                )
              }
              if item.storefrontIdentified { Text("·  App Store") }
            }
          }.font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
          if pending {
            Text("Continue in App Store").font(.system(size: 11.5)).foregroundStyle(.secondary)
          }
        }
        Spacer()
      }.contentShape(Rectangle())
    }.help(
      (mode == "Uninstall" ? (selected ? "Deselect " : "Select ") + item.displayName : item.id)
        + (item.declaresLocalNetwork ? " · Declares Local Network access" : "")
    )
    .accessibilityValue(mode == "Updates" && item.release?.notes?.isEmpty == false
      ? (expanded ? "Collapse" : "Expand") : "")
    .accessibilityHint(
      [
        mode == "Uninstall" && AppLocations.dataHeavy(item.bundleID) ? "Data-heavy app" : nil,
        item.declaresLocalNetwork ? "Local Network permission" : nil,
      ].compactMap { $0 }.joined(separator: " and "))
  }
}

struct UninstallResultRow: View {
  let primary: ResultRowButton
  let selection: Set<String>
  let related: [Item]?
  let selected: Binding<Bool>
  let toggleExpansion: () -> Void
  let showGuide: () -> Void

  var body: some View {
    let item = primary.item
    HStack(spacing: 14) {
      primary
      if item.vendorUninstall {
        Button("Uninstall instructions") { showGuide() }
          .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 5)
          .background(.white.opacity(0.08), in: Capsule())
      } else {
        if selection.contains(item.id) {
          Button {
            toggleExpansion()
          } label: {
            HStack(spacing: 4) {
              if let values = related {
                let remaining = AppLocations.remaining(values, selection: selection)
                let included = values.filter { selection.contains($0.id) }.reduce(item.bytes)
                {
                  $0 + $1.bytes
                }
                let detail =
                  remaining > 0
                  ? (included > item.bytes
                    ? " · " + localized("{value} more to review", size(remaining)) : " · +" + size(remaining))
                  : ""
                if !values.isEmpty {
                  Text(localized("Removes {value}", size(included)) + detail)
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1).minimumScaleFactor(0.8)
                }
              } else {
                Text(localized("Scanning")).font(.caption).foregroundStyle(.secondary)
              }
              Image(systemName: primary.expanded ? "chevron.up" : "chevron.down").frame(
                width: 24, height: 28
              ).contentShape(Rectangle())
            }.contentShape(Rectangle())
          }.disabled(item.partial).help(localized("Review related files"))
            .accessibilityHint(related?.isEmpty == true ? localized("No related data found by bundle identifier.") : "")
            .accessibilityValue(primary.expanded ? "Collapse" : "Expand")
        }
        Toggle(
          "Select " + item.displayName,
          isOn: selected
        ).toggleStyle(AppCheckStyle()).labelsHidden().disabled(item.partial)
      }
    }
  }
}

struct StartupResultRow: View {
  let primary: ResultRowButton
  let store: Store
  let hovered: Bool
  let openLoginSettings: () -> Void

  var body: some View {
    let item = primary.item
    HStack(spacing: 14) {
      primary
      if hovered {
        Button {
          reveal(item)
        } label: {
          Image(systemName: "folder").foregroundStyle(.secondary)
        }.help("Show in Finder")
      }
      if item.startupEditable {
        StartupSwitch(item: item, store: store)
      } else if item.service?.vendorManaged == true {
        EmptyView()
      } else {
        Button {
          openLoginSettings()
        } label: {
          if item.service != nil {
            Label(localized("Settings"), systemImage: "arrow.up.right.square")
              .font(.caption)
          } else if let permission = item.startupPermission {
            StartupIndicator(enabled: permission).opacity(0.5)
          } else {
            Image(systemName: "gearshape").foregroundStyle(.secondary)
          }
        }.accessibilityLabel(localized("Manage in Settings"))
          .accessibilityValue(localized(item.startupPermission.map { $0 ? "Enabled" : "Disabled" } ?? "Unknown"))
          .accessibilityHint(item.service?.guidance ?? item.displayName)
          .help(item.service?.guidance ?? localized("System Settings → General → Login Items & Extensions"))
      }
    }
  }
}

struct UpdatesResultRow: View {
  @ObservedObject private var simulation = DryRun.shared
  let primary: ResultRowButton
  let hovered: Bool
  let hasSelection: Bool
  let selected: Binding<Bool>
  let ignore: (Bool) -> Void
  let openStore: () -> Void
  let openFailed: () -> Void
  let review: () -> Void

  static func showsSelection(hovered: Bool, hasSelection: Bool, voiceOver: @autoclosure () -> Bool) -> Bool {
    hovered || hasSelection || voiceOver()
  }

  var body: some View {
    let item = primary.item
    HStack(spacing: 14) {
      primary
      if primary.filter == "Other matches", let match = item.suggestion {
        Button(DryRun.title(item.fromStore ? "Open in App Store" : "Developer ↗")) {
          if DryRun.updates([item]) { return }
          NSWorkspace.shared.open(match.storeProductPage ?? match.homepage)
        }.help(
          match.homepage.absoluteString)
      } else if primary.filter == "Ignored" {
        Button("Resume Updates") { ignore(false) }.foregroundStyle(Color(rgb: 0xe9a18d))
      } else if let release = item.release {
        if hovered {
          Button("Ignore Updates") { ignore(true) }.font(.system(size: 11)).foregroundStyle(
            .secondary
          ).help("Hide update reminders for this app")
        }
        if Self.showsSelection(hovered: hovered, hasSelection: hasSelection, voiceOver: NSWorkspace.shared.isVoiceOverEnabled) {
          Toggle(
            "Select " + item.displayName,
            isOn: selected
          ).labelsHidden().toggleStyle(AppCheckStyle())
        }
        Button(DryRun.title(item.fromStore ? "Open in App Store" : item.inAppUpdate ? "Open" : "Update")) {
          if DryRun.updates([item]) { return }
          if item.fromStore {
            openStore()
          } else if item.inAppUpdate {
            guard item.stamp == Stamp(item.url), item.bundleID == release.requiredBundleID,
              NSWorkspace.shared.open(item.url)
            else {
              openFailed()
              return
            }
          } else {
            review()
          }
        }.foregroundStyle(Color(rgb: 0xe9a18d)).padding(.horizontal, 17).padding(.vertical, 6)
          .background(Color(rgb: 0xe28372).opacity(0.13), in: Capsule()).help(
            item.fromStore
              ? "Open this app’s App Store listing"
              : item.inAppUpdate
                ? "Check for updates inside the app" : release.homepage.absoluteString)
      }
    }
  }
}
