import SwiftUI

// Keep the final decision bound to the reviewed identities and deletion modes.
struct CleanupApproval: Equatable {
  let reviewed: [Store.ReviewedTarget]
  let permanent: Set<String>
  let system: Set<String>
  let runtimes: Set<UUID>
  var count: Int { permanent.union(system).count + runtimes.count }
  var required: Bool { count > 0 }
  func permits(_ current: Self, acknowledged: Bool, exclusions: [String]) -> Bool {
    guard required, acknowledged, self == current else { return false }
    return reviewed.allSatisfy { !Exclusions.covers($0.path, in: exclusions) }
  }
}

struct Confirmation: View {
  @ObservedObject var store: Store
  @Binding var visible: Bool
  var permanent: Set<String> = []
  private var runtimes: [SimulatorRuntime] { store.chosen.compactMap(\.runtime) }
  @State private var dataAcknowledged = false
  private var sensitiveData: Bool {
    store.chosen.contains { $0.group == "Related data" && !$0.recommendedForUninstall(exclusions: []) }
  }
  @State private var runtimeAcknowledged = false
  @State private var orphanAcknowledged = false
  private var hasOrphans: Bool { store.chosen.contains { $0.group == OrphanService.group } }
  @State private var systemAcknowledged = false
  private var hasSystem: Bool { store.chosen.contains(where: \.systemCleanup) }
  private var hasTools: Bool { store.chosen.contains { $0.group == InstalledTools.group } }
  @State private var acknowledged = false
  @State private var quit = false
  @State private var pending: CleanupApproval?
  @State private var changed = false
  @State private var submitting = false

  private var approval: CleanupApproval {
    CleanupApproval(reviewed: store.chosen.map(Store.ReviewedTarget.init), permanent: permanent,
      system: Set(store.chosen.filter(\.systemCleanup).map(\.id)), runtimes: Set(runtimes.map(\.identifier)))
  }
  private var ready: Bool {
    !submitting && !store.removing && !store.chosen.isEmpty && !store.hasProtectedSelection
      && (!sensitiveData || dataAcknowledged) && (!hasOrphans || orphanAcknowledged)
      && (!hasSystem || systemAcknowledged) && (!(hasTools || !permanent.isEmpty) || acknowledged)
      && (runtimes.isEmpty || runtimeAcknowledged)
  }

