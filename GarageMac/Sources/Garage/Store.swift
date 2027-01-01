import AppKit
import SwiftUI

struct Review: Identifiable {
  let id = UUID()
  let project: Project
  let turn: Turn
  let operation: String
}

@MainActor final class Store: ObservableObject {
  let disk: Disk
  @Published var library = Library() {
    didSet {
      guard writable else { return }
      do {
        try disk.save(library)
        saveError = nil
      } catch { saveError = "Could not save this workspace. Check disk space and permissions." }
    }
  }
  @Published var saveError: String?
  @Published var error: String?
  @Published var scan = Response()
  @Published var ready = false
  @Published var busy = false
  @Published var syncing = false
  @Published var loaded = false
  @Published var refreshed: Date?
  @Published var review: Review?
  @Published var projectEditor: ProjectEditorRequest?
  @Published var connections = false
  @Published var settingsPage = "workspace"
  @Published var catalog = ConnectorCatalog()
  @Published var folderMessage: String?
  @Published var catalogError: String?
  let vault: any CredentialVault = LoginKeychain()
  var githubAvailable: Bool { catalog.entry("github")?.hasKey == true || config?.github == true }
  func showConnectors() {
    settingsPage = "github"
    connections = true
  }
  func run(_ input: Query) async -> Response {
    var q = input
    let isCloud = q.agent == Harness.devin.rawValue && ["send", "preview"].contains(q.op)
    if isCloud || ["approve", "decline"].contains(q.op) {
      if let github = catalog.entry("github"), github.hasKey {
        if q.op == "preview" {
          q.connector = github
        } else {
          do { q.credential = try vault.get(github.account) } catch {
            return Response(error: error.localizedDescription)
          }
        }
      }
    }
    return await Bridge.call(q)
  }
  @Published var inspector = true
  @Published var search = ""
  @Published var filter = false
  @Published var editing: Note?
  @Published var focus = UUID()
  private var writable = false
  private var queued = false
  private var folderChecks: [UUID: UUID] = [:]
  var presentingSheet: Bool {
    review != nil || connections || editing != nil || projectEditor != nil || decisionError != nil
  }
  init() {
    #if UI_CHECK
      let root = URL(fileURLWithPath: CommandLine.arguments[1])
    #else
      let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    #endif
    disk = Disk(directory: root.appendingPathComponent(AppIdentity.directory))
    do { catalog = try ConnectorCatalog.read(disk.directory) } catch {
      catalogError = "Could not load connector settings. The original file is unchanged."
    }
    do {
      library = try disk.load()
      #if GARAGE_DEV
      if library.projects.isEmpty {
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        var sample = Project(name:"Garage Dev · Offline",path:folder.path,base:"develop-1.4")
        sample.notes = [Note(title:"Development workspace",body:"Use sample data here. Sending work, contacting connectors and background dispatch are disabled. Return to Garage to run Codex.",pinned:false)]
        library = Library(projects:[sample],selected:sample.id)
        try disk.save(library)
      }
      #endif
      writable = true
      library.recover()
    } catch { saveError = "Workspace could not be read. The original file is untouched." }
  }
  var project: Project {
    get { library.index.map { library.projects[$0] } ?? Project(name: "Garage") }
    set {
      if let i = library.index, library.projects[i].id == newValue.id {
        library.projects[i] = newValue
      }
    }
  }
  var config: Configuration? {
    scan.projects?.first { $0.repo == project.repo && $0.name == project.name }
  }
  var available: Bool { library.index != nil }
  var draft: Draft {
    get { project.thread.draft }
    set {
      var p = project
      p.thread.draft = newValue
      p.thread.updated = Date()
      project = p
    }
  }
  var recent: [Conversation] {
    project.threads.filter { !$0.turns.isEmpty || !$0.draft.text.isEmpty }.sorted {
      $0.updated > $1.updated
    }
  }
  func choose(_ id: UUID) {
    guard library.selected != id else { return }
    library.selected = id
    folderMessage = nil
    ready = false
    refreshed = nil
    search = ""
    filter = false
    refresh()
  }
  func open(_ id: UUID) {
    project.selected = id
    focus = UUID()
  }
  func newRequest() {
    project.newRequest()
    project.switchTo(catalog.preferred)
    search = ""
    filter = false
    focus = UUID()
  }

