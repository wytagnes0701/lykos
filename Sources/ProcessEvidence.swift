import Foundation

// Raw observations only. A merged pipe cannot identify which stream wrote a byte.
struct ProcessEvidence {
  enum Termination: Equatable {
    case exit(Int32), signal(Int32), launchFailed(String), cancelled, timedOut

    var status: Int32? {
      switch self {
      case .exit(let code), .signal(let code): return code
      case .launchFailed, .cancelled, .timedOut: return nil
      }
    }
  }

  let termination: Termination
  let output: Data
  let diagnostics: Data
  let complete: Bool

  init(_ termination: Termination, output: Data = Data(), diagnostics: Data = Data(),
       complete: Bool = true) {
    self.termination = termination
    self.output = output
    self.diagnostics = diagnostics
    self.complete = complete
  }
}

#if TESTING
// Compare the historical probe predicates offline. These are not deletion permissions.
enum SafetyValidator {
  enum Probe: CaseIterable {
    case cleanRules, simulator, repairs, ai, cleanService, noProcesses, gradle
  }
  enum Observation { case idle, busy, indeterminate }

  static func observe(_ probe: Probe, _ evidence: ProcessEvidence) -> Observation {
    guard evidence.complete else { return .indeterminate }
    let mergedEmpty = evidence.output.isEmpty && evidence.diagnostics.isEmpty
    let noMatch: Bool
    switch probe {
    case .cleanRules, .simulator, .repairs:
      noMatch = evidence.termination.status == 1 && mergedEmpty
    case .ai:
      noMatch = evidence.termination == .exit(1) && mergedEmpty
    case .cleanService:
      noMatch = evidence.termination == .exit(1) && evidence.diagnostics.isEmpty
    case .noProcesses:
      noMatch = evidence.termination == .exit(1)
    case .gradle:
      noMatch = evidence.termination.status == 1
    }
    if noMatch { return .idle }
    return evidence.termination == .exit(0) ? .busy : .indeterminate
  }

  static func legacyResult(_ probe: Probe, _ evidence: ProcessEvidence) -> Bool {
    let idle = observe(probe, evidence) == .idle
    return probe == .gradle ? !idle : idle
  }
}
#endif
