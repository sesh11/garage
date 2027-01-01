import Foundation

enum Harness: String, Codable, CaseIterable, Identifiable {
  case codex
  case claude = "claude-code"
  case devin
  var id: String { rawValue }
  var name: String {
    switch self {
    case .codex: "Codex"
    case .claude: "Claude Code"
    case .devin: "Devin"
    }
  }
  var symbol: String {
    switch self {
    case .codex: "terminal"
    case .claude: "sun.max"
    case .devin: "cloud"
    }
  }
}

struct Note: Codable, Identifiable {
  var id = UUID()
  var title: String
  var body: String
  var pinned = false
}

struct Record: Codable {
  var item: String
  var text: String
  var issue: Int?
  var state: String
  var author: String
  var created: Double
  var status: String?
  var outcome: String?
  var pr: String?
  var prState: String?
  var session: String?
  var summary: String?
  var failure: String?
  var audit: [String]
  var sourceLogin: String?
}

struct CodexReference: Codable, Equatable {
  let thread: String
  let workspace: String
  let project: UUID
}

struct Turn: Identifiable, Codable {
  var id = UUID()
  var input: String
  var payload: String
  var agent: Harness?
  var base: String
  var path: String
  var created = Date()
  var state = "sending"
  var record: Record?
  var item: String?
  var run: String?
  var summary: String?
  var tests: String?
  var risk: String?
  var worktree: String?
  var codex: CodexReference?
  var interactive: Bool?
  var codexEvents: [String]?
  var reviewURL, checkStatus: String?
  var codexMode: CodexMode?
  var live: Bool {
    interactive == true && ["working", "sending", "approval", "stopping"].contains(state)
  }
  var warning: String?
  var result: String? { record?.summary ?? summary }
  var waiting: Bool { record?.state == "awaiting_approval" }
  var label: String {
    if waiting || state == "approval" { return "Needs approval" }
    if let pr = record?.prState { return "PR " + pr }
    let raw = record?.outcome ?? record?.status ?? record?.state ?? state
    return [
      "new": "Inbox", "working": "Running", "sending": "Sending", "uncertain": "Check receipt",
    ][raw]
      ?? raw.replacingOccurrences(of: "_", with: " ").capitalized
  }
  var localBranch: String? {
    guard let run, state == "finished", worktree != nil else { return nil }
    return "garage/" + run
  }
}

struct Draft: Codable {
  var text = ""
  var agent = Harness.codex
  var notes: Set<UUID> = []
  var previous: Set<UUID> = []
  var continueBranch = true
  var codexMode: CodexMode?
}
struct Conversation: Identifiable, Codable {
  var id = UUID()
  var turns = [Turn]()
  var draft = Draft()
  var updated = Date()
  var customTitle: String?
  var placeholder: Bool { turns.isEmpty && draft.text.isEmpty && customTitle == nil }
  var canMove: Bool {
    !placeholder
      && turns.allSatisfy { turn in
        turn.item == nil && turn.record == nil && turn.agent != .devin
          && ["finished", "failed", "expired", "cancelled", "interrupted", "disconnected"].contains(
            turn.state)
      }
  }
  var title: String {
    if let customTitle { return customTitle }
    let raw = turns.first?.input ?? draft.text
    return String(raw.split(whereSeparator: \.isNewline).first?.prefix(120) ?? "New chat")
  }
  var active: Bool {
    turns.contains { $0.waiting || $0.live || ["working", "sending"].contains($0.state) }
  }
}
struct Project: Codable, Identifiable {
  var id = UUID()
  var name: String
  var repo = ""
  var path = ""
  var base = "main"
  var notes = [Note]()
  var threads = [Conversation()]
  var selected: UUID?
  // A display alias never changes the configured Garage routing name.
  var alias: String?
  var defaultCodexMode: CodexMode?
  var codexMode: CodexMode { thread.draft.codexMode ?? defaultCodexMode ?? .ask }
  var displayName: String { alias ?? name }
  var index: Int { threads.firstIndex { $0.id == selected } ?? 0 }
  var thread: Conversation {
    get { threads[index] }
    set { threads[index] = newValue }
  }
  var resumable: Turn? {
    guard let last = thread.turns.last(where: { $0.interactive == true }),
      last.path == path, last.codex?.project == id, !last.live
    else { return nil }
    return last
  }
  var resumeCodex: Bool {
    thread.draft.agent == .codex && thread.draft.continueBranch && resumable != nil
  }
  var branch: String {
    if resumeCodex { return base }
    if thread.draft.continueBranch, thread.draft.agent != .devin,
      let last = thread.turns.last, last.path == path, let branch = last.localBranch
    {
      return branch
    }
    return base
  }
  mutating func newRequest() {
    if let blank = threads.first(where: \.placeholder) {
      selected = blank.id
      thread.draft = Draft(notes: Set(notes.filter(\.pinned).map(\.id)))
      return
    }
    var t = Conversation()
    t.draft.notes = Set(notes.filter(\.pinned).map(\.id))
    threads.insert(t, at: 0)
    selected = t.id
  }
  mutating func switchTo(_ agent: Harness) {
    guard thread.draft.agent != agent else { return }
    if agent == .devin || thread.draft.agent == .devin {
      thread.draft.notes = agent == .devin ? [] : Set(notes.filter(\.pinned).map(\.id))
      thread.draft.previous = []
    }
    thread.draft.agent = agent
  }
  func makeTurn() -> Turn {
    let draft = thread.draft
    var parts = [String]()
    for note in notes where draft.notes.contains(note.id) {
      parts.append("Project memory — \(note.title)\n\(note.body)")
    }
    for turn in thread.turns where draft.previous.contains(turn.id) {
      parts.append("Earlier request\n" + turn.input + (turn.result.map { "\nResult\n" + $0 } ?? ""))
    }
    let payload =
      parts.isEmpty
      ? draft.text : (parts + ["Current request\n" + draft.text]).joined(separator: "\n\n")
    var result = Turn(
      input: draft.text, payload: payload, agent: draft.agent, base: branch, path: path)
    if draft.agent == .codex {
      result.interactive = true
      result.codexMode = codexMode
      if resumeCodex {
        result.codex = resumable?.codex
        result.worktree = resumable?.worktree
      }
    }
    return result
  }
  mutating func reconcile(_ records: [Record]) {
    let current = thread.id
    for record in records {
      if let i = threads.firstIndex(where: { $0.turns.contains { $0.item == record.item } }),
        let j = threads[i].turns.firstIndex(where: { $0.item == record.item })
      {
        threads[i].turns[j].record = record
        threads[i].turns[j].state = record.state
      } else {
        var t = Conversation()
        t.updated = Date(timeIntervalSince1970: record.created)
        let entry = Turn(
          input: record.text, payload: record.text, base: base, path: path,
          created: t.updated, state: record.state, record: record, item: record.item)
        t.turns = [entry]
        t.draft.notes = Set(notes.filter(\.pinned).map(\.id))
        threads.append(t)
      }
    }
    selected = current
  }
}

