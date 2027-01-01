import SwiftUI

@main struct TestMain {
  @MainActor static func main() {
    _ = NSApplication.shared
    precondition(AppIdentity.directory == "Garage for Mac Dev" && AppIdentity.keychain == "com.sesh11.GarageMac.dev.connectors")
    let store = Store()
    let view = NSHostingView(rootView: Workspace().environmentObject(store).tint(ink))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1240, height: 810), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = view
    window.orderFront(nil)
    exercise(store, view)
    withExtendedLifetime(window) {}
  }
}
@MainActor func exercise(_ store: Store, _ view: NSView) {
  let destination = URL(fileURLWithPath: CommandLine.arguments[1])
  func capture(_ name: String, _ view: NSView = view) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
    view.layoutSubtreeIfNeeded()
    guard
      let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else { fatalError("Missing window") }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try! bitmap.representation(using: .png, properties: [:])!.write(
      to: destination.appendingPathComponent(name + ".png"))
  }
  store.scan = Response(codex: true, claude: true)
  store.ready = true
  store.loaded = true
  store.refreshed = Date()
  func waitFor(_ predicate: () -> Bool) {
    let until = Date().addingTimeInterval(10)
    while !predicate() && Date() < until {
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
    }
    precondition(predicate(), "Codex fixture timed out")
  }
  func send(_ text: String) -> CodexSession {
    store.draft.text = text
    let turn = store.project.makeTurn()
    store.submit(Review(project: store.project, turn: turn, operation: "send"))
    return store.sessions[turn.id]!
  }
  if !store.available {
    var p = Project(name: "garage", repo: "example/garage", path: "/tmp/garage-python")
    p.notes = [
      Note(
        title: "Project checks",
        body: "uv run ruff check .\nuv run ruff format --check .\nuv run mypy\nuv run pytest -q",
        pinned: true)
    ]
    p.newRequest()
    let a = Record(
      item: "item_fixture",
      text:
        "Plan every request, and run trusted requests without approval\n\nPlan every request before work starts.\n\n## Flow\n1. A request arrives.\n2. Check the sender.\n3. Show the plan.\n4. Save the plan.",
      issue: 40, state: "running", author: "cli", created: 100, status: "finished",
      pr: "https://github.com/example/garage/pull/41", prState: "open",
      summary: "Updated the planner and added tests covering the review flow.",
      audit: ["Saved for review"])
    var b = a
    b.text = "Planner: turn any feature description into a task graph"
    b.issue = 38
    b.prState = "merged"
    b.item = "item_two"
    p.reconcile([a, b])
    var other = Project(name: "Field notes", path: "/tmp/notes")
    other.thread.customTitle = "Interview outline"
    other.thread.draft.text = "Outline a set of questions"
    other.newRequest()
    other.thread.draft.text = "Review the draft"
    store.library = Library(projects: [p, other], selected: p.id)
    store.draft.codexMode = .auto
    capture("start")
    let session = send("Check the worktree 🚀")
    waitFor { session.pending.count == 1 }
    precondition(session.response == "Checking files 🚀" && session.output.contains("Planner.swift"))
    capture("approval")
    let first = session.pending[0].id
    store.open(p.threads[1].id)
    session.decide(first, choice: .session)
    waitFor { session.pending.count == 1 }
    session.decide(first, choice: .session)
    precondition(session.pending.count == 1)
    precondition(session.pending[0].choices == [.once, .decline])
    session.decide(session.pending[0].id, choice: .session)
    precondition(session.pending.count == 1)
    session.decide(session.pending[0].id, choice: .decline)
    waitFor { session.pending.first?.title == "Approve file changes?" }
    session.decide(session.pending[0].id, choice: .session)
    waitFor { session.pending.first?.title == "Grant additional access?" }
    session.decide(session.pending[0].id, choice: .session)
    waitFor { session.closed }
    precondition(store.project.threads[0].turns.last?.summary == "Finished 🚀")
    precondition(store.project.threads[0].turns.last?.state == "finished")
    store.draft.text = "Please verify the changes with local tests."
    store.draft.previous.insert(p.threads[1].turns[0].id)
    store.project.switchTo(.claude)
  } else {
    precondition(store.draft.text == "Please verify the changes with local tests.")
    precondition(store.project.makeTurn().payload.contains("uv run mypy"))
    precondition(store.draft.agent == .claude)
    precondition(store.project.makeTurn().payload.contains("Updated the planner"))
    precondition(store.library.projects.last?.threads.count == 2)
    capture("reopen")
    store.open(store.project.threads[0].id)
    precondition(store.project.resumeCodex && store.project.makeTurn().codex?.thread == "native-42")
    precondition(store.project.codexMode == .auto)
    store.draft.codexMode = .autoReview
    store.draft.continueBranch = false
    precondition(store.project.makeTurn().codex == nil)
    store.draft.continueBranch = true
    capture("resume")
    let session = send("Continue")
    waitFor { session.response == "Resumed" }
    session.interrupt()
    waitFor { session.closed }
    precondition(store.project.thread.turns.last?.state == "interrupted")
    try! Data().write(to: destination.appendingPathComponent("unsafe"))
    let unsafe = send("Must not start")
    waitFor { unsafe.closed }
    precondition(store.project.thread.turns.last?.warning?.contains("No turn sent") == true)
    print(
      "Passed streaming, scoped approvals, relaunch, native resume, interruption and unsafe policy rejection"
    )
    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 792, height: 598), styleMask: [.borderless],
      backing: .buffered, defer: false)
    store.scan.githubConfigured = true
    store.scan.devinConfigured = true
    let content = NSHostingView(rootView: Connections().environmentObject(store))
    sheet.contentView = content
    sheet.orderFront(nil)
    for page in ["workspace", "runtime", "workflow", "github", "devin", "new"] {
      store.settingsPage = page
      capture(page, content)
    }
    let create = NSHostingView(rootView: ProjectEditor(request: .create).environmentObject(store))
    sheet.contentView = create
    sheet.setContentSize(create.fittingSize)
    capture("create", create)
    withExtendedLifetime(sheet) {}
  }

}
