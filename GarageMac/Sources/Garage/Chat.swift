import Combine
import SwiftUI

struct Chat: View {
  @EnvironmentObject var store: Store
  @State private var follow = true
  var body: some View {
    VStack(spacing: 0) {
      if store.project.thread.turns.isEmpty {
        GeometryReader { geo in Welcome(compact: geo.size.height < 375) }
      } else {
        ScrollViewReader { scroll in
          ScrollView {
            VStack(alignment: .leading, spacing: 25) {
              ForEach(store.project.thread.turns) { turn in
                Entry(turn: turn)
              }
              if let id = store.project.thread.turns.last?.id, let session = store.sessions[id] {
                Color.clear.frame(height: 1).onReceive(
                  session.objectWillChange.throttle(
                    for: .milliseconds(150), scheduler: RunLoop.main, latest: true)
                ) {
                  if follow { DispatchQueue.main.async { scroll.scrollTo("end", anchor: .bottom) } }
                }
              }
              Color.clear.frame(height: 1).id("end")
            }.frame(maxWidth: 800, alignment: .leading).padding(.horizontal, 28).padding(.top, 28)
          }
          .onAppear { scroll.scrollTo("end", anchor: .bottom) }
          .onChange(of: follow) { if follow { scroll.scrollTo("end", anchor: .bottom) } }
          .onChange(of: store.project.thread.turns.count) {
            scroll.scrollTo("end", anchor: .bottom)
          }
        }
      }
      Composer(follow: $follow).frame(maxWidth: 850).padding(.horizontal, 22).padding(.bottom, 16)
    }
  }
}
struct Welcome: View {
  let compact: Bool
  @EnvironmentObject var store: Store
  var body: some View {
    VStack(spacing: 0) {
      Spacer()
      ZStack {
        ForEach(0..<3) { i in
          Circle().stroke(ink.opacity(0.16 - Double(i) * 0.035), lineWidth: 1)
            .frame(width: CGFloat(72 + 24 * i), height: CGFloat(72 + 24 * i))
        }
        Image(systemName: "door.garage.open").font(.system(size: 42, weight: .light))
          .foregroundStyle(ink)
      }.frame(height: 105)
      Text("What are we building?").font(.system(size: 29, weight: .semibold, design: .rounded))
        .padding(.top, 17)
      Text(
        store.recent.isEmpty
          ? "Start a request in \(store.project.displayName)."
          : "Start a request in \(store.project.displayName) or pick up recent work."
      ).foregroundStyle(.secondary).padding(.top, 7)
      if !compact && !store.recent.filter({ !$0.turns.isEmpty }).isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          Caption("Pick up where you left off").padding(.bottom, 11)
          ForEach(Array(store.recent.filter { !$0.turns.isEmpty }.prefix(2))) { t in
            Button {
              store.open(t.id)
            } label: {
              HStack(spacing: 12) {
                Image(systemName: "bubble.left.and.text.bubble.right").foregroundStyle(ink)
                Text(t.title).lineLimit(1)
                Spacer(minLength: 0)
                if let turn = t.turns.last { Badge(turn: turn) }
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
              }.frame(height: 41).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider()
          }
        }.frame(maxWidth: 490).padding(.horizontal, 40).padding(.top, 40)
      }
      Spacer()
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct Expandable: View {
  let text: String
  @State var expanded = false
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(verbatim: text).textSelection(.enabled).lineSpacing(3)
        .lineLimit(expanded ? nil : 8).fixedSize(horizontal: false, vertical: true)
      if text.count > 230 || text.filter(\.isNewline).count >= 7 {
        Button(expanded ? "Show less" : "Show full text · \(text.unicodeScalars.count) characters")
        { expanded.toggle() }.buttonStyle(.link)
      }
    }
  }
}

