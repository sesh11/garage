import SwiftUI

struct CodexModePicker: View {
  @EnvironmentObject var store: Store
  var projectDefault = false
  @State private var open = false
  @State private var confirmFullAccess = false

  private var mode: CodexMode {
    projectDefault ? store.project.defaultCodexMode ?? .ask : store.project.codexMode
  }
  private func select(_ value: CodexMode?) {
    if projectDefault {
      store.project.defaultCodexMode = value
    } else {
      store.draft.codexMode = value
    }
    open = false
  }

  var body: some View {
    Button {
      open.toggle()
    } label: {
      HStack(spacing: 5) {
        Image(systemName: mode == .fullAccess ? "exclamationmark.triangle.fill" : "lock.shield")
        Text(mode.title).fontWeight(.medium)
        Image(systemName: "chevron.up.chevron.down").font(.caption2)
      }
      .foregroundStyle(mode == .fullAccess ? Color.orange : ink)
      .padding(.horizontal, 8).padding(.vertical, 5)
      .background((mode == .fullAccess ? Color.orange : ink).opacity(0.09), in: Capsule())
    }
    .buttonStyle(.plain).fixedSize().accessibilityLabel("Codex permissions, " + mode.title)
    .help(mode.explanation)
    .popover(isPresented: $open, arrowEdge: .bottom) {
      VStack(alignment: .leading, spacing: 4) {
        Text(projectDefault ? "Project default" : "Codex permissions").font(.headline)
          .padding(.horizontal, 8).padding(.vertical, 5)
        ForEach(CodexMode.allCases) { option in
          Button {
            if option == .fullAccess { confirmFullAccess = true } else { select(option) }
          } label: {
            HStack(alignment: .top, spacing: 8) {
              Image(systemName: "checkmark").foregroundStyle(ink).opacity(mode == option ? 1 : 0)
              VStack(alignment: .leading, spacing: 3) {
                Text(option.title).fontWeight(.medium)
                  .foregroundStyle(option == .fullAccess ? Color.orange : .primary)
                Text(option.explanation).font(.callout).foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              Spacer(minLength: 0)
            }.multilineTextAlignment(.leading).padding(8).contentShape(Rectangle())
              .background(mode == option ? ink.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8))
          }.buttonStyle(.plain)
        }
        if !projectDefault {
          Divider()
          Button("Use project default · " + (store.project.defaultCodexMode ?? .ask).title) {
            select(nil)
          }.buttonStyle(.link).padding(8).disabled(store.draft.codexMode == nil)
        }
      }.padding(10).frame(width: 355)
        .alert("Allow full access?", isPresented: $confirmFullAccess) {
          Button("Cancel", role: .cancel) {}
          Button("Allow full access", role: .destructive) { select(.fullAccess) }
        } message: {
          Text(CodexMode.fullAccess.explanation + (projectDefault
            ? " This applies to all chats using this project's default." : " This applies to future runs in this chat."))
        }
    }
  }
}

struct CodexApprovalCard: View {
  let approval: CodexApproval
  let decide: (ApprovalChoice) -> Void
  @State private var saving: ApprovalChoice?

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      ScrollView {
        Text(verbatim: approval.detail).font(.callout.monospaced()).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading).padding(9)
      }.frame(height: 96).background(canvas, in: RoundedRectangle(cornerRadius: 8))
      Text("Approval may allow access outside the sandbox. Session grants end with this run.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 7) {
        if approval.choices.contains(.cancel) || approval.choices.contains(where: \.persistent) {
          Menu {
            ForEach(approval.choices.filter { $0.persistent || $0 == .cancel }) { choice in
              Button(choice.rawValue) {
                if choice.persistent { saving = choice } else { decide(choice) }
              }
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("More approval options")
        }
        Spacer(minLength: 0)
        if approval.choices.contains(.decline) {
          Button("Decline") { decide(.decline) }
        }
        if approval.choices.contains(.session) {
          Button("Approve for this session") { decide(.session) }
        }
        if let primary = approval.choices.first(where: { $0 == .once || $0 == .turn }) {
          Button(primary.rawValue) { decide(primary) }.buttonStyle(Primary())
        }
      }.controlSize(.small)
    }
    .alert("Save a rule for future Codex sessions?", isPresented: Binding(
      get: { saving != nil }, set: { if !$0 { saving = nil } }), presenting: saving
    ) { choice in
      Button("Cancel", role: .cancel) {}
      Button(choice.rawValue) { decide(choice) }
    } message: { choice in
      Text(verbatim: approval.ruleDescription(choice))
    }
  }
}

