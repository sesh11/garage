import Foundation

struct Configuration: Decodable {
  let name, repo, path, base, agent: String
  let checks: [String]
  let github, devin, dispatch, triage: Bool
}
struct IssuePolicy: Decodable {
  let mode: String
  let grants: [[String]]
}
struct WorkflowSettings: Decodable {
  var owner, mode, repo, override: String
}
struct Response: Decodable {
  var workflowSettings: WorkflowSettings?
  var managed: Bool?
  var reviewURL: String?
  var issuePolicy: IssuePolicy?
  var error, warning, base, run, state, item, worktree, summary, tests, risk: String?
  var projects: [Configuration]?
  var items: [Record]?
  var ready, codex, claude: Bool?
  var title, content, executable, model: String?
  var githubConfigured, devinConfigured: Bool?
}
struct Query: Encodable {
  var op: String
  var name = "", repo = "", base = "", path = "", text = "", agent = "", id = ""
  var item: String?
  var issue: Int?
  var run: String?
  var connector: Connector?
  var credential: String?
  var resource, workspaceID: String?
  var issueMode: String?
  var approveSession: Bool?
  var workflow: Bool?
  var scope, workflowMode, workflowRepo: String?
  init(_ op: String, _ p: Project? = nil, _ turn: Turn? = nil) {
    self.op = op
    if let p {
      name = p.name
      repo = p.repo
      base = p.base
      path = p.path
    }
    if let t = turn {
      text = t.payload
      agent = t.agent?.rawValue ?? ""
      id = t.id.uuidString
      base = t.base
      path = t.path
      item = t.item
      issue = t.record?.issue
      run = t.run
      workspaceID = t.codex?.workspace
    }
  }
}

struct Bridge {
  static var home: String { NSHomeDirectory() }
  static var python: String { home + "/.local/share/uv/tools/garage/bin/python" }
  static var search: String {
    let nvm = home + "/.nvm/versions/node"
    let nodes = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? [])
      .filter { $0.hasPrefix("v") }.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
      .map { nvm + "/" + $0 + "/bin" }
    return
      ([home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + nodes + [
        "/usr/bin", "/bin", "/usr/sbin", "/sbin",
      ]).joined(separator: ":")
  }
  static func call(_ q: Query) async -> Response {
    #if GARAGE_DEV
    guard ["scan","sync","folder","preview"].contains(q.op),q.repo.isEmpty,q.agent != "devin" else {
      return Response(error:"Garage Dev is offline. Use the test fixtures for agent and connector checks.")
    }
    let isolatedHome = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent(AppIdentity.directory).path
    #else
    let isolatedHome = home
    #endif
    return await Task.detached(priority: .utility) {
      guard let script = Bundle.main.path(forResource: "garage_mac", ofType: "py"),
        FileManager.default.isExecutableFile(atPath: python)
      else {
        return Response(
          error: "Garage runtime missing. Install Garage with uv in ~/.local/share/uv/tools/garage."
        )
      }
      let task = Process()
      let input = Pipe()
      let output = Pipe()
      task.executableURL = URL(fileURLWithPath: python)
      task.arguments = ["-IB", script]
      task.environment = [
        "PATH": search, "HOME": isolatedHome, "USER": NSUserName(), "LANG": "en_US.UTF-8",
        "TMPDIR": NSTemporaryDirectory(), "GIT_TERMINAL_PROMPT": "0",
      ]
      task.currentDirectoryURL = URL(fileURLWithPath: home)
      task.standardInput = input
      task.standardOutput = output
      task.standardError = FileHandle.nullDevice
      do {
        let bytes = try JSONEncoder().encode(q)
        try task.run()
        let timer = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + (q.op.hasPrefix("workflow") || q.workflow == true ? 240 : 60), execute: timer)
        defer { timer.cancel() }
        try input.fileHandleForWriting.write(contentsOf: bytes)
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return try JSONDecoder().decode(Response.self, from: data)
      } catch {
        return Response(
          error:
            "No response from Garage. Check the installation and local records before retrying.")
      }
    }.value
  }
}
