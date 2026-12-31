import Foundation

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let disk = Disk(directory: root)
var p = Project(name: "First")
let note = Note(title: "Safety", body: "Keep checks local", pinned: true)
p.notes = [note]
p.newRequest()
let long = String(repeating: "🚀 e\u{301}\n", count: 4000) + "last line   "
p.thread.draft.text = long
let turn = p.makeTurn()
precondition(
  turn.payload.contains(note.body)
    && turn.payload.utf8.suffix(long.utf8.count).elementsEqual(long.utf8))
p.thread.turns = [turn]
p.thread.draft.previous = [turn.id]
p.switchTo(.claude)
precondition(p.makeTurn().payload.contains("Earlier request"))
p.switchTo(.devin)
precondition(p.makeTurn().payload.utf8.elementsEqual(long.utf8))
p.thread.draft.notes.insert(note.id)
precondition(p.makeTurn().payload.contains(note.body))
let next = Project(name: "Second")
var library = Library(projects: [p, next], selected: p.id)
try disk.save(library)
var reopened = try disk.load()
reopened.recover()
precondition(reopened.projects[0].thread.turns.first?.state == "disconnected")
var legacy = library
legacy.projects[0].threads[0].turns[0].interactive = nil
legacy.recover()
precondition(legacy.projects[0].thread.turns[0].state == "uncertain")
precondition(reopened.projects[0].thread.draft.text.utf8.elementsEqual(long.utf8))
precondition(reopened.projects[1].notes.isEmpty && reopened.projects[1].thread.draft.text.isEmpty)
precondition(reopened.projects[0].thread.draft.agent == .devin)
let record = Record(
  item: "item_test", text: long, issue: 1, state: "awaiting_approval", author: "cli", created: 0,
  audit: [])
p.reconcile([record])
p.reconcile([record])
precondition(p.threads.count == 2 && p.threads.last!.active)
let attrs = try FileManager.default.attributesOfItem(atPath: disk.file.path)
precondition(attrs[.posixPermissions] as? Int == 0o600)
print("Passed context, switch, long Unicode, recovery, isolation, permissions, inbox deduplication")

// Feed the actual Swift composition and wire format into the offline Python round trip.
let briefFile = URL(fileURLWithPath: "Tests/Fixtures/02-plan-every-request.md")
var original = try String(contentsOf: briefFile, encoding: .utf8)
if original.hasSuffix("\n") { original.removeLast() }
precondition(original.unicodeScalars.count == 3822)
var fixture = Project(name: "fixture", repo: "test/repo")
let memory = Note(
  title: "Test guidance",
  body: String(repeating: "Keep tests offline. Verify the complete Unicode payload 🚀.\n", count: 65)
    + "Last memory line.")
fixture.notes = [memory, Note(title: "Private", body: "NEVER INCLUDE THIS NOTE", pinned: true)]
fixture.newRequest()
fixture.thread.draft.text = original
fixture.switchTo(.devin)
for withMemory in [false, true] {
  if withMemory { fixture.thread.draft.notes.insert(memory.id) }
  let q = Query("send", fixture, fixture.makeTurn())
  let file = withMemory ? "issue40-memory" : "issue40"
  try JSONEncoder().encode(q).write(
    to: URL(fileURLWithPath: "build/\(file).json"), options: .atomic)
}

// Projects can organize drafts without a checkout. Renaming does not affect routing.
var writing = Project(name: "Writing")
writing.alias = "Summer stories"
writing.thread.customTitle = "First story"
let storyID = writing.thread.id
writing.newRequest()
precondition(writing.thread.id != storyID)
writing.thread.draft.text = "Second draft"
let secondID = writing.thread.id
writing.newRequest()
writing.thread.draft.text = "Third draft"
precondition(writing.threads.count == 3)
writing.selected = secondID
precondition(writing.thread.draft.text == "Second draft")
let sourceNote = Note(title: "Source", body: "Source-only", pinned: true)
writing.notes = [sourceNote]
var oldTurn = Turn(
  input: "Prior", payload: "Source-only\nPrior", agent: .codex, base: "main", path: "/src",
  state: "finished", run: "old", worktree: "/tree")
