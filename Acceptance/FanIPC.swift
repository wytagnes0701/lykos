import Foundation

// Exercise the wire protocol on a private anonymous XPC connection. No service
// registration, production Mach service, privileged process, or hardware I/O.
private final class Fixture: NSObject, NSXPCListenerDelegate, FanProtocol {
  private let queue = DispatchQueue(label: "FanIPC.fixture")
  private var dropFirst: Set<FanOperation> = [.boost, .prepareRemoval]
  private var automatic = true
  private lazy var lease = FanLease(owned: false, record: { _ in true }, read: { [unowned self] in
    FanReading(automatic: self.automatic, maximum: 4500, target: self.automatic ? 1700 : 4500)
  }, force: { [unowned self] rpm in
    self.automatic = false
    return rpm == 4500
  }, restore: { [unowned self] in
    self.automatic = true
    return true
  })

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    connection.exportedInterface = NSXPCInterface(with: FanProtocol.self)
    connection.exportedObject = self
    connection.resume()
    return true
  }

  func request(_ operation: Int, withReply reply: @escaping (Int) -> Void) {
    let connection = NSXPCConnection.current()
    queue.async { [self] in
      let op = FanOperation(rawValue: operation)
      let result = op.map { lease.respond(to: $0) } ?? .denied
      if let op, dropFirst.remove(op) != nil {
        // The operation committed, but the client never receives its reply.
        connection!.invalidate()
        return
      }
      reply(result.rawValue)
    }
  }
}

@main struct TestFanIPC {
  static func main() async {
    let server = Fixture()
    let listener = NSXPCListener.anonymous()
    listener.delegate = server
    listener.resume()
    defer {
      listener.invalidate()
      withExtendedLifetime(server) {}
    }
    let sequence: [(FanOperation, FanReply)] = [
      (.status, .automatic), (.boost, .interrupted), (.status, .boosted),
      (.boost, .busy), (.restore, .automatic), (.boost, .boosted),
      (.prepareRemoval, .interrupted), (.boost, .draining), (.prepareRemoval, .prepared)
    ]
    for (op, expected) in sequence {
      let start = ContinuousClock.now
      let result = await op.send(on: NSXPCConnection(listenerEndpoint: listener.endpoint))
      precondition(result == expected && start.duration(to: .now) < .seconds(4),
        "Unexpected or delayed reply for \(op): \(result)")
    }
    print("PASS — private XPC dropped boost reply, reconnection, restore and removal drain with simulated hardware")
  }
}
