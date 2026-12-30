import Foundation
import Security

enum AppLocations {
  static func applicationGroups(_ app: URL) -> [String] {
    var code: SecStaticCode?
    var info: CFDictionary?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        == errSecSuccess,
      let values = info as? [String: Any],
      let entitlements = values[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
    else { return [] }
    return entitlements["com.apple.security.application-groups"] as? [String] ?? []
  }

  // Office components use shared suites that are not individual app leftovers.
  // Keep those suites out of the app-specific review, including their scripts.
  static func appSpecificGroups(_ names: [String], for id: String) -> [String] {
    guard ["com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint",
      "com.microsoft.Outlook", "com.microsoft.teams2"].contains(id) else { return names }
    let shared: Set<String> = ["Office", "OfficeOneDriveSyncIntegration", "OfficeOsfWebHost",
      "OfficeWordWidget", "OfficeExcelWidget", "OfficePPTWidget", "group.com.microsoft.shared", "ms"]
    return names.filter { !$0.hasPrefix("UBF8T346G9.") || !shared.contains(String($0.dropFirst(11))) }
  }

  static func sharedLocations(_ names: [String], root: URL) -> [Item] {
    var rows = [Item]()
    for group in Set(names).sorted() {
      guard
        group.range(of: #"^[a-zA-Z0-9_-]+(\.[a-zA-Z0-9_-]+)+\z"#, options: .regularExpression)
          != nil
      else { continue }
      let container = root.appendingPathComponent("Library/Group Containers/" + group)
      let scripts = root.appendingPathComponent("Library/Application Scripts/" + group)
      // Read only the directory entry. A group can contain documents from other apps.
      if Catalog.directory(container),
        let row = Item(container, "Protected container", reportedBytes: 0)
      {
        rows.append(row)
      }
      if Catalog.directory(scripts), let row = Item(scripts, "Group scripts") { rows.append(row) }
    }
    return rows
  }

  static let editors = ["com.microsoft.VSCode": "Code", "com.todesktop.230313mzl4w4u92": "Cursor"]
  static func dataHeavy(_ id: String?) -> Bool {
    guard let id else { return false }
    return editors[id] != nil
      || [
        "com.apple.dt.Xcode", "com.openai.codex", "com.jetbrains.toolbox",
        "com.jetbrains.intellij.ce",
      ].contains(id)
  }

  static func developerFiles(_ id: String, root: URL, temporaryCache: URL?) -> [Item] {
    let library = root.appendingPathComponent("Library")
    var rows = [Item]()
    func add(_ url: URL, _ kind: String, selectable: Bool = false) {
      guard CleanRules.canonical(url),
        var row = Item(url, selectable ? "Related data" : "Developer data")
      else { return }
      row.relatedLabel = kind
      rows.append(row)
    }
    func hostFiles(_ folder: String, prefix: String, label: String) {
      let base = library.appendingPathComponent(folder)
      guard Catalog.directory(base) else { return }
      for file in children(base)
      where file.pathExtension == "plist" && file.lastPathComponent.hasPrefix(prefix) {
        let suffix = file.deletingPathExtension().lastPathComponent.dropFirst(prefix.count)
        if UUID(uuidString: String(suffix)) != nil && Stamp(file)?.directory == false {
          add(file, label)
        }
      }
    }
    // New supplemental locations are display-only. A filename match alone
    // must never make a support folder, browser profile or SDK removable.
    func directory(_ relative: String, _ kind: String) {
      let url = root.appendingPathComponent(relative)
      if Catalog.directory(url) { add(url, kind) }
    }
    func file(_ relative: String, _ kind: String) {
      let url = root.appendingPathComponent(relative)
      if CleanRules.regular(url) { add(url, kind) }
    }
    let slack = id == "com.tinyspeck.slackmacgap"
    if let name = editors[id] ?? (slack ? "Slack" : nil) {
      let support = library.appendingPathComponent("Application Support/" + name)
      if Catalog.directory(support) {
        for component in [
          "Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache",
          "Crashpad", "blob_storage", "logs",
        ] {
          let url = support.appendingPathComponent(component)
          if Catalog.directory(url) { add(url, "Electron Cache", selectable: !slack) }
        }
        if name == "Code" {
          add(support.appendingPathComponent("CachedData"), "VS Code Cache", selectable: true)
        }
        add(support, "App Support")
      }
      if slack {
        hostFiles("Application Support/CrashReporter", prefix: "Slack_", label: "Crash Report")
        let group = library.appendingPathComponent("Group Containers/BQR82RBBHL.com.tinyspeck.slackmacgap")
        if Catalog.directory(group), let entry = Item(group, "Protected container", reportedBytes: 0) {
          rows.append(entry)
        }
      } else {
        for folder in name == "Code" ? [".vscode", ".vscode-shared"] : [".cursor"] {
          add(root.appendingPathComponent(folder), "User Data")
        }
      }
      if let temporaryCache {
        add(
          temporaryCache.appendingPathComponent(id + ".helper"), "Temporary Cache", selectable: !slack
        )
      }
      if !slack {
        hostFiles("Preferences/ByHost", prefix: id + ".ShipIt.", label: "Preferences")
      }
    } else if id == "com.sublimetext.4" {
      directory("Library/Caches/Sublime Text", "Cache")
      directory("Library/Application Support/Sublime Text", "App Support")
    } else if id == "com.google.android.studio" {
      directory("Library/Android/sdk", "User Data")
      directory(".android", "User Data")
      for component in ["build-cache", "cache"] { directory(".android/" + component, "Android Cache") }
      for folder in ["Caches", "Application Support", "Logs"] {
        let base = library.appendingPathComponent(folder + "/Google")
        guard Catalog.directory(base) else { continue }
        for path in children(base) where Catalog.directory(path)
          && path.lastPathComponent.range(of: #"^AndroidStudio[0-9]{4}(\.[0-9]+)+\z"#,
            options: .regularExpression) != nil {
          add(path, "Vendor Data")
        }
      }
      file("Library/Preferences/com.google.android.studio-EAP.plist", "Preferences")
      file("Library/Preferences/com.android.Emulator.plist", "Preferences")
      hostFiles("Application Support/CrashReporter", prefix: "studio_", label: "Crash Report")
      let reports = URL(fileURLWithPath: "/Library/Logs/DiagnosticReports")
      if root == home, Catalog.directory(reports) {
        for path in children(reports) where path.lastPathComponent.range(
          of: #"^studio_[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}_[^/]+\.cpu_resource\.diag\z"#,
          options: .regularExpression) != nil && CleanRules.regular(path) {
          add(path, "System Crash Report")
        }
      }
    } else if id == "com.google.Chrome" || id == "com.brave.Browser" {
      if let cache = temporaryCache, Catalog.directory(cache) {
        let helper = cache.appendingPathComponent(id + ".helper")
        if Catalog.directory(helper) { add(helper, "Temporary Cache") }
        let parent = cache.deletingLastPathComponent()
        let temporary = parent.appendingPathComponent("T")
        if Catalog.directory(temporary) {
          for path in children(temporary) where path.lastPathComponent.hasPrefix(id + ".")
            && path.lastPathComponent.dropFirst(id.count + 1).range(
              of: #"^[a-zA-Z0-9]{6}\z"#, options: .regularExpression) != nil && Catalog.directory(path) {
            add(path, "Temporary Cache")
          }
        }
        let clone = parent.appendingPathComponent("X/" + id + ".code_sign_clone")
        if Catalog.directory(clone), var entry = Item(clone, "Protected container", reportedBytes: 0) {
          entry.relatedLabel = "Temporary Cache"
          rows.append(entry)
        }
      }
      directory("Library/Caches/com.apple.nsurlsessiond/Downloads/" + id, "Cache")
      if id == "com.google.Chrome" {
        directory("Library/Caches/Google/Chrome", "Cache")
        file("Library/Google/Google Chrome Brand.plist", "User Data")
      } else {
        directory("Library/Caches/BraveSoftware/Brave-Browser", "Cache")
        let profile = library.appendingPathComponent("Application Support/BraveSoftware/Brave-Browser")
        if Catalog.directory(profile), var entry = Item(profile, "Protected container", reportedBytes: 0) {
          entry.relatedLabel = "Sensitive data"
          rows.append(entry)
        }
      }
    } else if id == "com.microsoft.teams2" {
      // Older Teams data and embedded services can survive an app migration.
      // They are never eligible for removal with the current bundle.
      for child in ["agent", "launcher", "notificationcenter", "respawn"] {
        let name = id + "." + child
        let location = library.appendingPathComponent("Containers/" + name)
        if Catalog.directory(location), let entry = Item(location, "Protected container", reportedBytes: 0) {
          rows.append(entry)
        }
        directory("Library/Application Scripts/" + name, "App Scripts")
      }
      if let cache = temporaryCache, Catalog.directory(cache) {
        for suffix in ["agent", "installer_telemetry", "notificationcenter"] {
          let path = cache.appendingPathComponent(id + "." + suffix)
          if Catalog.directory(path) { add(path, "Temporary Cache") }
        }
        let clone = cache.deletingLastPathComponent().appendingPathComponent("X/" + id + ".helper.code_sign_clone")
        if Catalog.directory(clone) { add(clone, "Temporary Cache") }
      }
      for component in ["com.microsoft.teams", id + ".installer_telemetry"] {
        directory("Library/Caches/" + component, "Cache")
        directory("Library/HTTPStorages/" + component, "HTTP Storage")
      }
      directory("Library/WebKit/com.microsoft.teams", "WebKit")
      file("Library/HTTPStorages/com.microsoft.teams.binarycookies", "HTTP Storage")
      for component in ["com.microsoft.teams", id + ".helper", id + ".installer_telemetry.appdata"] {
        file("Library/Preferences/" + component + ".plist", "Preferences")
      }
      let base = "Library/Application Support/Microsoft/Teams"
      directory(base, "App Support")
      for component in ["Crashpad", "blob_storage", "Cache", "Code Cache", "GPUCache"] {
        directory(base + "/" + component, "Electron Cache")
      }
    } else if id == "com.microsoft.Powerpoint" {
      let broker = id + ".WindowDocumentResolverBroker"
      let location = library.appendingPathComponent("Containers/" + broker)
      if Catalog.directory(location), let entry = Item(location, "Protected container", reportedBytes: 0) {
        rows.append(entry)
      }
      directory("Library/Application Scripts/" + broker, "App Scripts")
    } else if id == "com.microsoft.Word" {
      directory("Library/Application Support/Microsoft Word", "App Support")
      hostFiles("Application Support/CrashReporter", prefix: "Microsoft Word_", label: "Crash Report")
    } else if id == "com.jetbrains.intellij.ce" || id == "com.jetbrains.toolbox" {
      let toolbox = id == "com.jetbrains.toolbox"
      for (folder, label) in [
        ("Caches", "Cache"), ("Logs", "Logs"),
        ("Application Support", toolbox ? "App Support" : "User Data"),
      ] {
        let base = library.appendingPathComponent(folder + "/JetBrains")
        guard Catalog.directory(base) else { continue }
        for url in children(base) where Catalog.directory(url) {
          let name = url.lastPathComponent
          if toolbox
            ? name == "Toolbox"
            : name.range(of: #"^IdeaIC[0-9]{4}(\.[0-9]+)+\z"#, options: .regularExpression) != nil
          {
            add(url, label)
          }
        }
      }
      if toolbox {
        add(
          library.appendingPathComponent("LaunchAgents/" + id + ".plist"),
          "User startup configuration")
      }
      hostFiles(
        "Application Support/CrashReporter", prefix: toolbox ? "jetbrains-toolbox_" : "idea_",
        label: "Crash Report")
    }
    return rows.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
  }

  // A support folder and its caches can appear together. Subtract each selected
  // subtree once, and never let a partial or older estimate consume another root.
  static func remaining(_ rows: [Item], selection: Set<String>) -> Int64 {
    let sizes = Dictionary(rows.map { ($0.id, $0.bytes) }, uniquingKeysWith: max)
    var roots = Set<String>()
    var selected = [String: Int64]()
    for (path, bytes) in sizes {
      var root = path
      var parent = (path as NSString).deletingLastPathComponent
      var covered = false
      while !parent.isEmpty && parent != "/" {
        if sizes[parent] != nil {
          root = parent
          if selection.contains(parent) { covered = true }
        }
        parent = (parent as NSString).deletingLastPathComponent
      }
      roots.insert(root)
      if !covered && selection.contains(path) { selected[root, default: 0] += bytes }
    }
    return roots.reduce(0) { total, root in
      total + max(0, sizes[root, default: 0] - selected[root, default: 0])
    }
  }
}
