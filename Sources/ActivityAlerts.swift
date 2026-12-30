import CoreAudio
import CoreMediaIO
import IOKit
import SwiftUI
import UserNotifications

// Read activity flags only. Never open an input device or request a media stream.
enum InputActivity {
  static func microphone() -> Bool? {
    microphoneSources(identify: false).map { !$0.isEmpty }
  }
  static func microphoneSources(identify: Bool = true) -> Set<InputSource>? {
    guard #available(macOS 14.2, *) else { return nil }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: 0)
    var bytes: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &bytes) == noErr, bytes > 0
    else { return nil }
    var ids = [AudioObjectID](repeating: 0, count: Int(bytes) / 4)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &bytes, &ids) == noErr else {
      return nil
    }
    var active = Set<InputSource>()
    address.mSelector = kAudioProcessPropertyIsRunningInput
    var valid = false
    for id in ids where id != 0 {
      var value: UInt32 = 0
      bytes = 4
      if AudioObjectGetPropertyData(id, &address, 0, nil, &bytes, &value) == noErr {
        valid = true
        guard value != 0 else { continue }
        if !identify { return [.microphone(nil)] }
        var property = address
        property.mSelector = kAudioProcessPropertyBundleID
        var bundle: Unmanaged<CFString>?
        bytes = UInt32(MemoryLayout.size(ofValue: bundle))
        if AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, &bundle) == noErr,
          let name = bundle?.takeRetainedValue() as String?, !name.isEmpty {
          active.insert(.microphone(name))
        } else {
          active.insert(.microphone(nil))
        }
      }
    }
    return valid ? active : nil
  }
  static func camera() -> Bool? {
    var address = CMIOObjectPropertyAddress(
      mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
      mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: 0)
    let system = CMIOObjectID(kCMIOObjectSystemObject)
    var bytes: UInt32 = 0
    guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &bytes) == noErr else {
      return nil
    }
    if bytes == 0 { return false }
    var ids = [CMIOObjectID](repeating: 0, count: Int(bytes) / 4)
    var used: UInt32 = 0
    guard CMIOObjectGetPropertyData(system, &address, 0, nil, bytes, &used, &ids) == noErr else {
      return nil
    }
    var valid = false
    for id in ids where id != 0 {
      address.mScope = CMIOObjectPropertyScope(kCMIODevicePropertyScopeInput)
      address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyStreams)
      guard CMIOObjectGetPropertyDataSize(id, &address, 0, nil, &bytes) == noErr, bytes > 0 else {
        continue
      }
      address.mScope = CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal)
      address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
      var value: UInt32 = 0
      if CMIOObjectGetPropertyData(id, &address, 0, nil, 4, &used, &value) == noErr {
        valid = true
        if value != 0 { return true }
      }
    }
    return valid ? false : nil
  }
}
enum InputSource: Hashable {
  case camera
  case microphone(String?)

  var bundle: String? {
    if case let .microphone(id) = self { return id }
    return nil
  }
  static func started(
    active: inout Set<Self>, microphones: Set<Self>?, camera: Bool?, muted: Set<String>
  ) -> Set<Self> {
    let previous = active
    if let microphones {
      active = active.intersection([.camera]).union(microphones)
    }
    if let camera {
      if camera { active.insert(.camera) } else { active.remove(.camera) }
    }
    return active.subtracting(previous).filter { source in
      guard let id = source.bundle else { return true }
      return !muted.contains(id)
    }
  }
}

