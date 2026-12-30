import Foundation

// Only the service creates tickets. Neither method accepts a path or command.
@objc(BurrowCleanProtocol) protocol CleanProtocol {
  func inventory(withReply reply: @escaping (Data) -> Void)
  func remove(_ ticket: String, withReply reply: @escaping (Bool) -> Void)
}

struct CleanTicket: Codable, Equatable {
  static let label = HelperIdentity.host + ".CleanService"
  static let installer = "/macOS Install Data"
  let token: UUID
  let path: String
  let device: Int32
  let inode: UInt64
  let seconds, nanos: Int
  let bytes: Int64
  var allowed: Bool {
    guard bytes > 0, !path.utf8.contains(0), !SystemClean.protected(path) else { return false }
    if path == Self.installer { return seconds < Int(Date().timeIntervalSince1970) - 14 * 86400 }
    switch SystemClean.rule(for: path, modified: seconds, now: Int(Date().timeIntervalSince1970)) {
    case .library, .icons, .wallpaper, .simulator: return true
    default: return false
    }
  }
}

enum CleanIPC {
  static func call<T>(_ channel: NSXPCConnection, timeout: Double = 45,
    request: @escaping (CleanProtocol, @escaping (T) -> Void) -> Void
  ) async -> T? {
    await withCheckedContinuation { continuation in
      let lock = NSLock()
      var done = false
      func finish(_ value: T?) {
        guard lock.withLock({ if done { return false }; done = true; return true }) else { return }
        channel.invalidate()
        continuation.resume(returning: value)
      }
      channel.remoteObjectInterface = NSXPCInterface(with: CleanProtocol.self)
      channel.interruptionHandler = { finish(nil) }
      channel.invalidationHandler = { finish(nil) }
      channel.resume()
      guard let server = channel.remoteObjectProxyWithErrorHandler({ _ in finish(nil) })
        as? CleanProtocol else { finish(nil); return }
      request(server) { finish($0) }
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(nil) }
    }
  }
}