writing.thread.turns = [oldTurn]
writing.thread.draft.previous.insert(oldTurn.id)
writing.thread.draft.notes.insert(sourceNote.id)
let destination = Project(name: "Review", path: "/src", base: "release", notes: [note])
var grouped = Library(projects: [writing, destination], selected: writing.id)
precondition(grouped.moveChat(secondID, from: writing.id, to: destination.id))
let moved = grouped.projects[1]
precondition(grouped.projects[0].threads.count == 2 && moved.thread.id == secondID)
precondition(moved.makeTurn().payload == "Second draft")
precondition(
  moved.branch == "release" && moved.thread.draft.notes.isEmpty
    && moved.thread.draft.previous.isEmpty)
precondition(moved.thread.turns[0].payload == oldTurn.payload)
precondition(!grouped.moveChat(storyID, from: writing.id, to: writing.id))
try disk.save(grouped)
let restored = try disk.load()
precondition(restored.projects[0].displayName == "Summer stories")
precondition(restored.projects[0].name == "Writing")
precondition(
  restored.projects[0].threads.contains(where: { $0.id == storyID && $0.title == "First story" }))
precondition(restored.projects[1].thread.id == secondID)
var single = Project(name: "Source")
single.thread.draft.text = "Move the only draft"
let only = single.thread.id
var pair = Library(projects: [single, destination])
precondition(pair.moveChat(only, from: single.id, to: destination.id))
precondition(pair.projects[0].thread.placeholder)
for state in ["working", "sending", "uncertain", "awaiting_approval", "running"] {
  oldTurn.state = state
  pair.projects[1].thread.turns = [oldTurn]
  precondition(!pair.moveChat(only, from: destination.id, to: single.id))
}
oldTurn.state = "finished"
oldTurn.item = "item_linked"
pair.projects[1].thread.turns = [oldTurn]
precondition(!pair.moveChat(only, from: destination.id, to: single.id))
print(
  "Passed named projects, draft grouping, durable titles, safe chat moves and linked-work isolation"
)

final class FakeVault: CredentialVault {
  var entries: [String: String] = [:]
  func get(_ account: String) throws -> String {
    guard let key = entries[account] else { throw SettingsError("Missing test key") }
    return key
  }
  func put(_ token: String, for account: String) throws { entries[account] = token }
  func remove(_ account: String) throws { entries[account] = nil }
}
let vault = FakeVault()
var catalog = ConnectorCatalog()
catalog.preferred = .claude
catalog.defaultFolder = "/tmp/test"
var provider = Connector.devin
provider.organization = "org_fake"
provider.shareWithService = true
try catalog.update(provider, secret: "never-write-test-key", directory: root, vault: vault)
var custom = Connector.custom()
custom.name = "Project handbook"
custom.endpoint = "https://example.invalid/team"
try catalog.update(custom, secret: "sample-token-private", directory: root, vault: vault)
let fromDisk = try ConnectorCatalog.read(root)
precondition(fromDisk.entry("devin")?.shareWithService == true && fromDisk.preferred == .claude)
precondition(fromDisk.defaultFolder == "/tmp/test")
precondition(vault.entries["devin"] == "never-write-test-key")
precondition(vault.entries[custom.account] == "sample-token-private")
let json = try String(contentsOf: root.appendingPathComponent("Connectors.json"), encoding: .utf8)
precondition(!json.contains("never-write-test-key") && !json.contains("sample-token-private"))
for url in [
  "http://example.invalid", "https://u:p@example.invalid", "https://example.invalid?key=a",
  "https://example.invalid/#key", "file:///etc/hosts",
] {
  var bad = custom
  bad.endpoint = url
  precondition((try? bad.validated()) == nil)
}
var changed = custom
changed.endpoint = "https://other.invalid/new"
do {
  try catalog.update(changed, secret: "", directory: root, vault: vault)
  fatalError("Silent credential transfer")
} catch is SettingsError {}
try catalog.update(custom, secret: "", remove: true, directory: root, vault: vault)
precondition(catalog.entry(custom.id) == nil && vault.entries[custom.account] == nil)
try catalog.update(provider, secret: "", remove: true, directory: root, vault: vault)
precondition(catalog.entry("devin")?.hasKey == false && vault.entries.isEmpty)
print("Passed connector persistence, key isolation, endpoint validation and removal")

