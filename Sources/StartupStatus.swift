import Foundation

extension ServiceInfo {
  enum Evidence {
    case definition, override, restricted, incomplete, unknown
  }
  // Read only top-level state, never nested process state, arguments or environment.
  static func runtime(_ output: String) -> Bool? {
    let lines = output.components(separatedBy: .newlines)
    let values = lines.compactMap { line -> String? in
      guard line.hasPrefix("\tstate = ") || line.hasPrefix("state = ") else { return nil }
      return String(line.dropFirst(line.hasPrefix("\t") ? 9 : 8))
    }
    guard values.count == 1 else { return nil }
    switch values[0] {
    case "running": return true
    case "not running", "waiting", "exited": return false
    default: return nil
    }
  }

  static func status(_ label: String, system: Bool) -> (runtime: Bool?, exit: Int?) {
    guard LaunchAgent.validLabel(label) else { return (nil, nil) }
    let domain = system ? "system" : LaunchAgent.domain
    let response = command("/bin/launchctl", ["print", domain + "/" + label])
    guard response.0 else { return (nil, nil) }
    return (runtime(response.1), ServicePresentation.failure(response.1))
  }

  static func restricted(label: String, system: Bool, overrides: [String: Bool]?,
    readable: Bool, runtime: Bool?, exit: Int?, path: String) -> Self {
    let disabled = overrides?[label]
    let kind = system ? "System background service" : "User background service"
    return Self(label: label, name: ServicePresentation.name(label, fallback: label),
      detail: ServicePresentation.detail(label, kind: kind),
      allowed: disabled == false, editable: false, system: system, known: disabled != nil,
      running: runtime == true, lastExit: exit, registrationPath: path, indirect: true,
      evidence: readable ? .incomplete : .restricted, runtimeKnown: runtime != nil)
  }

  var policyText: String {
    if !known { return localized("Unknown") }
    if evidence == .definition && !allowed { return localized("Disabled by default") }
    return localized(allowed ? "Enabled" : "Disabled")
  }
  var statusText: String {
    var parts = [policyText]
    if runtimeKnown { parts.append(localized(running ? "Running" : "Not running")) }
    switch evidence {
    case .restricted: parts.append(localized("Restricted definition"))
    case .incomplete: parts.append(localized("Incomplete definition"))
    default: break
    }
    if !editable && !vendorManaged && system && evidence != .restricted && evidence != .incomplete {
      parts.append(localized("System Settings only"))
    }
    return parts.joined(separator: " · ")
  }
  var guidance: String {
    let path = localized("System Settings → General → Login Items & Extensions")
    let detail = label == "com.oracle.oss.mysql.mysqld" && !editable
      ? localized("MySQL requires a verified system executable for direct control.") : ""
    return [name, label, statusText, detail, path].filter { !$0.isEmpty }.joined(separator: "\n")
  }
}