#if GARAGE_DEV || UI_CHECK
struct OfflineApprovalExample: View {
  @State private var choice: ApprovalChoice?
  private let example = CodexApproval(
    request: 1, method: "item/commandExecution/requestApproval",
    params: ["command": "swift test", "reason": "Run the local test suite."],
    patch: nil, cwd: "Sample worktree")!

  var body: some View {
    SettingsBox {
      Label("Try an approval", systemImage: "hand.raised").font(.headline)
      Text("Offline example. No command runs and no permissions are saved.")
        .foregroundStyle(.secondary)
      if let choice {
        Label(choice.rawValue, systemImage: "checkmark.circle").foregroundStyle(ink)
        Button("Reset example") { self.choice = nil }
      } else {
        CodexApprovalCard(approval: example) { choice = $0 }
      }
    }
  }
}
#endif

struct IssuePolicySettings: View {
  @EnvironmentObject var store: Store
  @State private var policy: IssuePolicy?
  @State private var error: String?
  @State private var loading = false
  @State private var confirm = false

  private func load(_ mode: String? = nil) async {
    guard !loading else { return }
    loading = true
    defer { loading = false }
    #if GARAGE_DEV || UI_CHECK
    policy = IssuePolicy(mode: mode ?? "ask", grants: [])
    #else
    var query = Query("issuePolicy", store.project)
    query.issueMode = mode
    let response = await store.run(query)
    policy = response.issuePolicy
    error = response.error
    #endif
  }

  var body: some View {
    Caption("Issue approvals")
    SettingsBox {
      if let policy {
        Picker("New proposals", selection: Binding(
          get: { policy.mode },
          set: { mode in
            if mode == "full-access" { confirm = true }
            else { Task { await load(mode) } }
          }
        )) {
          Text("Ask every time").tag("ask")
          Text("Auto").tag("auto")
          Text("Full access").tag("full-access")
        }.disabled(loading)
        Text(policy.mode == "auto" ? "Automatically approve owner submissions."
          : policy.mode == "full-access" ? "Approve all new proposals, including public GitHub issues."
          : "Review new proposals individually unless a session grant applies.")
        #if GARAGE_DEV || UI_CHECK
        Text("Offline example. Changing this menu has no effect on the running service.")
          .foregroundStyle(.secondary)
        #else
        Text("Changing modes clears session approvals. The service restores its default on restart.")
          .foregroundStyle(.secondary)
        if !policy.grants.isEmpty {
          ForEach(policy.grants, id: \.self) { grant in
            Text(verbatim: grant.filter { !$0.isEmpty }.joined(separator: " · "))
          }
          Button("Clear session approvals") { Task { await load(policy.mode) } }.disabled(loading)
        }
        #endif
      }
      if let error {
        Text(error).foregroundStyle(.orange)
        Button("Retry") { Task { await load() } }.disabled(loading)
      }
      if loading { ProgressView().controlSize(.small) }
    }
    .task { await load() }
    .alert("Approve all new proposals?", isPresented: $confirm) {
      Button("Cancel", role: .cancel) {}
      Button("Allow all", role: .destructive) { Task { await load("full-access") } }
    } message: {
      #if GARAGE_DEV || UI_CHECK
      Text("This example stays offline. In a live project, public GitHub issues could start paid work.")
      #else
      Text("Public GitHub issues could start paid work in " + store.project.displayName + ".")
      #endif
    }
  }
}