struct Entry: View {
  @EnvironmentObject var store: Store
  let turn: Turn
  @State var details = false
  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        Label(turn.record?.author ?? "You", systemImage: "person.crop.circle").font(.headline)
        Text(turn.created.formatted(date: .abbreviated, time: .shortened)).font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Glyph("doc.on.doc", "Copy full request") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(turn.input, forType: .string)
        }
        Glyph("square.and.pencil", "Copy into composer") {
          store.draft.text += (store.draft.text.isEmpty ? "" : "\n\n") + turn.input
          store.focus = UUID()
        }.disabled(turn.waiting)
      }
      Expandable(text: turn.input)
      if turn.input != turn.payload {
        DisclosureGroup("Sent context and request", isExpanded: $details) {
          Text(verbatim: turn.payload).font(.callout.monospaced()).textSelection(.enabled).padding(
            10)
        }
      }
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Label(turn.agent?.name ?? "Garage inbox", systemImage: turn.agent?.symbol ?? "tray")
            .font(.headline)
          Spacer()
          Badge(turn: turn)
        }
        if let link = turn.reviewURL, let url = URL(string: link), url.scheme == "https", url.host == "github.com" {
          Link(destination: url) {
            Label("Pull request · " + (turn.checkStatus ?? "Checking CI"), systemImage: "arrow.up.right.square")
          }
        }
        if let warning = turn.warning {
          Text(warning).foregroundStyle(.orange).textSelection(.enabled)
        }
        if let result = turn.result, !result.isEmpty {
          Expandable(text: result)
          Button("Save result to memory") {
            store.editing = Note(title: String(turn.input.prefix(48)), body: result)
          }.buttonStyle(.link)
        }
        if let failure = turn.record?.failure { Text(failure).textSelection(.enabled) }
        if let tests = turn.tests {
          Text("Tests \(tests)   ·   \(turn.risk ?? "Unknown") risk").font(.callout)
            .foregroundStyle(.secondary)
        }
        if let record = turn.record, turn.agent == nil, record.issue != nil,
          record.text.unicodeScalars.count > 500
        {
          Label(
            "Full inbox text shown. Garage may have clipped the GitHub issue or agent prompt.",
            systemImage: "exclamationmark.triangle"
          ).font(.callout).foregroundStyle(.secondary)
        }
        if let session = store.sessions[turn.id] {
          LiveCodex(session: session)
        } else if let history = turn.codexEvents, !history.isEmpty {
          DisclosureGroup("Activity · " + String(history.count)) {
            Text(verbatim: history.joined(separator: "\n")).font(.callout.monospaced())
              .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
          }
        } else if turn.state == "working" {
          Text("Garage is supervising the local run. Results refresh automatically.")
            .foregroundStyle(.secondary)
        }
        if ["failed", "expired"].contains(turn.state), let run = turn.run {
          Text("Inspect ~/.garage/runs/\(run) for run details.").font(.callout).textSelection(
            .enabled)
        }
        Links(turn: turn)
        if turn.waiting {
          Text("Review the issue before approving. Approval can start paid work.").foregroundStyle(
            .secondary)
          HStack {
            Button("Review approval…") {
              store.review = Review(project: store.project, turn: turn, operation: "approve")
            }
            Button("Decline…") {
              store.review = Review(project: store.project, turn: turn, operation: "decline")
            }
          }.disabled(store.refreshed == nil || store.busy || store.syncing)
        }
        if let audit = turn.record?.audit, !audit.isEmpty {
          DisclosureGroup("Decision history") {
            ForEach(Array(audit.enumerated()), id: \.offset) { _, event in
              Text(event).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
          }.font(.callout)
        }
      }.padding(16).background(panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(line))
    }
  }
}

struct Links: View {
  @EnvironmentObject var store: Store
  let turn: Turn
  var body: some View {
    HStack(spacing: 16) {
      if let n = turn.record?.issue,
        let url = URL(string: "https://github.com/\(store.project.repo)/issues/\(n)")
      {
        Link("Issue #\(n) ↗", destination: url)
      }
      if let pr = turn.record?.pr,
        pr.lowercased().hasPrefix("https://github.com/\(store.project.repo.lowercased())/pull/"),
        let url = URL(string: pr), Int(url.lastPathComponent) != nil
      {
        Link("PR #\(url.lastPathComponent) ↗", destination: url)
      }
      if let session = turn.record?.session, session.hasPrefix("https://app.devin.ai/sessions/"),
        let url = URL(string: session)
      {
        Link("Devin ↗", destination: url)
      }
      if let tree = turn.worktree {
        Button("Show worktree ↗") {
          NSWorkspace.shared.selectFile(tree, inFileViewerRootedAtPath: "")
        }.buttonStyle(.link)
      }
    }.font(.system(size: 12, weight: .medium))
  }
}

