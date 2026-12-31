import Foundation

/// Stored on the draft and copied into the reviewed turn, including when a thread resumes.
enum CodexMode: String, Codable, CaseIterable, Identifiable {
  case ask, readOnly, auto, autoReview, never, fullAccess

  var id: String { rawValue }
  var title: String {
    switch self {
    case .ask: "Ask for approval"
    case .readOnly: "Read-only"
    case .auto: "Auto"
    case .autoReview: "Approve for me"
    case .never: "Never ask"
    case .fullAccess: "Full access"
    }
  }
  var explanation: String {
    switch self {
    case .ask: "Ask before untrusted commands. Trusted commands and workspace edits can run automatically."
    case .readOnly: "Allow reads. Ask before going beyond the read-only sandbox."
    case .auto: "Allow edits and commands in this worktree. Ask for network or additional file access."
    case .autoReview: "Allow workspace edits and commands. Let Codex review eligible requests for more access."
    case .never: "Stay in the workspace sandbox. Deny requests for additional access without prompting."
    case .fullAccess: "Disable the sandbox and approval prompts. Commands can access your files, credentials and network."
    }
  }
  var sandbox: String {
    switch self {
    case .readOnly: "read-only"
    case .fullAccess: "danger-full-access"
    default: "workspace-write"
    }
  }
  var policy: String {
    switch self {
    case .ask: "untrusted"
    case .never, .fullAccess: "never"
    default: "on-request"
    }
  }
  var reviewer: String { self == .autoReview ? "auto_review" : "user" }

  func confirmed(by result: RPC) -> Bool {
    guard result["approvalPolicy"] as? String == policy,
      result["approvalsReviewer"] as? String == reviewer,
      let sandbox = result["sandbox"] as? RPC, let type = sandbox["type"] as? String
    else { return false }
    if self == .fullAccess { return type == "dangerFullAccess" }
    guard type == (self == .readOnly ? "readOnly" : "workspaceWrite"),
      sandbox["networkAccess"] as? Bool == false else { return false }
    if let roots = sandbox["writableRoots"] { return (roots as? [String])?.isEmpty == true }
    return true
  }
}

enum ApprovalChoice: String, Identifiable {
  case once = "Approve once"
  case turn = "Approve for this turn"
  case session = "Approve for this session"
  case decline = "Decline"
  case cancel = "Cancel turn"
  case prefix = "Always allow this prefix"
  case allowHost = "Always allow this host"
  case denyHost = "Always deny this host"

  var id: String { rawValue }
  var persistent: Bool { self == .prefix || self == .allowHost || self == .denyHost }
}

struct CodexApproval: Identifiable {
  let id = UUID()
  let request: Any
  let title, detail: String
  private let replies: [ApprovalChoice: RPC]
  let choices: [ApprovalChoice]

  func reply(_ choice: ApprovalChoice) -> RPC? { replies[choice] }

  init?(request: Any, method: String, params p: RPC, patch: String?, cwd: String) {
    self.request = request
    var lines = [String]()
    var options = [(ApprovalChoice, RPC)]()
    let offered = p["availableDecisions"] as? [Any]
    if let raw = p["availableDecisions"], !(raw is NSNull), offered == nil { return nil }
    func add(_ choice: ApprovalChoice, _ decision: Any) {
      if let offered, !offered.contains(where: { ($0 as? NSObject)?.isEqual(decision) == true }) {
        return
      }
      options.append((choice, ["decision": decision]))
    }
    switch method {
    case "item/permissions/requestApproval":
      guard let permissions = p["permissions"] as? RPC, !permissions.isEmpty,
        JSONSerialization.isValidJSONObject(permissions),
        let data = try? JSONSerialization.data(withJSONObject: permissions, options: [.prettyPrinted, .sortedKeys])
      else { return nil }
      title = "Grant additional access?"
      lines.append(String(decoding: data, as: UTF8.self))
      options = [
        (.turn, ["permissions": permissions, "scope": "turn"]),
        (.session, ["permissions": permissions, "scope": "session"]),
        (.decline, ["permissions": RPC()]),
      ]
    case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
      let command = method == "item/commandExecution/requestApproval"
      let kind = p["kind"] as? String ?? "command"
      guard kind == "command" || kind == "humanCommand" else { return nil }
      if command, let network = p["networkApprovalContext"] as? RPC {
        guard let host = network["host"] as? String, !host.isEmpty,
          let proto = network["protocol"] as? String, !proto.isEmpty else { return nil }
        title = "Allow network access?"
        lines.append(proto + " · " + host + ((network["port"] as? Int).map { ":\($0)" } ?? ""))
        if let text = p["command"] as? String { lines.append(text) }
      } else {
        guard let action = command ? p["command"] as? String : patch, !action.isEmpty else { return nil }
        title = command ? "Approve command?" : "Approve file changes?"
        lines.append(action)
      }
      if let root = p["grantRoot"] as? String { lines.append("Requested write access · " + root) }
      if let permissions = p["additionalPermissions"] as? RPC,
        let data = try? JSONSerialization.data(withJSONObject: permissions, options: [.prettyPrinted, .sortedKeys]) {
        lines.append(String(decoding: data, as: UTF8.self))
      }
      add(.once, "accept")
      add(.session, "acceptForSession")
      add(.decline, "decline")
      add(.cancel, "cancel")
      if command, let prefix = p["proposedExecpolicyAmendment"] as? [String],
        !prefix.isEmpty, prefix.allSatisfy({ !$0.isEmpty }) {
        add(.prefix, ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": prefix]])
      }
      if command, let rules = p["proposedNetworkPolicyAmendments"] as? [RPC],
        let host = (p["networkApprovalContext"] as? RPC)?["host"] as? String {
        for action in ["allow", "deny"] {
          if let rule = rules.first(where: { $0["host"] as? String == host && $0["action"] as? String == action }) {
            add(action == "allow" ? .allowHost : .denyHost,
              ["applyNetworkPolicyAmendment": ["network_policy_amendment": rule]])
          }
        }
      }
    default: return nil
    }
    guard !options.isEmpty else { return nil }
    lines.append(p["cwd"] as? String ?? cwd)
    if let reason = p["reason"] as? String { lines.append(reason) }
    detail = lines.joined(separator: "\n\n")
    choices = options.map { $0.0 }
    replies = Dictionary(uniqueKeysWithValues: options)
  }

  func ruleDescription(_ choice: ApprovalChoice) -> String {
    guard choice.persistent, let reply = replies[choice],
      let data = try? JSONSerialization.data(withJSONObject: reply["decision"] as Any, options: [.sortedKeys])
    else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
}
