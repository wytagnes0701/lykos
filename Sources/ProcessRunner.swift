import Foundation

// Preserve the function value used by Updates as well as direct calls.
func command(_ path: String, _ args: [String]) -> (Bool, String) {
  ProcessRunner.current.run(path, args).commandResult
}

struct ProcessRunner: Sendable {
  // Scope overrides to a caller, without replacing a process-wide executor.
  @TaskLocal static var current = ProcessRunner()
  typealias Transport = @Sendable (Process, FileHandle, Int?) throws -> ProcessEvidence
  private let transport: Transport

  init(transport: @escaping Transport = { try execute($0, $1, $2) }) {
    self.transport = transport
  }

  func run(_ path: String, _ args: [String]) -> ProcessEvidence {
    if DryRun.active && !Self.readOnly(path, args) {
      return ProcessEvidence(.launchFailed(DryRun.banner), complete: false)
    }
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = pipe
    do {
      return try transport(p, pipe.fileHandleForReading, Self.terminationDelay(path, args))
    } catch {
      return ProcessEvidence(.launchFailed(error.localizedDescription))
    }
  }

  // Unknown commands and shell wrappers fail closed. Never manufacture success
  // for a blocked safety probe or pretend an external action completed.
  static func readOnly(_ path: String, _ args: [String]) -> Bool {
    switch path {
    case "/bin/launchctl": return ["print", "print-disabled", "list", "blame"].contains(args.first ?? "")
    case "/usr/bin/codesign": return args.starts(with: ["--verify", "--strict"]) && args.last?.hasPrefix("/") == true
      && args.dropFirst(2).dropLast().allSatisfy { $0 == "--deep" || $0.hasPrefix("-R=") }
    case "/usr/bin/hdiutil": return args == ["info", "-plist"]
    case "/usr/sbin/diskutil": return args.starts(with: ["info", "-plist"])
    case "/usr/bin/pmset": return args.first == "-g"
    case "/usr/bin/xcrun": return args == ["simctl", "runtime", "list", "-j"]
    case "/usr/bin/plutil": return args.starts(with: ["-lint", "--"])
    case "/usr/bin/sfltool": return args == ["dumpbtm"]
    case "/usr/bin/csrutil": return args == ["status"]
    case "/sbin/ifconfig": return args == ["awdl0"]
    case SessionMode.smc: return args == ["fans"]
    case "/bin/ps", "/usr/bin/pgrep", "/usr/bin/top", "/usr/bin/mdfind": return true
    case "/usr/bin/nettop":
      return args == ["-P","-L","1","-n","-x","-t","external","-J","bytes_in,bytes_out"]
        || args == ["-L","1","-n","-x","-t","loopback","-J","interface,bytes_in,bytes_out"]
    case "/usr/sbin/lsof": return !args.contains(where: { $0.hasPrefix("-D") })
    default: return false
    }
  }

  private static func terminationDelay(_ path: String, _ args: [String]) -> Int? {
    if path == "/usr/bin/sfltool" { return 30 }
    if path == SessionMode.smc || path == "/sbin/ifconfig" || path == "/usr/bin/nettop"
      || (path == "/usr/sbin/diskutil" && args == ["info", "-plist", "/"]) {
      return 6
    }
    return nil
  }

  private static func execute(_ p: Process, _ reader: FileHandle, _ delay: Int?) throws -> ProcessEvidence {
    try p.run()
    if let delay {
      // A termination request is not proof of a timeout. Preserve the actual exit status.
      DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(delay)) {
        if p.isRunning { p.terminate() }
      }
    }
    let data = reader.readDataToEndOfFile()
    p.waitUntilExit()
    let status = p.terminationStatus
    return ProcessEvidence(p.terminationReason == .exit ? .exit(status) : .signal(status), output: data)
  }
}

private extension ProcessEvidence {
  var commandResult: (Bool, String) {
    if case .launchFailed(let message) = termination { return (false, message) }
    return (
      complete && termination.status == 0,
      String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }
}
