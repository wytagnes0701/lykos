import Foundation

// Only the opt-in minute totals are durable. Never persist PIDs, addresses,
// samples from closed intervals, or the identities used to validate idle rows.
struct TrafficArchive {
  let directory: URL
  var file: URL { directory.appendingPathComponent("traffic-v1.plist") }
  static let local = Self(directory: home.appendingPathComponent(
    "Library/Application Support/local.burrow.Cleaner.Next/Network"))
  private static let limit = 32 * 1024 * 1024
  private func validate() throws {
    guard Catalog.directory(directory), let owner = try fm.attributesOfItem(
      atPath: directory.path)[.ownerAccountID] as? NSNumber, owner.uint32Value == getuid()
    else { throw CocoaError(.fileReadNoPermission) }
  }
  private func exists() throws -> Bool {
    var info = stat()
    guard lstat(file.path, &info) == 0 else {
      if errno == ENOENT { return false }
      throw CocoaError(.fileReadNoPermission)
    }
    try validate()
    guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == getuid()
    else { throw CocoaError(.fileReadNoPermission) }
    return true
  }
  func load(now: TimeInterval) throws -> [TrafficBucket]? {
    guard try exists() else { return nil }
    guard let size = try fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber,
      size.intValue <= Self.limit else { throw CocoaError(.fileReadTooLarge) }
    let rows = try PropertyListDecoder().decode([TrafficBucket].self, from: Data(contentsOf: file))
    var previous = -Double.infinity
    return try rows.filter { row in
      guard row.start.isFinite, row.start > previous, row.start.truncatingRemainder(dividingBy: 60) == 0,
        row.apps.allSatisfy({ name, value in
          !name.isEmpty && value.down >= 0 && value.up >= 0 && value.sum.isFinite && value.sum <= Double(UInt64.max)
        }) else { throw CocoaError(.fileReadCorruptFile) }
      if let proxy = row.accounting?.proxy {
        for (name, bytes) in proxy {
          guard let total = row.apps[name], bytes.down >= 0, bytes.up >= 0,
            bytes.down <= total.down, bytes.up <= total.up else { throw CocoaError(.fileReadCorruptFile) }
        }
      }
      if let bytes = row.accounting?.measured {
        guard bytes.down >= 0, bytes.up >= 0, bytes.sum.isFinite, bytes.sum <= Double(UInt64.max)
        else { throw CocoaError(.fileReadCorruptFile) }
      }
      previous = row.start
      return row.start >= now - TrafficBucket.spans.last! && row.start <= now
    }
  }
  func save(_ rows: [TrafficBucket]) throws {
    try DryRun.requireLive()
    try fm.createDirectory(at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try validate()
    _ = try exists()
    let data = try PropertyListEncoder().encode(rows)
    guard data.count <= Self.limit else { throw CocoaError(.fileWriteOutOfSpace) }
    try data.write(to: file, options: .atomic)
  }
  func reset() throws {
    try DryRun.requireLive()
    if try exists() { try fm.removeItem(at: file) }
  }
}