struct Library: Codable {
  var projects: [Project] = []
  var selected: UUID?
  var version: Int? = 1
  var index: Int? { projects.firstIndex { $0.id == selected } ?? projects.indices.first }
  /// Preserve immutable work records while detaching next-turn context and branch selection.
  @discardableResult
  mutating func moveChat(_ chatID: UUID, from source: UUID, to destination: UUID) -> Bool {
    guard source != destination,
      let i = projects.firstIndex(where: { $0.id == source }),
      let j = projects.firstIndex(where: { $0.id == destination }),
      let k = projects[i].threads.firstIndex(where: { $0.id == chatID }),
      projects[i].threads[k].canMove,
      !projects[j].threads.contains(where: { $0.id == chatID })
    else { return false }
    let current = projects[i].thread.id
    var chat = projects[i].threads.remove(at: k)
    if projects[i].threads.isEmpty { projects[i].newRequest() }
    projects[i].selected = chatID == current ? projects[i].threads[0].id : current
    chat.draft = Draft(
      text: chat.draft.text, agent: chat.draft.agent == .devin ? .codex : chat.draft.agent,
      continueBranch: false)
    chat.updated = Date()
    projects[j].threads.insert(chat, at: 0)
    projects[j].selected = chatID
    return true
  }

  mutating func recover() {
    for i in projects.indices {
      if version == nil && projects[i].thread.turns.isEmpty && projects[i].thread.draft.text.isEmpty
        && projects[i].thread.draft.agent == .codex
      {
        projects[i].newRequest()
      }
      for j in projects[i].threads.indices {
        for k in projects[i].threads[j].turns.indices
        where projects[i].threads[j].turns[k].state == "sending"
          || projects[i].threads[j].turns[k].live
        {
          if projects[i].threads[j].turns[k].live {
            projects[i].threads[j].turns[k].state = "disconnected"
            projects[i].threads[j].turns[k].warning =
              "Garage closed during this turn. Check the worktree before continuing. No request was resent."
            continue
          }
          projects[i].threads[j].turns[k].state = "uncertain"
          projects[i].threads[j].turns[k].warning =
            "Interrupted during handoff. Inspect the inbox and Garage runs before sending again."
        }
      }
    }
    version = 1
  }
}

struct Disk {
  let directory: URL
  var file: URL { directory.appendingPathComponent("Workspace.json") }
  func load() throws -> Library {
    guard FileManager.default.fileExists(atPath: file.path) else { return Library() }
    let data = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
    guard data.projects.allSatisfy({ !$0.threads.isEmpty }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return data
  }
  func save(_ library: Library) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try JSONEncoder().encode(library).write(to: file, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }
}
