import Combine
import Foundation

typealias RPC = [String: Any]

@MainActor final class CodexSession: ObservableObject {
  @Published private(set) var status = "Preparing worktree"
  @Published private(set) var events = [String]()
  @Published private(set) var output = ""
  @Published private(set) var response = ""
  @Published private(set) var pending = [CodexApproval]()
  @Published private(set) var stopping = false
  private(set) var closed = false
  let mode: CodexMode
  private let process = Process()
  private let input = Pipe()
  private let writer = DispatchQueue(label: "garage.codex.write")
  private let project: UUID
  private let workspace: String
  private let payload: String
  private var instructions: String
  private let reviewFile: String
  private(set) var managed = false
  private let previous: CodexReference?
  private var cwd = ""
  private var model: String?
  private var threadID: String?
  private var turnID: String?
  private var messageID: String?
  private var edits = [String: String]()
  private var next = 0
  private var calls = [Int: String]()
  private var interruptSent = false

  // The caller must durably save the thread identity before the first turn.
  var checkpoint: ((CodexReference) -> Bool)?
  var onApproval: ((Bool) -> Void)?
  var onEnd: ((String, String?) -> Void)?

  init(project: UUID, turn: Turn) {
    self.project = project
    mode = turn.codexMode ?? .ask
    previous = turn.codex
    workspace =
      turn.codex?.workspace
      ?? turn.id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    payload = turn.payload
    reviewFile = ".garage-review-" + turn.id.uuidString.replacingOccurrences(of: "-", with: "").lowercased() + ".json"
    let root = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    instructions = Self.projectInstructions(path: turn.path, root: root)
  }

  nonisolated static func projectInstructions(path: String, root: URL) -> String {
    if !path.isEmpty, URL(fileURLWithPath: path).resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path,
      FileManager.default.fileExists(atPath: root.appendingPathComponent("release.py").path) {
      return """
        This is GarageMac itself. Follow AGENTS.md. Work in the supplied worktree on its existing branch.
        For requested app changes you may commit your own changes locally and run ./release.py preview.
        Only on explicit user request to promote Garage Dev to production, run ./release.py promote.
        These scripts may update the shared GarageMac checkout and app bundles. Never push, create branches,
        open pull requests, quit production yourself, or deploy a different revision.
        """
    }
    return "Work in the supplied Git worktree only. Keep edits on the existing branch. Do not commit, push, create branches or open pull requests."
  }