// Defaults apply only to chats without an override. Old workspaces have no mode fields.
var guarded = Project(name: "Permissions")
precondition(guarded.makeTurn().codexMode == .ask)
guarded.defaultCodexMode = .auto
precondition(guarded.makeTurn().codexMode == .auto)
guarded.thread.draft.codexMode = .readOnly
guarded.thread.draft.text = "Inspect"
let reviewed = guarded.makeTurn()
guarded.defaultCodexMode = .never
precondition(reviewed.codexMode == .readOnly && guarded.codexMode == .readOnly)
guarded.switchTo(.claude)
precondition(guarded.makeTurn().codexMode == nil)
guarded.switchTo(.codex)
let restoredPermissions = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(guarded))
precondition(restoredPermissions.codexMode == .readOnly)
guarded.newRequest()
precondition(guarded.codexMode == .never)
let commandMethod = "item/commandExecution/requestApproval"
let commandPrompt = CodexApproval(request: 1, method: commandMethod, params: [
  "command": "swift test", "proposedExecpolicyAmendment": ["swift", "test"]
], patch: nil, cwd: "/sample")!
precondition(commandPrompt.reply(.session)?["decision"] as? String == "acceptForSession")
precondition(commandPrompt.reply(.once)?["decision"] as? String == "accept")
precondition(commandPrompt.reply(.cancel)?["decision"] as? String == "cancel")
precondition(commandPrompt.ruleDescription(.prefix).contains("swift"))
precondition(commandPrompt.reply(.allowHost) == nil)
let network = CodexApproval(request: 2, method: commandMethod, params: [
  "networkApprovalContext": ["host": "example.com", "protocol": "https"],
  "proposedNetworkPolicyAmendments": [["host": "different.test", "action": "allow"],
    ["host": "example.com", "action": "deny"]]
], patch: nil, cwd: "/sample")!
precondition(network.choices.contains(.denyHost) && !network.choices.contains(.allowHost))
precondition(network.detail.contains("example.com"))
precondition(CodexApproval(request: 3, method: commandMethod, params: [:], patch: nil, cwd: "/sample") == nil)
precondition(CodexApproval(request: 4, method: commandMethod,
  params: ["command": "swift test", "availableDecisions": []], patch: nil, cwd: "/sample") == nil)
let grant = CodexApproval(request: 5, method: "item/permissions/requestApproval",
  params: ["permissions": ["network": ["enabled": true]]], patch: nil, cwd: "/sample")!
precondition(grant.reply(.turn)?["scope"] as? String == "turn")
precondition(grant.reply(.session)?["scope"] as? String == "session")
precondition((grant.reply(.decline)?["permissions"] as? RPC)?.isEmpty == true)
for mode in CodexMode.allCases {
  let sandbox: RPC = mode == .fullAccess ? ["type": "dangerFullAccess"] : [
    "type": mode == .readOnly ? "readOnly" : "workspaceWrite", "networkAccess": false,
  ]
  var config: RPC = ["approvalPolicy": mode.policy, "approvalsReviewer": mode.reviewer, "sandbox": sandbox]
  precondition(mode.confirmed(by: config))
  for other in CodexMode.allCases where other != mode { precondition(!other.confirmed(by: config)) }
  config["sandbox"] = ["type": "workspaceWrite", "networkAccess": false, "writableRoots": ["/"]]
  precondition(!mode.confirmed(by: config))
}
print("Passed mode persistence, sandbox validation, scoped grants and offered decisions")

let checkout = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
precondition(CodexSession.projectInstructions(path: checkout.path, root: checkout).contains("./release.py promote"))
precondition(CodexSession.projectInstructions(path: root.path, root: checkout).contains("Do not commit"))
precondition(AppIdentity.directory == "Garage for Mac")
precondition(AppIdentity.keychain == "com.sesh11.GarageMac.connectors")
print("Passed production identity and project-scoped release instructions")
