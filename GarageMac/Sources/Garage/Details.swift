import SwiftUI

struct Inspector: View {
  @EnvironmentObject var store: Store
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Project memory").font(.headline)
        Spacer()
        Glyph("plus", "Add memory") { store.editing = Note(title: "", body: "", pinned: true) }
      }.frame(height: 60).padding(.horizontal, 18)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Text("Pinned notes join new local requests. Choose what to share in Context.")
            .foregroundStyle(.secondary).font(.system(size: 12)).lineSpacing(2)
          ForEach(store.project.notes) { note in
            Button {
              store.editing = note
            } label: {
              VStack(alignment: .leading, spacing: 9) {
                HStack {
                  Image(systemName: note.pinned ? "pin.fill" : "note.text").foregroundStyle(ink)
                  Text(note.title).fontWeight(.semibold).lineLimit(1)
                  Spacer()
                  Image(systemName: "pencil").foregroundStyle(.secondary)
                }
                Text(verbatim: note.body).font(.system(size: 12)).lineSpacing(2)
                  .lineLimit(6).foregroundStyle(.secondary)
                if store.draft.notes.contains(note.id) {
                  Label("In context", systemImage: "checkmark.circle.fill").foregroundStyle(ink)
                    .font(.caption)
                }
              }.padding(13).background(canvas, in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(line)).multilineTextAlignment(
                  .leading)
            }.buttonStyle(.plain)
          }
          Button {
            store.editing = Note(title: "", body: "", pinned: true)
          } label: {
            Label("Add a note", systemImage: "plus")
          }.buttonStyle(.link)
          Divider().padding(.vertical, 6)
          Caption("Workspace")
          Button {
            store.addFolder(replace: true)
          } label: {
            HStack {
              Image(systemName: "folder")
              Text(
                store.project.path.isEmpty
                  ? "Choose working folder"
                  : URL(fileURLWithPath: store.project.path).lastPathComponent
              ).lineLimit(1)
              Spacer()
              Image(systemName: "chevron.up.chevron.down").font(.caption)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain).help("Change folder · " + store.project.path)
          if store.ready {
            Label(store.project.base, systemImage: "arrow.triangle.branch").lineLimit(1)
          }
          if store.ready {
            Button("Reveal in Finder ↗") {
              NSWorkspace.shared.selectFile(store.project.path, inFileViewerRootedAtPath: "")
            }.buttonStyle(.link)
          } else if !store.syncing {
            Text("Local runs need a Git checkout").foregroundStyle(.orange)
          }
          Divider().padding(.vertical, 6)
          HStack {
            Caption("Harnesses")
            Spacer()
            Glyph("slider.horizontal.3", "Connectors") { store.showConnectors() }
          }
          ForEach(Harness.allCases) { agent in
            HStack {
              Label(agent.name, systemImage: agent.symbol)
              Spacer()
              Text(
                agent == .devin
                  ? (store.config?.agent == "devin" ? "Via issue" : "No route")
                  : ((agent == .codex ? store.scan.codex : store.scan.claude) == true
                    ? "CLI found" : "Missing")
              )
              .foregroundStyle(.secondary).font(.caption)
            }
          }
        }.padding(19).frame(maxWidth: .infinity, alignment: .leading)
      }
      if let date = store.refreshed {
        Label(
          "Read locally at " + date.formatted(date: .omitted, time: .standard), systemImage: "clock"
        )
        .font(.caption).foregroundStyle(.secondary).padding(17)
      }
    }
  }
}

