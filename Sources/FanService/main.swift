import Foundation
import Security
import IOKit.pwr_mgt

guard geteuid() == 0, let peer = HelperIdentity.peer(HelperIdentity.label, HelperIdentity.host)
else { exit(1) }
umask(0o077)
let root = URL(fileURLWithPath: "/private/var/root", isDirectory: true)
let journal = root.appendingPathComponent(HelperIdentity.label + ".lease")
let tool = root.appendingPathComponent(HelperIdentity.label + ".smc")
let files = FileManager.default
func verified() -> Bool {
  var code: SecStaticCode?
  return SecStaticCodeCreateWithPath(tool as CFURL, [], &code) == errSecSuccess
    && code.map { HelperIdentity.valid($0, HelperIdentity.requirement("smc", team: "RP2S87B72W")) }
      == true
}
func stage() -> Bool {
  let fd = open(
    "/Applications/Stats.app/Contents/Resources/smc", O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
  )
  guard fd >= 0 else { return false }
  defer { close(fd) }
  var st = stat()
  guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0,
    st.st_size <= 16_777_216,
    let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(
      upToCount: Int(st.st_size)),
    data.count == st.st_size
  else { return false }
  do {
    try data.write(to: tool, options: .atomic)
    return chmod(tool.path, 0o500) == 0 && verified()
  } catch { return false }
}
enum Command {
  case read, manual, temperatures
  case maximum(Int)
  case automatic
  var args: [String] {
    switch self {
    case .temperatures: ["list", "-t"]
    case .read: ["fans"]
    case .manual: ["fan", "0", "-m", "1"]
    case .maximum(let value): ["fan", "0", "-v", String(value)]
    case .automatic: ["fan", "0", "-m", "0"]
    }
  }
  func call() -> String? {
    guard verified() else { return nil }
    let p = Process()
    p.executableURL = tool
    p.arguments = args
    p.environment = ["PATH": "/usr/bin:/bin", "HOME": root.path, "LC_ALL": "C"]
    p.currentDirectoryURL = root
    p.standardInput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    return HardwareOutput.collect(p, timeout: .seconds(4))
  }
}
func marked() -> Bool { files.fileExists(atPath: journal.path) }
func journalLease(_ start: Bool) -> Bool {
  if !start { return unlink(journal.path) == 0 }
  let fd = open(journal.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
  guard fd >= 0 else { return false }
  defer { close(fd) }
  if fsync(fd) != 0 {
    unlink(journal.path)
    return false
  }
  return true
}
let lease = FanLease(
  owned: marked(), record: journalLease,
  read: {
    guard marked() ? verified() : stage() else { return nil }
    return Command.read.call().flatMap(FanReading.parse)
  },
  force: { rpm in
    guard let sample = Command.read.call().flatMap(FanReading.parse),
      sample.automatic, sample.validRPM, rpm <= sample.maximum,
      rpm == sample.maximum || (rpm >= sample.target && rpm >= Int((sample.actual ?? 0).rounded())
        && Double(rpm) >= Double(sample.maximum) * 0.4) else { return false }
    return Command.manual.call() != nil && Command.maximum(rpm).call() != nil
  }, restore: { Command.automatic.call() != nil })
lease.temperatures = { Command.temperatures.call() }
lease.adjust = { Command.maximum($0).call() != nil }

// The daemon receives the power acknowledgement independently of the GUI.
var sleeping = false
var notificationPort: IONotificationPortRef?
var notifier: io_object_t = 0
var power: io_connect_t = 0
power = IORegisterForSystemPower(nil, &notificationPort, { _, _, message, argument in
  switch message {
  case 0xe0000280: // kIOMessageSystemWillSleep (IOMessage.h macros are unavailable in Swift)
    sleeping = true
    lease.suspend()
    IOAllowPowerChange(power, Int(bitPattern: argument))
  case 0xe0000270: // kIOMessageCanSystemSleep
    IOAllowPowerChange(power, Int(bitPattern: argument))
  case 0xe0000300: // kIOMessageSystemHasPoweredOn
    sleeping = false
  default: break
  }
}, &notifier)
if let notificationPort { IONotificationPortSetDispatchQueue(notificationPort, .main) }
func console(_ uid: uid_t) -> Bool {
  var info = stat()
  return uid != 0 && stat("/dev/console", &info) == 0 && info.st_uid == uid
}
final class Session: NSObject, FanProtocol {
  let id = UUID()
  private var ended = false
  func end() {
    DispatchQueue.main.async {
      self.ended = true
      lease.disconnect(self.id)
    }
  }
  let uid: uid_t
  init(_ uid: uid_t) { self.uid = uid }
  func request(_ operation: Int, withReply reply: @escaping (Int) -> Void) {
    DispatchQueue.main.async {
      guard !self.ended, console(self.uid), let action = FanOperation(rawValue: operation),
        (action != .supervisedCool && action != .supervisedMax) ||
          (!sleeping && power != 0 && notificationPort != nil) else {
        reply(FanReply.denied.rawValue)
        return
      }
      let result = lease.request(action, client: self.id)
      if !lease.owned { unlink(tool.path) }
      reply(result.rawValue)
    }
  }
}
final class Listener: NSObject, NSXPCListenerDelegate {
  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
    guard console(c.effectiveUserIdentifier) else { return false }
    c.exportedInterface = NSXPCInterface(with: FanProtocol.self)
    let session = Session(c.effectiveUserIdentifier)
    c.exportedObject = session
    c.interruptionHandler = { session.end() }
    c.invalidationHandler = { session.end() }
    c.resume()
    return true
  }
}
let delegate = Listener()
let listener = NSXPCListener(machServiceName: HelperIdentity.label)
listener.setConnectionCodeSigningRequirement(peer)
listener.delegate = delegate
let timer = DispatchSource.makeTimerSource(queue: .main)
timer.schedule(deadline: .now(), repeating: 1)
timer.setEventHandler {
  if lease.owned {
    lease.watchdog()
    if !lease.owned { unlink(tool.path) }
  }
}
timer.resume()
listener.resume()
dispatchMain()
