import Foundation

// The same predicates drive discovery and the last check before authorization.
// Each review row describes one file. Never turn a reviewed row into a tree deletion.
enum SystemClean: String, CaseIterable {
  case simulator = "/Library/Developer/CoreSimulator/Caches"
  case library = "/Library/Caches"
  case logs = "/private/var/log"
  case crash = "/Library/Logs/DiagnosticReports"
  case pipeline = "/private/var/db/DiagnosticPipeline"
  case memory = "/private/var/db/reportmemoryexception/MemoryLimitViolations"
  case adobe = "/Library/Logs/Adobe"
  case creativeCloud = "/Library/Logs/CreativeCloud"
  case adobeGC = "/Library/Logs"
  case wallpaper = "/private/var/folders"
  case icons = "/Library/Caches/com.apple.iconservices.store"

  static let group = "System cleanup"
  var depth: Int {
    switch self {
    case .crash, .pipeline: return .max
    case .logs, .wallpaper: return 3
    case .simulator: return 8
    case .adobeGC: return 1
    default: return 5
    }
  }
  var age: Int {
    switch self {
    case .memory: return 30 * 86400
    case .wallpaper: return 3600
    case .simulator, .icons: return 0
    default: return 7 * 86400
    }
  }

  static func protected(_ path: String) -> Bool {
    let lower = path.lowercased()
    return path.contains("..")
      || path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      || [
        "systemsettings", "systempreferences", "controlcenter", "com.apple.settings",
        "backgroundtaskmanagement", "loginitems", "com.apple.sharedfilelist", "/tcc/",
        "com.apple.tcc", "com.apple.coreaudio", "com.apple.audio.", "coreaudiod",
      ]
      .contains(where: lower.contains)
  }

  func matches(relative path: String, modified: Int, now: Int) -> Bool {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard let name = parts.last, !parts.contains(where: { $0.isEmpty || $0 == "." }),
      parts.count <= depth, !Self.protected("/" + path), modified < now - age
    else { return false }
    switch self {
    case .library:
      return parts.first != "com.apple.iconservices.store"
        && [".cache", ".tmp", ".log"].contains(where: name.hasSuffix)
    case .logs: return [".log", ".gz", ".asl"].contains(where: name.hasSuffix)
    case .adobeGC: return name == "adobegc.log"
    case .wallpaper: return name.hasPrefix("CFNetworkDownload_") && name.hasSuffix(".tmp")
    case .adobe, .creativeCloud, .crash, .pipeline, .memory, .icons, .simulator: return true
    }
  }

  static func wallpaperRoot(_ path: String) -> Bool {
    path.range(
      of: #"^/private/var/folders/[A-Za-z0-9_+-]{2}/[A-Za-z0-9_+-]+/T/com\.apple\.idleassetsd\z"#,
      options: .regularExpression) != nil
  }

  // Resolve the rule again from the live absolute path, never from a caller-supplied root.
  static func rule(for path: String, modified: Int, now: Int) -> Self? {
    for rule in allCases where path.hasPrefix(rule.rawValue + "/") {
      var base = rule.rawValue
      if rule == .wallpaper {
        base = "/" + path.split(separator: "/").prefix(7).joined(separator: "/")
        guard wallpaperRoot(base) else { continue }
      }
      if rule.matches(
        relative: String(path.dropFirst(base.count + 1)), modified: modified, now: now)
      {
        return rule
      }
    }
    return nil
  }

  // Foundation shortens /private/var to /var for existing files. Use the
  // physical spelling for fixed system roots and for the post-approval check.
  static func physical(_ url: URL) -> String? {
    guard let path = realpath(url.path, nil) else { return nil }
    defer { free(path) }
    return String(validatingUTF8: path)
  }

  static func noProcesses(_ names: String, arguments: Bool = false) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = [arguments ? "-if" : "-ix", names]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return false }
    process.waitUntilExit()
    return process.terminationReason == .exit && process.terminationStatus == 1
  }

}
