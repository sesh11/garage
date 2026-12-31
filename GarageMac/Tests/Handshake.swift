// Isolated, disposable HOME. Stop at the persistence gate so turn/start cannot be sent.
import Foundation

@main struct Handshake {
  @MainActor static func main() {
    let root = CommandLine.arguments[1]
    precondition(
      root.hasPrefix(FileManager.default.currentDirectoryPath + "/build/probe.")
        && !root.contains(".."))
    var p = Project(name: "Temporary")
    if CommandLine.arguments.count > 3 {
      p.thread.draft.codexMode = CodexMode(rawValue: CommandLine.arguments[3])!
    }
    let session = CodexSession(project: p.id, turn: p.makeTurn())
    var passed = false
    session.checkpoint = { _ in
      passed = true
      return false
    }
    session.onEnd = { _, warning in print(warning ?? "") }
    session.launch(Response(worktree: root, executable: CommandLine.arguments[2]), home: root)
    let end = Date().addingTimeInterval(25)
    while !session.closed && Date() < end {
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    if !passed { exit(1) }
    print("Swift negotiated a local App Server thread. No model turn sent.")
  }
}