struct Composer: View {
  @Binding var follow: Bool
  @EnvironmentObject var store: Store
  @FocusState var focused: Bool
  @State var context = false
  @State var expanded = false
  var agent: Harness { store.draft.agent }
  var problem: String? {
    if store.project.thread.active {
      return store.project.thread.turns.last?.live == true
        ? "Draft a follow-up while Codex works."
        : "Waiting for a result or approval. Your draft is saved."
    }
    if agent == .devin {
      guard let c = store.config, c.agent == "devin" else {
        return "This project has no Devin route."
      }
      if !store.githubAvailable || !c.triage { return "Devin requires GitHub and triage approval." }
    } else {
      if !store.ready {
        return store.project.path.isEmpty
          ? "Choose a working folder to run locally."
          : "Local runs need a Git checkout and base branch."
      }
      if (agent == .codex ? store.scan.codex : store.scan.claude) != true {
        return "\(agent.name) CLI not found."
      }
    }
    return nil
  }
  var body: some View {
    VStack(spacing: 9) {
      if let id = store.project.thread.turns.last?.id, let session = store.sessions[id] {
        CodexControls(follow: $follow, session: session)
      } else if agent == .codex, let previous = store.project.resumable {
        HStack {
          Toggle("Resume Codex conversation", isOn: $store.draft.continueBranch).toggleStyle(
            .switch
          ).controlSize(.small)
          Spacer()
          Text(store.project.resumeCodex ? "Same history & files" : "Fresh session")
            .foregroundStyle(.secondary)
        }.font(.callout).padding(.horizontal, 5).help(previous.worktree ?? "")
      }
      VStack(spacing: 8) {
        HStack(alignment: .top) {
          ZStack(alignment: .topLeading) {
            if store.draft.text.isEmpty {
              Text(
                store.project.thread.turns.isEmpty
                  ? "Describe the work you want done…" : "Write a follow-up…"
              )
              .foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
            }
            TextEditor(text: $store.draft.text).scrollContentBackground(.hidden).focused($focused)
              .font(.system(size: 15)).frame(
                height: store.project.thread.turns.last?.live == true ? 37 : expanded ? 204 : 78
              )
              .autocorrectionDisabled().accessibilityLabel("Request")
          }.padding(.top, 6)
          Glyph(
            expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            "Resize composer"
          ) { expanded.toggle() }
          .foregroundStyle(.secondary)
        }
        HStack(spacing: 12) {
          Menu {
            ForEach(Harness.allCases) { h in
              Button {
                store.project.switchTo(h)
              } label: {
                Label(
                  h.name + (h == .devin ? " · GitHub issue" : " · Local"),
                  systemImage: agent == h ? "checkmark" : h.symbol)
              }
            }
          } label: {
            Label(agent.name, systemImage: agent.symbol).fontWeight(.medium)
          }
          .menuStyle(.borderlessButton).fixedSize()
          Button {
            context.toggle()
          } label: {
            Label(
              "Context · \(store.draft.notes.count + store.draft.previous.count)",
              systemImage: "square.stack.3d.up")
          }.buttonStyle(.plain).foregroundStyle(ink).popover(isPresented: $context) {
            ContextPicker().environmentObject(store)
          }
          Glyph("puzzlepiece.extension", "Import from a connector") { store.showConnectors() }
          Spacer(minLength: 0)
          Button {
            store.review = Review(
              project: store.project, turn: store.project.makeTurn(), operation: "send")
          } label: {
            HStack {
              Text("Review")
              Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold))
            }
          }.buttonStyle(Primary()).keyboardShortcut(.return, modifiers: .command)
            .disabled(
              problem != nil || store.busy || store.saveError != nil
                || store.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }.padding(13).background(canvas, in: RoundedRectangle(cornerRadius: 17))
        .overlay(
          RoundedRectangle(cornerRadius: 17).stroke(
            focused ? ink.opacity(0.66) : line, lineWidth: 1.2)
        )
        .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
      HStack {
        if agent == .codex {
          if let id = store.project.thread.turns.last?.id, let session = store.sessions[id] {
            Label(session.mode.title, systemImage: "lock.shield").foregroundStyle(ink)
          } else {
            CodexModePicker()
          }
        }
        if agent != .devin {
          Glyph("folder", "Choose working folder") { store.addFolder(replace: true) }
        }
        Text(
          problem
            ?? (store.project.resumeCodex
              ? "Codex · Resume in existing worktree"
              : agent == .devin
                ? "Proposed GitHub issue · May be public"
                : "Local worktree · \(store.project.branch.prefix(16)) · No push")
        ).lineLimit(2)
        Spacer()
        if agent == .devin {
          Text("\(store.project.makeTurn().payload.unicodeScalars.count) incl. context   ⌘↩")
            .monospacedDigit()
        } else {
          Text("\(store.draft.text.unicodeScalars.count) chars   ⌘↩").monospacedDigit()
        }
      }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 5)
    }
    .onChange(of: store.focus) { focused = true }
    .onAppear { focused = true }
  }
}

