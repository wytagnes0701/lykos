import Foundation
import Security

// Separate the scanner's certificate-chain test from authorization for a move.
// Only inspect the file being reviewed. An app's embedded copy cannot vouch for it.
enum OrphanSignature {
  static let developerID: SecRequirement? = {
    let expression =
      "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    var requirement: SecRequirement?
    guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess
    else { return nil }
    return requirement
  }()

  static func verifiedCode(_ url: URL) -> SecStaticCode? {
    var code: SecStaticCode?
    guard let developerID,
      SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
      SecStaticCodeCheckValidity(code, [], developerID) == errSecSuccess
    else { return nil }
    return code
  }

  static func matches(_ url: URL, identifier: String, team: String) -> Bool {
    guard let code = verifiedCode(url) else { return false }
    return HelperIdentity.valid(code, HelperIdentity.requirement(identifier, team: team))
  }
}