@MainActor final class ActivityAlerts: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
  private static let category = "microphoneActivity"
  private static let mute = "muteMicrophoneApp"
  private static let mutedKey = "mutedMicrophoneBundles"
  @Published private(set) var muted = Set(UserDefaults.standard.stringArray(forKey: mutedKey) ?? [])
  func configureNotifications() {
    guard !DryRun.active else { return }
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    let action = UNNotificationAction(identifier: Self.mute, title: localized("Mute this app"), options: [])
    center.setNotificationCategories([
      UNNotificationCategory(identifier: Self.category, actions: [action], intentIdentifiers: [], options: [])
    ])
  }
  func setMuted(_ id: String, _ value: Bool) {
    guard !DryRun.active else { return }
    if value { muted.insert(id) } else { muted.remove(id) }
    UserDefaults.standard.set(muted.sorted(), forKey: Self.mutedKey)
  }
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler(notification.request.identifier == AwakeRuntime.notificationID ? [.banner, .list] : [])
  }
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let content = response.notification.request.content
    let category = content.categoryIdentifier
    let action = response.actionIdentifier
    let id = content.userInfo["bundle"] as? String
    Task { @MainActor in
      if category == Self.category, action == Self.mute, let id, !id.isEmpty {
        self.setMuted(id, true)
      }
      completionHandler()
    }
  }
  static func displayName(_ id: String) -> String {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
    return url.deletingPathExtension().lastPathComponent
  }

  static let shared = ActivityAlerts()
  private var worker: Task<Void, Never>?
  func refresh() {
    worker?.cancel()
    let mic = UserDefaults.standard.bool(forKey: "micAlerts")
    let camera = UserDefaults.standard.bool(forKey: "cameraAlerts")
    let disk = UserDefaults.standard.bool(forKey: "diskAlerts")
    let battery = UserDefaults.standard.bool(forKey: "batteryAlerts")
    guard mic || camera || disk || battery else { return }
    worker = Task {
      var active = Set<InputSource>()
      var previous = Set<String>()
      var nextWarning = Date.distantPast
      while !Task.isCancelled {
        if DryRun.active { try? await Task.sleep(for: .seconds(3)); continue }
        if (disk || battery) && Date() >= nextWarning {
          let warnings = await Task.detached(priority: .utility) {
            ResourceAlerts.warnings(disk: disk, battery: battery)
          }.value
          guard !Task.isCancelled else { return }
          for warning in warnings.subtracting(previous) {
            let content = UNMutableNotificationContent()
            content.title = warning
            content.body =
              warning == "Low disk space"
              ? "Less than 10% and 30 GB available."
              : "Charge the accessory or replace its battery."
            guard !DryRun.active else { continue }
            try? await UNUserNotificationCenter.current().add(
              UNNotificationRequest(identifier: warning, content: content, trigger: nil))
          }
          previous = warnings
          nextWarning = Date().addingTimeInterval(60)
        }
        if !mic && !camera {
          try? await Task.sleep(for: .seconds(60))
          continue
        }
        let (sources, cameraActive) = await Task.detached(priority: .utility) {
          (mic ? InputActivity.microphoneSources() : nil, camera ? InputActivity.camera() : nil)
        }.value
        guard !Task.isCancelled else { return }
        for source in InputSource.started(
          active: &active, microphones: sources, camera: cameraActive, muted: muted
        ) {
          guard !Task.isCancelled else { return }
          let content = UNMutableNotificationContent()
          content.title = source == .camera ? "Camera in use" : "Audio input in use"
          content.body = "macOS reported activity on an input device."
          if let id = source.bundle {
            content.categoryIdentifier = Self.category
            content.userInfo = ["bundle": id]
            content.body = localized("{value} is using audio input.", Self.displayName(id))
          }
          let identifier = source.bundle.map { "mic." + $0 } ?? content.title
          guard !DryRun.active else { continue }
          try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
        try? await Task.sleep(for: .seconds(3))
      }
    }
  }
}
struct ActivityPreference: View {
  let label: String
  let key: String
  var companion: String? = nil
  var detail = ""
  @State private var pending = false
  @State private var error = ""
  @State private var enabled = false
  @State private var mixed = false
  @ObservedObject private var alerts = ActivityAlerts.shared
  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: 4) {
        Text(localized(label)).font(.system(size: 14, weight: .medium))
        Text(localized(mixed ? "One alert is enabled. Use the menu to choose inputs." : detail))
          .font(.system(size: 12)).foregroundStyle(.white.opacity(0.72)).fixedSize(
            horizontal: false, vertical: true)
        if !error.isEmpty { Text(error).foregroundStyle(.orange).font(.caption) }
      }
      Spacer()
      if let companion {
        Menu {
          Button(localized("Notify when camera use starts")) { change(true, only: key) }
          Button(localized("Notify when audio input starts")) { change(true, only: companion) }
          Button(localized("Both inputs")) { change(true) }
          Button(localized("Turn both off")) { change(false) }
        } label: {
          Image(systemName: "ellipsis.circle")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(pending)
          .accessibilityLabel(localized("Choose input alerts"))
      }
      Toggle(localized(label), isOn: Binding(get: { enabled }, set: { change($0) })).labelsHidden()
        .disabled(pending)
    }.frame(minHeight: 60).onAppear {
      let values = keys.map { UserDefaults.standard.bool(forKey: $0) }
      enabled = values.allSatisfy { $0 }
      mixed = !enabled && values.contains(true)
    }
    if companion == "micAlerts" && !alerts.muted.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        Text(localized("Apps with microphone alerts turned off")).font(.headline)
        ForEach(alerts.muted.sorted(), id: \.self) { id in
          HStack {
            Text(ActivityAlerts.displayName(id)).lineLimit(1).help(id)
            Spacer()
            Button(localized("Re-enable alerts")) { alerts.setMuted(id, false) }.buttonStyle(.bordered)
          }
        }
      }.padding(.vertical, 8)
    }
  }
  private var keys: [String] { [key] + [companion].compactMap { $0 } }
  private func change(_ value: Bool, only: String? = nil) {
    guard !DryRun.active else { return }
    if !value {
      save(false)
      return
    }
    pending = true
    Task {
      defer { pending = false }
      do {
        if try await AlertPermission.shared.check() {
          save(true, only: only)
        } else {
          error = localized("Allow Lykos notifications in System Settings.")
        }
      } catch { self.error = error.localizedDescription }
    }
  }
  private func save(_ value: Bool, only: String? = nil) {
    guard !DryRun.active else { return }
    error = ""
    enabled = value && only == nil
    mixed = value && only != nil
    for name in keys {
      UserDefaults.standard.set(value && (only == nil || name == only), forKey: name)
    }
    ActivityAlerts.shared.refresh()
  }
}

