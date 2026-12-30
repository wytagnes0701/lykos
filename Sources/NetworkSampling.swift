import AppKit
import SystemConfiguration

// Match only the client side of a configured loopback proxy. Neither endpoint
// nor the process identifier is copied into the persistent traffic archive.
struct ProxyFlow: Hashable {
  let process, socket: String

  static func ports(_ settings: [String: Any]) -> Set<Int> {
    var result = Set<Int>()
    for scheme in ["HTTP", "HTTPS", "SOCKS", "FTP"] {
      guard (settings[scheme + "Enable"] as? NSNumber)?.intValue == 1,
        let host = settings[scheme + "Proxy"] as? String,
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()),
        let port = settings[scheme + "Port"] as? Int, (1...65535).contains(port)
      else { continue }
      result.insert(port)
    }
    return result
  }

  static func parse(_ text: String, ports: Set<Int>) -> [Self: ProcessBytes] {
    var result = [Self: ProcessBytes]()
    var process: String?
    for line in text.split(separator: "\n") {
      var fields = line.split(separator: ",", omittingEmptySubsequences: false)
      if fields.last == "" { fields.removeLast() }
      guard fields.count >= 4 else { process = nil; continue }
      let upload = fields.removeLast(), download = fields.removeLast(), link = fields.removeLast()
      let name = fields.joined(separator: ",")
      if link.isEmpty && !name.contains("<->") {
        process = name.split(separator: ".").last.flatMap { Int32($0) } == nil ? nil : name
        continue
      }
      guard let process, link == "lo0", name.hasPrefix("tcp"),
        let edge = name.range(of: "<->"), let down = UInt64(download), let up = UInt64(upload)
      else { continue }
      let peer = String(name[edge.upperBound...])
      let prefix = ["127.0.0.1:", "::1.", "[::1]:"].first { peer.hasPrefix($0) }
      guard let prefix, let port = Int(peer.dropFirst(prefix.count)), ports.contains(port) else { continue }
      result[Self(process: process, socket: name)] = ProcessBytes(down: down, up: up)
    }
    return result
  }
}

struct NetworkSnapshot {
  var counters = [String: ProcessBytes]()
  var births = [String: TimeInterval]()
  var flows = [ProxyFlow: ProcessBytes]()
  var incomplete = false

  static func read() -> Self {
    let began = Date().timeIntervalSince1970
    let external = command("/usr/bin/nettop", ["-P","-L","1","-n","-x","-t","external","-J","bytes_in,bytes_out"])
    let ports = ProxyFlow.ports(SCDynamicStoreCopyProxies(nil) as? [String: Any] ?? [:])
    var result = Self()
    result.counters = external.0 ? Transfer.counters(external.1) : [:]
    result.incomplete = result.counters.isEmpty
    if !ports.isEmpty {
      let local = command("/usr/bin/nettop", ["-L","1","-n","-x","-t","loopback","-J","interface,bytes_in,bytes_out"])
      if local.0 { result.flows = ProxyFlow.parse(local.1, ports: ports) }
      else { result.incomplete = true }
    }
    for key in Set(result.counters.keys).union(result.flows.keys.map(\.process)) {
      guard let pid = key.split(separator: ".").last.flatMap({ Int($0) }),
        let birth = SystemFootprints.started(pid), birth > 0, birth <= began else { continue }
      result.births[key] = birth
    }
    return result
  }

  func changes(from old: Self, excluding: Int32?, resolve: (Int32, TimeInterval, String) -> (String, String?)?) -> NetworkChanges {
    var result = NetworkChanges()
    var proxy = [String: Transfer]()
    for (flow, bytes) in flows {
      guard let baseline = old.flows[flow], let birth = births[flow.process],
        let change = bytes.processDelta(from: baseline, oldBirth: old.births[flow.process], newBirth: birth),
        change.sum > 0 else { continue }
      proxy[flow.process, default: Transfer()] = proxy[flow.process, default: Transfer()] + change
    }
    for key in Set(counters.keys).union(proxy.keys) {
      guard let dot = key.lastIndex(of: "."), let pid = Int32(key[key.index(after: dot)...]),
        pid > 0, pid != excluding else { continue }
      let direct = old.counters[key].flatMap {
        counters[key]?.processDelta(from: $0, oldBirth: old.births[key], newBirth: births[key])
      }
      let relayed = proxy[key] ?? Transfer()
      let total = (direct ?? Transfer()) + relayed
      guard total.sum > 0 else { continue }
      let fallback = String(key[..<dot]).trimmingCharacters(in: .whitespacesAndNewlines)
      guard let birth = births[key], let (name, path) = resolve(pid, birth, fallback), !name.isEmpty
      else { result.missing = true; continue }
      result.names[key] = name
      result.paths[name] = path
      result.apps[name, default: Transfer()] = result.apps[name, default: Transfer()] + total
      if relayed.sum > 0 {
        result.proxy[name, default: Transfer()] = result.proxy[name, default: Transfer()] + relayed
      }
    }
    return result
  }

  static func owner(_ pid: Int32, _ birth: TimeInterval, _ fallback: String) -> (String, String?)? {
    func executable(_ id: Int32) -> String? {
      var buffer = [CChar](repeating: 0, count: 4096)
      return trafficExecutable(id, &buffer, 4096) != 0 ? String(cString: buffer) : nil
    }
    let path = executable(pid)
    let owner = responsibleApp(pid)
    let parent = owner > 1 && owner != pid ? executable(owner).flatMap(Transfer.appBundle) : nil
    guard SystemFootprints.started(Int(pid)) == birth else { return nil }
    let bundle = Transfer.owner(executable: path, responsible: parent)
    let tool = path.flatMap { Proc.standaloneName(($0 as NSString).lastPathComponent) }
    return (bundle?.deletingPathExtension().lastPathComponent ?? tool ?? fallback, bundle?.path ?? path)
  }
}

struct NetworkChanges {
  var apps = [String: Transfer](), proxy = [String: Transfer]()
  var paths = [String: String](), names = [String: String]()
  var missing = false
}

// Serialize subprocesses even when a panel is closed and immediately reopened.
actor NetworkSampler {
  func sample(previous: NetworkSnapshot?, excluding: Int32?, cached: Set<String>, visible: Bool)
    -> (NetworkSnapshot, NetworkChanges, Traffic, Double, [String: NSImage]) {
    let next = NetworkSnapshot.read()
    let device = traffic()
    let timestamp = ProcessInfo.processInfo.systemUptime
    let changes = previous.map { next.changes(from: $0, excluding: excluding, resolve: NetworkSnapshot.owner) } ?? NetworkChanges()
    var images = [String: NSImage]()
    if visible {
      for (name, path) in changes.paths where !cached.contains(name) {
        images[name] = NSWorkspace.shared.icon(forFile: path)
        if images.count >= 8 { break }
      }
    }
    return (next, changes, device, timestamp, images)
  }
}