  private func submit(_ plan: CleanupApproval) {
    guard ready, plan == approval,
      !plan.required || plan.permits(approval, acknowledged: ready, exclusions: Exclusions.paths)
    else { changed = true; return }
    submitting = true
    let allowTools = hasTools && acknowledged
    let allowSystem = hasSystem && systemAcknowledged
    let allowOrphans = hasOrphans && orphanAcknowledged
    Task { [quit] in
      await store.remove(quit: quit, permanent: plan.permanent, confirmHomebrew: allowTools,
        confirmedRuntimes: plan.runtimes, reviewed: plan.reviewed, confirmSystem: allowSystem,
        confirmOrphans: allowOrphans)
      submitting = false
      visible = false
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      if DryRun.active {
        Button(DryRun.title("Review")) { _ = store.previewRemoval(permanent); visible = false }
        Button(localized("Cancel")) { visible = false }.keyboardShortcut(.cancelAction)
      } else {
      if approval.required {
        Label(localized("Permanent deletion bypasses Trash and cannot be undone."),
          systemImage: "exclamationmark.triangle.fill")
          .foregroundStyle(.red).font(.headline).fixedSize(horizontal: false, vertical: true)
      }
      if sensitiveData {
        Toggle("I reviewed the selected settings, startup items and personal data to move to Trash.",
          isOn: $dataAcknowledged)
      }
      if !runtimes.isEmpty {
        Text("Review cleanup").font(.title2.bold())
        Text(
          "Xcode permanently removes these simulator runtimes. Devices that need them will be unavailable until you reinstall them."
        ).fixedSize(horizontal: false, vertical: true)
        Toggle(
          "Permanently remove "
            + runtimes.map { $0.title + " (" + $0.build + ")" }.joined(separator: ", "),
          isOn: $runtimeAcknowledged
        )
        .fixedSize(horizontal: false, vertical: true)
      } else if hasSystem {
        Text("Review system cleanup").font(.title2.bold())
      } else if hasTools {
        Text("Uninstall selected items?").font(.title2.bold())
        Text(
          "Homebrew permanently uninstalls the listed tools and may remove unused dependencies. Other selected items move to Trash."
        ).fixedSize(horizontal: false, vertical: true)
        Toggle(
          "I understand that Homebrew removal cannot be undone from Trash.", isOn: $acknowledged)
      } else {
        Text(
          permanent.isEmpty
            ? (store.chosen.count == 1
              ? localized("Move this item to Trash?")
              : localized("Move {value} items to Trash?", String(store.chosen.count)))
            : localized("Permanently delete {value} cache items?", String(permanent.count))
        ).font(.title2.bold())
        Text(
          localized(
            permanent.isEmpty
              ? "Folders include all contents. Quit affected apps first. Related data can include personal files. Space is reclaimed only after you empty the Trash."
              : "Folders include all contents. Review each action below. Quit affected apps first."
          )
        ).fixedSize(horizontal: false, vertical: true)
      }
      if hasOrphans {
        Toggle("Move the listed orphaned service files to Trash for all users. macOS may ask for approval.",
          isOn: $orphanAcknowledged).fixedSize(horizontal: false, vertical: true)
      }
      if hasSystem {
        Toggle(localized("I confirm permanent removal of system items and their contents."),
          isOn: $systemAcknowledged).fixedSize(horizontal: false, vertical: true)
      }
      if !permanent.isEmpty {
        Toggle(
          localized("I understand that permanently deleted items cannot be restored from Trash."),
          isOn: $acknowledged)
      }
      if store.chosen.contains(where: { $0.group == "Applications" }) {
        Toggle("Ask selected apps to quit first. Apps that stay open will be skipped.", isOn: $quit)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(store.chosen) { item in
            if let runtime = item.runtime {
              Text("Remove permanently through Xcode · " + runtime.title).foregroundStyle(.red)
                .font(.caption)
            } else if item.systemCleanup {
              Text(item.cleanTicket == nil ? "Delete permanently · Administrator approval" : "Delete permanently · Clean helper").foregroundStyle(.red).font(.caption)
            } else if hasSystem || !permanent.isEmpty || !runtimes.isEmpty {
              Text(localized(permanent.contains(item.id) ? "Delete permanently" : "Move to Trash"))
                .foregroundStyle(permanent.contains(item.id) ? Color.red : Color.secondary).font(
                  .caption)
            }
            if item.group == InstalledTools.group {
              Text("Homebrew · " + item.name).fontWeight(.semibold)
            }
            Text(item.id).textSelection(.enabled)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        Spacer()
        Button(localized("Cancel")) { visible = false }.keyboardShortcut(.cancelAction)
        Button(
          hasTools
            ? "Uninstall"
            : localized(
              !hasSystem && permanent.isEmpty && runtimes.isEmpty ? "Move to Trash" : "Confirm cleanup"),
          role: .destructive
        ) {
          guard ready else { return }
          let plan = approval
          if plan.required { pending = plan } else { submit(plan) }
        }.disabled(!ready)
      }
      }
    }.disabled(store.removing).interactiveDismissDisabled(store.removing).overlay {
      if store.removing {
        VStack(spacing: 12) {
          if let path = store.cleaningPath {
            Text(localized("Cleaning your caches")).font(.headline)
            Text(verbatim: path).lineLimit(1).truncationMode(.middle).frame(maxWidth: 340)
          }
          ProgressView(value: Double(store.removalProgress), total: Double(max(1, store.removalTotal)))
            .frame(width: 220)
          Text("\(store.removalProgress) / \(store.removalTotal)").monospacedDigit()
          Button(localized(store.stoppingRemoval ? "Finishing current task…" : "Stop after current task")) {
            store.stopAfterCurrentRemoval()
          }.disabled(store.stoppingRemoval).keyboardShortcut(.cancelAction)
        }.padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
      }
    }.padding(24).frame(width: 580, height: (runtimes.isEmpty ? 380 : 510) + (hasSystem ? 72 : 0) + (hasOrphans ? 64 : 0) + (approval.required ? 56 : 0))
      .alert(localized("Confirm permanent deletion · {value}", String(pending?.count ?? 0)),
        isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
        presenting: pending) { plan in
          Button(localized("Cancel"), role: .cancel) { pending = nil }.keyboardShortcut(.defaultAction)
          Button(localized("Delete permanently"), role: .destructive) { submit(plan) }
        } message: { _ in
          Text(localized("Permanent deletion bypasses Trash and cannot be undone."))
        }
      .alert(localized("Selection or protection changed. Review again."), isPresented: $changed) {
        Button(localized("OK")) { visible = false }
      }
  }
}
