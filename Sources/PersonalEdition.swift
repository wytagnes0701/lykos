import SwiftUI

enum PersonalEdition {
  // Presentation only. The clients independently validate the path and the XPC peer.
  static let active = HelperIdentity.peer(HelperIdentity.host, HelperIdentity.label) == nil
  static var explanation: String {
    localized("Personal Edition uses local signing. Fan control and the Clean helper require a Developer ID build in Applications. Regular cleaning and sensor readings remain available.")
  }
}

struct PersonalServiceNotice: View {
  let service: String
  @State private var showing = false

  var body: some View {
    Button { showing = true } label: {
      Label("Personal Edition", systemImage: "lock.fill")
    }
    .help(PersonalEdition.explanation)
    .alert(service + " · Personal Edition", isPresented: $showing) {
      Button(localized("OK"), role: .cancel) {}
    } message: { Text(PersonalEdition.explanation) }
  }
}
