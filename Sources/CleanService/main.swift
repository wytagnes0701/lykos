import Foundation

guard geteuid() == 0, let peer = HelperIdentity.peer(CleanTicket.label, HelperIdentity.host)
else { exit(1) }
umask(0o077)

func authorized(_ uid: uid_t) -> Bool {
  var s = stat()
  return uid != 0 && stat("/dev/console", &s) == 0 && s.st_uid == uid
    && cleanAdmin(uid) == 1
}

// Serialized on the main queue. A rescan, restart or expiry invalidates all earlier reviews.
var catalog = CleanCatalog()
final class Session: NSObject, CleanProtocol {
  private let lock = NSLock()
  private var closed = false
  func close() { lock.withLock { closed = true } }
  var active: Bool { !lock.withLock { closed } && authorized(uid) }
  let uid: uid_t
  init(_ uid: uid_t) { self.uid = uid }
  func inventory(withReply reply: @escaping (Data) -> Void) {
    DispatchQueue.main.async {
      guard self.active else { reply(Data()); return }
      let records = CleanRecord.inventory()
      guard self.active, let data = try? JSONEncoder().encode(records.map(\.ticket))
      else { reply(Data()); return }
      catalog.replace(records, uid: self.uid)
      reply(data)
    }
  }
  func remove(_ ticket: String, withReply reply: @escaping (Bool) -> Void) {
    DispatchQueue.main.async {
      guard self.active, let record = catalog.take(ticket, uid: self.uid)
      else { reply(false); return }
      reply(record.remove { self.active })
    }
  }
}

final class Listener: NSObject, NSXPCListenerDelegate {
  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
    guard authorized(c.effectiveUserIdentifier) else { return false }
    c.exportedInterface = NSXPCInterface(with: CleanProtocol.self)
    let session = Session(c.effectiveUserIdentifier)
    c.exportedObject = session
    c.invalidationHandler = { session.close() }
    c.interruptionHandler = { session.close() }
    c.resume()
    return true
  }
}
let delegate = Listener()
let listener = NSXPCListener(machServiceName: CleanTicket.label)
listener.setConnectionCodeSigningRequirement(peer)
listener.delegate = delegate
listener.resume()
dispatchMain()
