import Foundation

private final class Fixture: NSObject, NSXPCListenerDelegate, CleanProtocol {
  let ticket: CleanTicket
  init(_ ticket: CleanTicket) { self.ticket = ticket }
  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
    c.exportedInterface = NSXPCInterface(with: CleanProtocol.self)
    c.exportedObject = self
    c.resume()
    return true
  }
  func inventory(withReply reply: @escaping (Data) -> Void) {
    reply(try! JSONEncoder().encode([ticket]))
  }
  func remove(_ token: String, withReply reply: @escaping (Bool) -> Void) {
    if token == "interrupt" { NSXPCConnection.current()?.invalidate(); return }
    reply(token == ticket.token.uuidString)
  }
}

@main struct TestCleanIPC {
  static func main() async throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: SystemClean.physical(fm.temporaryDirectory)!, isDirectory: true)
      .appendingPathComponent("CleanFixture-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("actual")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data([1]).write(to: folder.appendingPathComponent("one"))
    let alias = root.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
    precondition(CleanRecord.children(folder.path) == [folder.path + "/one"])
    precondition(CleanRecord.children(alias.path) == nil)
    let sub = folder.appendingPathComponent("child")
    try fm.createDirectory(at: sub, withIntermediateDirectories: false)
    precondition(CleanRecord.children(alias.path + "/child") == nil)
    var s = stat()
    s.st_mode = S_IFREG | 0o600
    s.st_size = 10
    s.st_nlink = 1
    let path = "/Library/Developer/CoreSimulator/Caches/a/cache"
    let entry = CleanEntry(path, s)!
    let ticket = entry.ticket
    precondition(ticket.allowed)
    for rejected in ["/etc/hosts", "/Library/Caches/../test.tmp", "/private/var/log/example.log",
                     "/Library/Caches/com.apple.TCC/a.tmp", "/Library/Caches/a/b/c/d/e/f.tmp"] {
      precondition(!CleanEntry(rejected, s)!.ticket.allowed)
    }
    s.st_nlink = 2
    precondition(CleanEntry(path, s) == nil)
    s.st_nlink = 1
    s.st_uid = 502
    precondition(CleanEntry(path, s) == nil)
    s.st_uid = 0
    s.st_mode = S_IFLNK
    precondition(CleanEntry(path, s) == nil)
    let now = ContinuousClock.now
    var catalog = CleanCatalog()
    let records = [CleanRecord(ticket: ticket, entries: [entry])]
    catalog.replace(records, uid: 501, now: now)
    let key = ticket.token.uuidString
    precondition(catalog.take(key, uid: 502) == nil)
    precondition(catalog.take(path, uid: 501) == nil)
    precondition(catalog.take(key, uid: 501)?.ticket == ticket)
    precondition(catalog.take(key, uid: 501) == nil)
    catalog.replace(records, uid: 501, now: now)
    precondition(catalog.take(key, uid: 501, now: now.advanced(by: .seconds(1800))) == nil)
    catalog.replace([], uid: 501)
    precondition(catalog.take(key, uid: 501) == nil)
    let server = Fixture(ticket)
    let listener = NSXPCListener.anonymous()
    listener.delegate = server
    listener.resume()
    defer { listener.invalidate(); withExtendedLifetime(server) {} }
    func channel() -> NSXPCConnection { NSXPCConnection(listenerEndpoint: listener.endpoint) }
    let data: Data? = await CleanIPC.call(channel()) { $0.inventory(withReply: $1) }
    let decoded = try JSONDecoder().decode([CleanTicket].self, from: data!)
    precondition(decoded == [ticket])
    for (token, expected) in [(key, true as Bool?), (path, false), ("interrupt", nil)] {
      let result: Bool? = await CleanIPC.call(channel(), timeout: 3) { $0.remove(token, withReply: $1) }
      precondition(result == expected)
    }
    print("PASS — Clean XPC inventory, token isolation, expiry, reuse, invalidation and interruption")
  }
}