enum ResourceAlerts {
  static func lowDisk(free: Int64, capacity: Int64) -> Bool {
    free >= 0 && capacity > 0 && free < 30_000_000_000 && Double(free) < Double(capacity) * 0.1
  }
  static func lowAccessories(_ devices: [BluetoothAccessory]) -> Set<String> {
    Set(devices.filter { (0..<20).contains($0.percent ?? 100) }.map(\.name))
  }
  static func accessories() -> [BluetoothAccessory] {
    var devices = [BluetoothAccessory]()
    for service in ["IOHIDDevice", "AppleDeviceManagementHIDEventService"] {
      var iterator: io_iterator_t = 0
      guard
        IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(service), &iterator)
          == KERN_SUCCESS
      else { continue }
      defer { IOObjectRelease(iterator) }
      while true {
        let device = IOIteratorNext(iterator)
        if device == 0 { break }
        defer { IOObjectRelease(device) }
        func field(_ key: String) -> Any? {
          IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        }
        guard let transport = field("Transport") as? String,
          transport.lowercased().contains("bluetooth"),
          let percent = BluetoothAccessory.numericPercent(field("BatteryPercent"))
        else { continue }
        let name = field("Product") as? String ?? "Bluetooth accessory"
        devices.append(BluetoothAccessory(name, address: field("DeviceAddress") as? String, percent: percent))
      }
    }
    return BluetoothAccessory.merge(hid: devices, connected: BluetoothSnapshot.shared.read())
  }
  static func warnings(disk: Bool, battery: Bool) -> Set<String> {
    var alerts = Set<String>()
    if battery { for name in lowAccessories(accessories()) { alerts.insert(name + " battery below 20%") } }
    if disk, let attributes = try? fm.attributesOfFileSystem(forPath: home.path),
      let free = attributes[.systemFreeSize] as? NSNumber,
      let total = attributes[.systemSize] as? NSNumber,
      lowDisk(free: free.int64Value, capacity: total.int64Value)
    {
      alerts.insert("Low disk space")
    }
    return alerts
  }
}