struct ContextPicker: View {
  @EnvironmentObject var store: Store
  func selection(_ id: UUID, _ key: WritableKeyPath<Draft, Set<UUID>>) -> Binding<Bool> {
    Binding(
      get: { store.draft[keyPath: key].contains(id) },
      set: { value in
        if value {
          store.draft[keyPath: key].insert(id)
        } else {
          store.draft[keyPath: key].remove(id)
        }
      })
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Include in this request").font(.headline)
      Text(
        store.project.resumeCodex
          ? "Checked items are added to the existing Codex history. Turn off Resume to start without that history."
          : "Only checked notes and earlier requests with their results are attached. Review shows the exact text."
      ).foregroundStyle(.secondary)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Caption("Memory")
          ForEach(store.project.notes) { note in
            Toggle(note.title, isOn: selection(note.id, \.notes))
          }
          Button("Add memory…") { store.editing = Note(title: "", body: "") }.buttonStyle(.link)
          if !store.project.thread.turns.isEmpty {
            Caption("Conversation")
            ForEach(store.project.thread.turns) { t in
              Toggle(String(t.input.prefix(80)), isOn: selection(t.id, \.previous))
            }
          }
          if store.project.thread.turns.last?.localBranch != nil && store.draft.agent != .devin
            && !(store.draft.agent == .codex && store.project.resumable != nil)
          {
            Divider()
            Toggle("Build on the last local branch", isOn: $store.draft.continueBranch)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.frame(maxHeight: 230)
    }.padding(20).frame(width: 325)
  }
}

struct CodexControls: View {
  @Binding var follow: Bool
  @ObservedObject var session: CodexSession
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 9) {
        if session.pending.isEmpty {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        }
        Text(session.stopping ? "Interrupting…" : session.pending.first?.title ?? session.status)
          .font(.headline).lineLimit(1)
        Spacer()
        if session.pending.isEmpty {
          Toggle("Follow", isOn: $follow).toggleStyle(.checkbox).controlSize(.small).help(
            "Scroll with live updates")
        }
        Button {
          session.interrupt()
        } label: {
          Label("Interrupt", systemImage: "stop.circle")
        }
        .disabled(session.stopping)
      }
      if let approval = session.pending.first, !session.stopping {
        CodexApprovalCard(approval: approval) { choice in
          session.decide(approval.id, choice: choice)
        }.id(approval.id)
      }
    }.padding(12).background(
      session.pending.isEmpty ? ink.opacity(0.09) : Color.orange.opacity(0.11),
      in: RoundedRectangle(cornerRadius: 13))
  }
}

struct LiveCodex: View {
  @ObservedObject var session: CodexSession
  @State private var all = false
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if !session.events.isEmpty {
        Button {
          all.toggle()
        } label: {
          Label(
            "Activity · " + String(session.events.count),
            systemImage: all ? "chevron.down" : "chevron.right")
        }.buttonStyle(.plain).foregroundStyle(ink)
        Text(verbatim: session.events.suffix(all ? 100 : 4).joined(separator: "\n")).font(
          .callout.monospaced()
        ).textSelection(.enabled)
      }
      if !session.output.isEmpty {
        Text(verbatim: String(session.output.suffix(700))).font(.caption.monospaced())
          .textSelection(.enabled).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading).padding(9).background(
            canvas, in: RoundedRectangle(cornerRadius: 8))
      }
      if !session.response.isEmpty {
        Text(verbatim: session.response).textSelection(.enabled).lineSpacing(3)
      }
    }
  }
}