struct NoteEditor: View {
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) var dismiss
  @State var note: Note
  @State var deleting = false
  var existing: Bool { store.project.notes.contains { $0.id == note.id } }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(existing ? "Edit project memory" : "New project memory").font(.title2.bold())
      TextField("Note title", text: $note.title).textFieldStyle(.roundedBorder)
      TextEditor(text: $note.body).font(.body).padding(10).scrollContentBackground(.hidden)
        .background(canvas, in: RoundedRectangle(cornerRadius: 10))
      Toggle("Pin for new local requests", isOn: $note.pinned)
      Text(
        "Stored on this Mac. Devin requires separate selection. Never store passwords or keys here."
      ).font(.callout).foregroundStyle(.secondary)
      HStack {
        if existing { Button("Delete…", role: .destructive) { deleting = true } }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save note") {
          var p = store.project
          if let i = p.notes.firstIndex(where: { $0.id == note.id }) {
            p.notes[i] = note
          } else {
            p.notes.append(note)
          }
          for i in p.threads.indices where p.threads[i].draft.agent == .devin {
            p.threads[i].draft.notes.remove(note.id)
          }
          if note.pinned && p.thread.draft.agent != .devin { p.thread.draft.notes.insert(note.id) }
          if !note.pinned { p.thread.draft.notes.remove(note.id) }
          store.project = p
          dismiss()
        }.keyboardShortcut(.defaultAction).disabled(
          note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.padding(24).frame(width: 510, height: 430)
      .confirmationDialog("Delete this note from project memory?", isPresented: $deleting) {
        Button("Delete note", role: .destructive) {
          var p = store.project
          p.notes.removeAll { $0.id == note.id }
          for i in p.threads.indices { p.threads[i].draft.notes.remove(note.id) }
          store.project = p
          dismiss()
        }
      } message: {
        Text("Earlier handoffs keep their original snapshots.")
      }
  }
}
struct ReviewSheet: View {
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) var dismiss
  let review: Review
  @State var checked = false
  @State private var approveSession = false
  @State private var localOnly = false
  @State var error: String?
  var turn: Turn { review.turn }
  var sending: Bool { review.operation == "send" }
  var cloud: Bool { turn.agent == .devin }
  var title: String {
    if !sending {
      if review.operation == "decline" { return "Decline issue" }
      return approveSession ? "Approve for this session" : "Approve once"
    }
    if turn.codex != nil { return "Resume Codex" }
    return cloud ? "File proposed issue" : "Start " + (turn.agent?.name ?? "run")
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      Text(title).font(.title2.bold())
      if sending && turn.interactive == true {
        Text(turn.worktree ?? (turn.path + " · " + turn.base)).font(.callout.monospaced())
          .textSelection(.enabled)
        Text(
          turn.codex != nil
            ? "Codex will reuse this thread’s history and worktree, including previous context and edits. The text below is added to that history."
            : "Codex will start a new conversation in an isolated Git worktree. The workflow setting controls draft PR publication."
        )
        let mode = turn.codexMode ?? .ask
        Label(mode.title, systemImage: mode == .fullAccess ? "exclamationmark.triangle.fill" : "lock.shield")
          .font(.headline).foregroundStyle(mode == .fullAccess ? Color.orange : ink)
        Text(mode.explanation)
        Text("Codex may bill your account. Keep Garage open during the run.").foregroundStyle(.secondary)
      } else if sending && !cloud {
        Text(turn.path + "   ·   " + turn.base).textSelection(.enabled).font(.callout.monospaced())
        Text(
          "Garage adds worktree instructions and runs the CLI with your account. The provider receives this request and may bill you. The CLI can run commands and edit files. Garage may commit locally and publish a draft PR."
        )
      } else {
        Text(review.project.repo + (turn.record?.issue.map { "   ·   #\($0)" } ?? "")).font(
          .headline)
        Text(
          sending
            ? "This text becomes a GitHub issue and may be public. Garage adds its issue template. Your project’s approval settings may start paid work automatically. Check for private data before filing."
            : (review.operation == "approve"
              ? "Garage will mark this issue ready and may start paid agent work. Check the issue and the full inbox text below."
              : "Garage will comment and close the GitHub issue as not planned."))
        if sending, let c = store.config, !c.devin || !c.dispatch {
          Text("Devin dispatch is off or incompletely configured. This issue may remain queued.")
            .foregroundStyle(.orange)
        }
        Links(turn: turn)
        if review.operation == "approve", let record = turn.record,
          record.author != "github" || record.sourceLogin != nil {
          Toggle("Approve for this session", isOn: $approveSession)
          let source = record.sourceLogin.map { "GitHub @" + $0 } ?? record.author
          Text("Also approve new work of this kind from " + source + " in this project until the Garage service restarts.")
            .font(.callout).foregroundStyle(.secondary)
        }
      }
      if sending && !cloud {
        Toggle("Keep this run local", isOn: $localOnly)
        Text("Otherwise, Workflow settings apply. Merge and deployment need separate approval.")
          .font(.caption).foregroundStyle(.secondary)
      }
      HStack {
        Caption(sending ? "Request and selected context" : "Garage inbox")
        Spacer()
        Text("\(turn.payload.unicodeScalars.count) characters").foregroundStyle(.secondary)
      }
      ScrollView {
        Text(verbatim: turn.payload).font(.system(size: 13, design: .monospaced)).textSelection(
          .enabled
        )
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
      }.frame(maxWidth: .infinity, maxHeight: .infinity).background(
        canvas, in: RoundedRectangle(cornerRadius: 10))
      if let error {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(
          horizontal: false, vertical: true)
      } else if !checked {
        ProgressView("Checking handoff…").controlSize(.small)
      } else if sending {
        Label(
          cloud ? "Checked issue and dispatch formatting" : "Local handoff checked",
          systemImage: "checkmark.circle"
        ).foregroundStyle(ink)
      }
      HStack {
        Spacer()
        Button("Back") { dismiss() }.keyboardShortcut(.cancelAction)
        #if GARAGE_DEV
        Text("Offline preview · Sending disabled").foregroundStyle(.secondary)
        #else
        Button(turn.codexMode == .fullAccess ? title + " with full access" : title) { store.submit(review, approveSession: approveSession, localOnly: localOnly) }.buttonStyle(Primary())
          .disabled(
            !checked || error != nil || store.busy || store.syncing || store.saveError != nil)
        #endif
      }
    }.padding(25).frame(width: 600, height: 560)
      .task {
        if sending { error = await store.run(Query("preview", review.project, turn)).error }
        checked = true
      }
  }
}