  func launch(_ prepared: Response, home: String = Bridge.home) {
    guard !closed else { return }
    guard let path = prepared.executable, let tree = prepared.worktree else {
      finish("failed", prepared.error ?? "Garage could not prepare Codex.")
      return
    }
    managed = prepared.managed == true
    if managed {
      instructions = """
        Garage manages this GitHub worktree. Work only in the supplied directory on the current branch.
        Run the relevant checks and review the diff. Do not run the global workflow CLI, stage, push,
        open a PR, merge, promote or deploy. Garage handles publication after this turn.
        Check hosting and CI configuration before publication. If a branch push or PR would trigger a production
        deployment or automatic merge, keep the changes local and report the trigger.
        For successful implementation tasks only, write \(reviewFile) at the worktree root as your final edit,
        with JSON {"title":"short public commit subject","files":["relative/path"],"tests":"passed"}.
        List only your own changed files, including deletions. Never include secrets, chat data or build output.
        Skip this file if tests fail, the request is read-only or the user wants local changes only.
        For GarageMac previews that need a clean checkout, you may commit your own tested files before running
        GarageMac/release.py preview. In that case use an empty files array for already committed work.
        """
    }
    cwd = tree
    model = prepared.model
    status = "Connecting to Codex"
    let channel = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["app-server", "--listen", "stdio://"]
    process.currentDirectoryURL = URL(fileURLWithPath: tree)
    process.environment = [
      "HOME": home, "PATH": Bridge.search, "USER": NSUserName(),
      "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8", "GIT_TERMINAL_PROMPT": "0",
    ]
    process.standardInput = input
    process.standardOutput = channel
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch {
      finish("failed", "Cannot start Codex. Check its installation.")
      return
    }
    let source = channel.fileHandleForReading
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      var buffer = Data()
      while true {
        let chunk = source.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        while let split = buffer.firstIndex(of: 10) {
          let line = Data(buffer[..<split])
          buffer.removeSubrange(...split)
          if !line.isEmpty { DispatchQueue.main.sync { self?.receive(line) } }
        }
        if buffer.count > 32 * 1024 * 1024 { break }
      }
      DispatchQueue.main.sync { self?.lost() }
    }
    call(
      "initialize",
      ["clientInfo": ["name": "garage_mac", "version": AppIdentity.version], "capabilities": NSNull()])
  }

  private func write(_ json: RPC) {
    guard !closed, var data = try? JSONSerialization.data(withJSONObject: json) else { return }
    data.append(10)
    let bytes = data
    let handle = input.fileHandleForWriting
    writer.async { [weak self] in
      do { try handle.write(contentsOf: bytes) } catch { Task { @MainActor in self?.lost() } }
    }
  }
  private func call(_ method: String, _ params: RPC) {
    next += 1
    let id = next
    calls[id] = method
    write(["method": method, "params": params, "id": id])
    DispatchQueue.main.asyncAfter(deadline: .now() + (method == "turn/interrupt" ? 10 : 40)) {
      [weak self] in
      guard let self, self.calls[id] != nil else { return }
      self.lost()
    }
  }
  private func lost() {
    finish(
      "disconnected",
      "Codex stopped responding. Check the worktree and Codex sign-in before continuing. No automatic retry."
    )
  }
  private func finish(_ state: String, _ warning: String? = nil) {
    guard !closed else { return }
    closed = true
    calls.removeAll()
    pending = []
    let handle = input.fileHandleForWriting
    writer.async { try? handle.close() }
    let child = process
    DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
      if child.isRunning { child.terminate() }
    }
    onEnd?(state, warning)
  }
  func interrupt() {
    guard !closed, !stopping else { return }
    stopping = true
    status = "Interrupting Codex"
    if threadID == nil {
      finish("interrupted")
      return
    }
    sendInterrupt()
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
      if self?.closed == false { self?.lost() }
    }
  }
  private func sendInterrupt() {
    guard stopping, !interruptSent, let threadID, let turnID else { return }
    interruptSent = true
    call("turn/interrupt", ["threadId": threadID, "turnId": turnID])
  }
  private func receive(_ data: Data) {
    guard !closed else { return }
    guard let json = try? JSONSerialization.jsonObject(with: data) as? RPC else {
      lost()
      return
    }
    if let method = json["method"] as? String {
      let params = json["params"] as? RPC ?? [:]
      if let id = json["id"] { request(id, method, params) } else { event(method, params) }
      return
    }
    guard let id = json["id"] as? Int, let method = calls.removeValue(forKey: id) else { return }
    guard let result = json["result"] as? RPC else {
      let error = (json["error"] as? RPC)?["message"] as? String ?? "Invalid response"
      finish(
        method == "turn/interrupt" ? "disconnected" : "failed",
        "Codex \(method) failed. " + String(error.prefix(500)))
      return
    }
    switch method {
    case "initialize":
      write(["method": "initialized", "params": RPC()])
      var config: RPC = [
        "cwd": cwd, "sandbox": mode.sandbox, "approvalPolicy": mode.policy,
        "approvalsReviewer": mode.reviewer,
        "config": ["sandbox_workspace_write.network_access": false],
        "developerInstructions": instructions,
      ]
      if let model { config["model"] = model }
      if let previous {
        status = "Resuming Codex conversation"
        config["threadId"] = previous.thread
        config["excludeTurns"] = true
        call("thread/resume", config)
      } else {
        call("thread/start", config)
      }
    case "thread/start", "thread/resume":
      guard let id = (result["thread"] as? RPC)?["id"] as? String, !id.isEmpty,
        previous == nil || previous?.thread == id,
        let directory = result["cwd"] as? String,
        URL(fileURLWithPath: directory).resolvingSymlinksInPath().path
          == URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path,
        mode.confirmed(by: result)
      else {
        finish(
          "failed",
          "Codex did not confirm the expected thread, folder, sandbox and selected permissions. No turn sent."
        )
        return
      }
      guard checkpoint?(CodexReference(thread: id, workspace: workspace, project: project)) == true
      else {
        finish("failed", "Could not save the Codex conversation. No turn sent.")
        return
      }
      threadID = id
      status = "Waiting for Codex"
      call(
        "turn/start",
        ["threadId": id, "input": [["type": "text", "text": payload, "text_elements": []] as RPC]])
    case "turn/start":
      guard let id = (result["turn"] as? RPC)?["id"] as? String, turnID == nil || turnID == id
      else {
        lost()
        return
      }
      turnID = id
      sendInterrupt()
    default: break  // An interrupt acknowledgement alone does not mean the turn stopped.
    }
  }

  private func log(_ text: String) {
    events.append(String(text.prefix(1000)))
    if events.count > 100 { events.removeFirst() }
  }
  private func event(_ method: String, _ p: RPC) {
    guard let threadID, p["threadId"] as? String == threadID else { return }
    if method == "serverRequest/resolved", let id = p["requestId"] {
      if let i = pending.firstIndex(where: { ($0.request as? NSObject)?.isEqual(id) == true }) {
        pending.remove(at: i)
        onApproval?(!pending.isEmpty)
      }
      return
    }
    let turn = p["turn"] as? RPC
    let id = (p["turnId"] ?? turn?["id"]) as? String
    if method == "turn/started", turnID == nil {
      turnID = id
      sendInterrupt()
    }
    guard let turnID, id == turnID else { return }
    let delta = p["delta"] as? String ?? ""
    switch method {
    case "turn/started": if !stopping { status = "Working" }
    case "item/agentMessage/delta":
      if let key = p["itemId"] as? String {
        if key != messageID {
          response = ""
          messageID = key
        }
        response += delta
      }
    case "item/commandExecution/outputDelta":
      output = String((output + delta).suffix(4096))
    case "turn/plan/updated":
      if let steps = p["plan"] as? [RPC],
        let step = steps.first(where: { $0["status"] as? String == "inProgress" })?["step"]
          as? String
      {
        log(step)
        status = step
      }
    case "item/started", "item/completed":
      guard let item = p["item"] as? RPC, let key = item["id"] as? String else { return }
      let done = method == "item/completed"
      switch item["type"] as? String {
      case "commandExecution":
        if done {
          let code = (item["exitCode"] as? Int).map { " · exit \($0)" } ?? ""
          log((item["status"] as? String ?? "Command ended") + code)
          if let text = item["aggregatedOutput"] as? String, !text.isEmpty {
            output = String(text.suffix(4096))
          }
        } else {
          status = "Running command"
          output = ""
          log("$ " + (item["command"] as? String ?? "Shell command"))
        }
      case "fileChange":
        let changes = item["changes"] as? [RPC] ?? []
        edits[key] = changes.compactMap { c in
          guard let name = c["path"] as? String, let patch = c["diff"] as? String else {
            return nil
          }
          return name + "\n" + patch
        }.joined(separator: "\n")
        status = "Editing files"
        log(
          (done ? "File changes · " : "Editing · ")
            + changes.compactMap { $0["path"] as? String }.joined(separator: ", "))
      case "agentMessage":
        if done, let text = item["text"] as? String {
          response = text
          messageID = key
          if item["phase"] as? String == "commentary" { log(text) }
        } else if !done {
          status = "Writing"
          messageID = key
          response = ""
        }
      case "mcpToolCall": if !done { log("Tool · " + (item["tool"] as? String ?? "MCP")) }
      case "webSearch": if !done { log("Searching the web") }
      default: break
      }
      if done && !stopping { status = "Working" }
    case "turn/completed":
      switch turn?["status"] as? String {
      case "completed": finish("finished")
      case "interrupted": finish("interrupted")
      default:
        finish(
          "failed",
          (turn?["error"] as? RPC)?["message"] as? String ?? "Codex could not complete this turn.")
      }
    default: break
    }
  }
  private func request(_ id: Any, _ method: String, _ p: RPC) {
    let permissions = method == "item/permissions/requestApproval"
    guard permissions || method == "item/commandExecution/requestApproval"
      || method == "item/fileChange/requestApproval" else {
      write(["id": id, "error": ["code": -32601, "message": "Unsupported by Garage"] as RPC])
      log("Unsupported request declined · " + method)
      return
    }
    guard !pending.contains(where: { ($0.request as? NSObject)?.isEqual(id) == true }) else { return }
    guard mode.policy != "never", !stopping, let threadID, let turnID,
      p["threadId"] as? String == threadID, p["turnId"] as? String == turnID,
      let approval = CodexApproval(request: id, method: method, params: p,
        patch: edits[p["itemId"] as? String ?? ""], cwd: cwd)
    else {
      let refusal: RPC = permissions ? ["permissions": RPC()] : ["decision": "decline"]
      write(["id": id, "result": refusal])
      log("Declined an unexpected approval request")
      return
    }
    pending.append(approval)
    onApproval?(true)
  }

  func decide(_ id: UUID, choice: ApprovalChoice) {
    guard !closed, !stopping, let first = pending.first, first.id == id,
      let reply = first.reply(choice) else { return }
    pending.removeFirst()
    write(["id": first.request, "result": reply])
    log("Decision · " + choice.rawValue)
    onApproval?(!pending.isEmpty)
  }
}