  func chooseFolder(useDefault: Bool = false) -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = "Choose Folder"
    let start =
      !useDefault && available && !project.path.isEmpty ? project.path : catalog.defaultFolder
    if !start.isEmpty { panel.directoryURL = URL(fileURLWithPath: start) }
    guard panel.runModal() == .OK else { return nil }
    return panel.url?.resolvingSymlinksInPath().path
  }
  func assignFolder(path: String, projectID: UUID) {
    guard let i = library.projects.firstIndex(where: { $0.id == projectID }) else { return }
    let original = library.projects[i]
    folderChecks[projectID] = nil
    if folderMessage == error { error = nil }
    folderMessage = nil
    if path.isEmpty {
      library.projects[i].path = ""
      if project.id == projectID {
        ready = false
        refresh()
      }
      return
    }
    let check = UUID()
    folderChecks[projectID] = check
    var q = Query("folder", original)
    q.path = path
    Task {
      let r = await Bridge.call(q)
      guard folderChecks[projectID] == check else { return }
      folderChecks[projectID] = nil
      guard let index = library.projects.firstIndex(where: { $0.id == projectID }) else { return }
      if let reason = r.error {
        if project.id == projectID {
          folderMessage = reason
          error = reason
        }
        return
      }
      var p = library.projects[index]
      p.path = path
      if p.repo.isEmpty { p.base = r.base ?? "main" }
      library.projects[index] = p
      if project.id == projectID {
        ready = r.ready == true
        folderMessage = r.warning
        refresh()
      }
    }
  }
  func addFolder(replace: Bool) {
    guard let path = chooseFolder(useDefault: !replace) else { return }
    if replace && available {
      assignFolder(path: path, projectID: project.id)
      return
    }
    if let p = library.projects.first(where: { $0.path == path }) {
      choose(p.id)
      return
    }
    var p = Project(name: URL(fileURLWithPath: path).lastPathComponent)
    p.switchTo(catalog.preferred)
    library.projects.append(p)
    choose(p.id)
    assignFolder(path: path, projectID: p.id)
  }
  func refresh(discover: Bool = false) {
    guard writable, !syncing, !busy else {
      queued = true
      return
    }
    syncing = true
    Task {
      defer {
        syncing = false
        loaded = true
        if queued && !busy {
          queued = false
          refresh(discover: true)
        }
      }
      if discover {
        scan = await Bridge.call(Query("scan"))
        for c in scan.projects ?? [] {
          if let i = library.projects.firstIndex(where: { $0.repo == c.repo && $0.name == c.name })
          {
            library.projects[i].base = c.base
          } else {
            var p = Project(name: c.name, repo: c.repo, path: c.path, base: c.base)
            if !c.checks.isEmpty {
              p.notes.append(
                Note(title: "Project checks", body: c.checks.joined(separator: "\n"), pinned: true))
            }
            p.newRequest()
            p.switchTo(catalog.preferred)
            library.projects.append(p)
          }
        }
        if library.selected == nil { library.selected = library.projects.first?.id }
      }
      guard available else { return }
      let p = project
      let r = await Bridge.call(Query("sync", p))
      if p.id == project.id && p.path == project.path {
        ready = r.ready == true
        if let records = r.items {
          project.reconcile(records)
          refreshed = Date()
          error = scan.error ?? scan.warning
        } else {
          error = r.error
          refreshed = nil
        }
      }
      if let turn = project.thread.turns.last, let url = turn.reviewURL,
        !["merged","closed"].contains(turn.checkStatus ?? "") {
        var query = Query("workflowChecks", p, turn)
        query.resource = url
        let result = await Bridge.call(query)
        update(p.id, p.thread.id, turn.id) { $0.checkStatus = result.summary ?? "Check unavailable" }
      }
      for workspace in library.projects {
        for t in workspace.threads {
          for turn in t.turns where turn.run != nil && turn.state == "working" {
            let result = await Bridge.call(Query("poll", workspace, turn))
            update(workspace.id, t.id, turn.id) { work in
              work.warning = result.error
              if let state = result.state {
                work.state = state
                work.summary = result.summary
                work.reviewURL = result.reviewURL
                work.tests = result.tests
                work.risk = result.risk
              }
            }
          }
        }
      }
    }
  }

  private func update(
    _ projectID: UUID, _ threadID: UUID, _ id: UUID, _ transform: (inout Turn) -> Void
  ) {
    guard let i = library.projects.firstIndex(where: { $0.id == projectID }),
      let j = library.projects[i].threads.firstIndex(where: { $0.id == threadID }),
      let k = library.projects[i].threads[j].turns.firstIndex(where: { $0.id == id })
    else { return }
    var p = library.projects[i]
    transform(&p.threads[j].turns[k])
    p.threads[j].updated = Date()
    library.projects[i] = p
  }

  @Published var sessions = [UUID: CodexSession]()
  private func beginCodex(_ p: Project, _ turn: Turn, localOnly: Bool) {
    let session = CodexSession(project: p.id, turn: turn)
    let chat = p.thread.id
    sessions[turn.id] = session
    session.checkpoint = { [weak self] ref in
      guard let self else { return false }
      self.update(p.id, chat, turn.id) {
        $0.codex = ref
        $0.state = "working"
      }
      return self.saveError == nil
    }
    session.onApproval = { [weak self] waiting in
      self?.update(p.id, chat, turn.id) { $0.state = waiting ? "approval" : "working" }
    }
    session.onEnd = { [weak self, weak session] state, warning in
      guard let self, let session else { return }
      self.update(p.id, chat, turn.id) {
        $0.state = state
        $0.warning = warning
        $0.summary = session.response.isEmpty ? nil : session.response
        // Keep decision and activity history. Raw command output stays in memory.
        $0.codexEvents = session.events.map { $0.hasPrefix("$ ") ? "Shell command" : $0 }
      }
      if state == "finished" && session.managed {
        self.update(p.id, chat, turn.id) { $0.state = "working" }
        Task {
          let result = await Bridge.call(Query("workflowFinish", p, turn))
          self.update(p.id, chat, turn.id) {
            $0.state = "finished"
            $0.reviewURL = result.reviewURL
            $0.warning = result.error ?? result.warning ?? warning
          }
          self.sessions[turn.id] = nil
        }
      } else {
        self.sessions[turn.id] = nil
      }
    }
    Task {
      #if UI_CHECK
        let workspace = Response(
          worktree: CommandLine.arguments[1],
          executable: FileManager.default.currentDirectoryPath + "/Tests/fake-codex")
      #else
        var query = Query("codexWorkspace", p, turn)
        query.workflow = !localOnly && turn.codexMode != .readOnly
        let workspace = await Bridge.call(query)
      #endif
      guard !session.closed else { return }
      if let path = workspace.worktree { update(p.id, chat, turn.id) { $0.worktree = path } }
      session.launch(workspace)
    }
  }

  func submit(_ review: Review, approveSession: Bool = false, localOnly: Bool = false) {
    guard !busy, !syncing, saveError == nil, review.project.id == project.id,
      review.project.thread.id == project.thread.id
    else { return }
    let turn = review.turn
    let op = review.operation
    let p = project
    if op == "send" {
      guard !p.thread.active, p.thread.draft.agent == turn.agent, p.path == turn.path,
        p.branch == turn.base, p.makeTurn().codex == turn.codex, p.makeTurn().codexMode == turn.codexMode,
        p.makeTurn().payload.utf8.elementsEqual(turn.payload.utf8)
      else {
        self.review = nil
        decisionError = "The request or its context changed. Review the updated handoff."
        return
      }
      var thread = p.thread
      thread.turns.append(turn)
      thread.draft = Draft(agent: turn.agent ?? .codex, codexMode: p.thread.draft.codexMode)
      if turn.agent != .devin {
        thread.draft.notes = Set(p.notes.filter(\.pinned).map(\.id))
        if turn.interactive != true { thread.draft.previous = [turn.id] }
      }
      thread.updated = Date()
      project.thread = thread
      guard saveError == nil else {
        project = p
        return
      }
    }
    self.review = nil
    if op == "send", turn.interactive == true {
      beginCodex(p, turn, localOnly: localOnly)
      return
    }
    busy = true
    Task {
      var query = Query(op, p, turn)
      if op == "send" && turn.agent == .claude { query.workflow = !localOnly }
      if op == "approve", approveSession { query.approveSession = true }
      let receipt = await run(query)
      if op == "send" {
        update(p.id, p.thread.id, turn.id) { work in
          work.state = receipt.state ?? "uncertain"
          work.run = receipt.run
          work.item = receipt.item
          work.worktree = receipt.worktree
          work.warning = receipt.error ?? receipt.warning
        }
      } else if let problem = receipt.error {
        error = problem
      }
      busy = false
      refresh()
      if op != "send", let problem = receipt.error { decisionError = problem }
    }
  }
  @Published var decisionError: String?
}
